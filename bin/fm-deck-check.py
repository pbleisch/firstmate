#!/usr/bin/env python3
"""Text and browser-script helper for bin/fm-deck-check.sh; not a user entry point.

Subcommands:

  phrases <document> <phrase-list>
      Print one `phrase: line <n>: "<phrase>" in "<context>"` line per banned
      phrase found in the document's visible text. HTML is parsed, so script,
      style, and template content and markup are ignored and character
      references such as &mdash; are decoded; any other file is read as text.

  file-url <path>
      Print the file:// URL of a local path.

  layout-js <slide-selector> <settle-ms>
      Print the browser function that measures overflow (see LAYOUT below).

  layout-report <eval-response> <viewport>
      Decode one `chrome-devtools-axi eval --full` response from layout-js and
      print `layout:` finding lines, then one `checked:` line. Prints
      `incomplete:` when the deck could not be stepped through every slide.
      An error, truncated, or undecodable response exits 3.

LAYOUT. When the page has elements matching the slide selector it is a deck:
the script presses Home, then ArrowRight, measuring whichever slide is showing
after each press, so the in-slide build steps of a stepped deck are measured
too. When ArrowRight changes nothing it tries ArrowDown, then PageDown, and it
stops when none of them changes the deck.
On a slide, a text-bearing element whose box runs more than 2px past the
slide's box is overflow, and an element that does not show its overflow but
whose content is larger than its box is clipped; text inside such an element
is judged only through that element, not against the slide edge. A slide that
itself hides or scrolls its overflow is one finding when its content is larger
than the slide. Without slides the page is a
document: text running past the right edge of the window, and text cut off
inside an element with hidden or clipped overflow, are findings. Text that
overlaps other text inside a slide is not detected.
"""

import html
import json
import re
import sys
from html.parser import HTMLParser
from pathlib import Path

SKIP_TAGS = {"script", "style", "template", "noscript"}


def load_phrases(path):
    phrases = []
    with open(path, encoding="utf-8") as handle:
        for raw in handle:
            line = raw.rstrip("\n").strip()
            if not line or line.startswith("#"):
                continue
            phrases.append(line)
    return phrases


def normalize(text):
    return text.replace("’", "'").replace("‘", "'").lower()


class TextChunks(HTMLParser):
    """Visible text chunks of an HTML document, each with its starting line."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.chunks = []
        self.skip = 0

    def handle_starttag(self, tag, attrs):
        if tag in SKIP_TAGS:
            self.skip += 1

    def handle_endtag(self, tag):
        if tag in SKIP_TAGS and self.skip:
            self.skip -= 1

    def handle_data(self, data):
        if not self.skip and data.strip():
            self.chunks.append((self.getpos()[0], data))


def text_chunks(path):
    with open(path, encoding="utf-8", errors="replace") as handle:
        source = handle.read()
    if path.lower().endswith((".html", ".htm")):
        parser = TextChunks()
        parser.feed(source)
        parser.close()
        return parser.chunks
    return [(n, line) for n, line in enumerate(source.split("\n"), 1)]


def context(text, start, end):
    snippet = text[max(0, start - 30):end + 30]
    return re.sub(r"\s+", " ", snippet).strip()


def cmd_phrases(document, phrase_list):
    phrases = load_phrases(phrase_list)
    for first_line, text in text_chunks(document):
        folded = normalize(text)
        for phrase in phrases:
            needle = normalize(phrase)
            start = folded.find(needle)
            while start != -1:
                line = first_line + text.count("\n", 0, start)
                print('phrase: line %d: "%s" in "%s"' % (line, phrase, context(text, start, start + len(needle))))
                start = folded.find(needle, start + len(needle))


LAYOUT_JS = r"""async () => {
  const SELECTOR = %(selector)s, SETTLE = %(settle)d;
  const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
  const label = (e) => ((e.textContent || '').trim().replace(/\s+/g, ' ').slice(0, 40));
  const shown = (e) => {
    const cs = getComputedStyle(e);
    return cs.visibility !== 'hidden' && +cs.opacity >= 0.1;
  };
  const textElements = (root) => [...root.querySelectorAll('*')].filter((e) => {
    if (e.closest('svg') && e.localName !== 'svg') return false;
    if (!shown(e)) return false;
    const r = e.getBoundingClientRect();
    return r.width > 0 && (e.textContent || '').trim() !== '';
  });
  const clipped = (e, scrollingCounts) => {
    const cs = getComputedStyle(e);
    const ov = [cs.overflowX, cs.overflowY];
    if (ov.every((v) => v === 'visible')) return false;
    if (!scrollingCounts && ov.every((v) => v === 'visible' || v === 'auto' || v === 'scroll')) return false;
    return e.scrollWidth > e.clientWidth + 2 || e.scrollHeight > e.clientHeight + 2;
  };
  const insideClip = (e, root) => {
    for (let a = e.parentElement; a && a !== root; a = a.parentElement) {
      const cs = getComputedStyle(a);
      if (cs.overflowX !== 'visible' || cs.overflowY !== 'visible') return true;
    }
    return false;
  };
  const slides = [...document.querySelectorAll(SELECTOR)];
  if (!slides.length) {
    const findings = [], past = [], cut = [];
    const width = document.documentElement.clientWidth;
    for (const e of textElements(document.body)) {
      const r = e.getBoundingClientRect();
      if (insideClip(e, document.body)) continue;
      if (r.right > width + 2 && ![...e.children].some((c) => c.getBoundingClientRect().right > width + 2)) past.push(e);
      if (clipped(e, false)) cut.push(e);
    }
    if (past.length) findings.push({ kind: 'overflow', count: past.length, edge: 'right', by: Math.round(Math.max(...past.map((e) => e.getBoundingClientRect().right)) - width), sample: label(past[0]) });
    if (cut.length) findings.push({ kind: 'clipped', count: cut.length, sample: label(cut[0]) });
    return JSON.stringify({ mode: 'document', findings });
  }
  const current = () => {
    let best = null, bestTop = Infinity;
    for (const s of slides) {
      const cs = getComputedStyle(s), r = s.getBoundingClientRect();
      if (cs.display === 'none' || cs.visibility === 'hidden' || +cs.opacity <= 0.5 || r.width <= 200) continue;
      if (r.bottom <= 0 || r.top >= innerHeight || r.right <= 0 || r.left >= innerWidth) continue;
      if (Math.abs(r.top) + Math.abs(r.left) < bestTop) { best = s; bestTop = Math.abs(r.top) + Math.abs(r.left); }
    }
    return best;
  };
  const measure = (s) => {
    const b = s.getBoundingClientRect(), out = [], cut = [];
    let edge = '', by = 0;
    const own = getComputedStyle(s);
    if (own.overflowX !== 'visible' || own.overflowY !== 'visible') {
      const tall = s.scrollHeight - s.clientHeight, wide = s.scrollWidth - s.clientWidth;
      if (Math.max(tall, wide) > 2) return [{ kind: 'slide', edge: tall >= wide ? 'taller' : 'wider', by: Math.max(tall, wide), count: 1, sample: label(s) }];
      return [];
    }
    for (const e of textElements(s)) {
      if (insideClip(e, s)) continue;
      const r = e.getBoundingClientRect();
      const over = { bottom: r.bottom - b.bottom, right: r.right - b.right, left: b.left - r.left, top: b.top - r.top };
      const worst = Object.entries(over).sort((x, y) => y[1] - x[1])[0];
      if (worst[1] > 2) { out.push(e); if (worst[1] > by) { by = worst[1]; edge = worst[0]; } }
      if (clipped(e, true)) cut.push(e);
    }
    const found = [];
    if (out.length) found.push({ kind: 'overflow', count: out.length, edge, by: Math.round(by), sample: label(out[out.length - 1]) });
    if (cut.length) found.push({ kind: 'clipped', count: cut.length, sample: label(cut[0]) });
    return found;
  };
  const press = (key) => {
    const target = document.activeElement || document.body;
    target.dispatchEvent(new KeyboardEvent('keydown', { key, code: key, bubbles: true, cancelable: true }));
  };
  const seen = new Map(), states = new Map();
  const record = (s) => {
    states.set(s, (states.get(s) || 0) + 1);
    const merged = seen.get(s) || {};
    for (const f of measure(s)) {
      const prev = merged[f.kind];
      if (!prev || f.count > prev.count || (f.by || 0) > (prev.by || 0)) merged[f.kind] = f;
    }
    seen.set(s, merged);
  };
  const keys = ['ArrowRight', 'ArrowDown', 'PageDown'];
  press('Home');
  await sleep(SETTLE);
  let s = current(), print = s && s.outerHTML, k = 0;
  if (s) record(s);
  for (let budget = slides.length * 30 + 20; budget > 0; budget--) {
    press(keys[k]);
    await sleep(SETTLE);
    const n = current(), next = n && n.outerHTML;
    if (n && n !== s && seen.has(n) && seen.size === slides.length) break;
    const moved = n !== s || (next !== print && (states.get(n) || 0) < 30);
    if (moved) {
      s = n; print = next; k = 0;
      if (s) record(s);
    } else if (++k >= keys.length) {
      break;
    }
  }
  const findings = [];
  slides.forEach((s, i) => {
    for (const f of Object.values(seen.get(s) || {})) findings.push(Object.assign({ slide: i + 1, id: s.id || s.dataset.title || '' }, f));
  });
  const missed = slides.map((s, i) => (seen.has(s) ? 0 : i + 1)).filter(Boolean);
  return JSON.stringify({ mode: 'deck', total: slides.length, visited: seen.size, missed, findings });
}"""


def cmd_layout_js(selector, settle):
    print(LAYOUT_JS % {"selector": json.dumps(selector), "settle": int(settle)})


def decode_eval(path):
    with open(path, encoding="utf-8", errors="replace") as handle:
        text = handle.read()
    found = re.search(r"^result:\s?(.*)$", text, re.MULTILINE)
    if not found or "Result was truncated" in text:
        sys.stderr.write("the browser returned no complete result:\n" + text[:2000] + "\n")
        sys.exit(3)
    value = found.group(1).strip()
    try:
        for _ in range(3):
            if not isinstance(value, str):
                break
            value = json.loads(value)
    except ValueError:
        sys.stderr.write("the browser result is not decodable JSON\n")
        sys.exit(3)
    if not isinstance(value, dict) or not isinstance(value.get("findings"), list):
        sys.stderr.write("the browser result carries no findings list\n")
        sys.exit(3)
    return value


def describe(finding):
    sample = html.unescape(str(finding.get("sample", "")))
    if finding.get("kind") == "slide":
        what = "the slide's content is %dpx %s than the slide, so it is cut off or scrolls" % (
            finding.get("by", 0), finding.get("edge", "taller"))
    elif finding.get("kind") == "overflow":
        what = "%d text element%s run past the %s edge by up to %dpx" % (
            finding.get("count", 0), "" if finding.get("count") == 1 else "s",
            finding.get("edge", "?"), finding.get("by", 0))
    else:
        what = "%d element%s cut off or scrolling inside %s box" % (
            finding.get("count", 0), "" if finding.get("count") == 1 else "s",
            "its" if finding.get("count") == 1 else "their")
    if finding.get("kind") == "slide":
        return what
    return '%s: "%s"' % (what, sample)


def cmd_layout_report(path, viewport):
    result = decode_eval(path)
    if result.get("mode") == "deck":
        for f in result["findings"]:
            where = "slide %d" % f.get("slide", 0)
            if f.get("id"):
                where += " (%s)" % f["id"]
            print("layout: %s at %s: %s" % (where, viewport, describe(f)))
        print("checked: %d of %d slides at %s" % (result.get("visited", 0), result.get("total", 0), viewport))
        if result.get("missed"):
            missed = result["missed"]
            one = len(missed) == 1
            print("incomplete: %s %s %s never shown by ArrowRight, ArrowDown, or PageDown, so %s not checked" % (
                "slide" if one else "slides", ", ".join(str(n) for n in missed),
                "was" if one else "were", "it was" if one else "they were"))
    else:
        for f in result["findings"]:
            print("layout: document at %s: %s" % (viewport, describe(f)))
        print("checked: document at %s" % viewport)


def main(argv):
    if len(argv) == 3 and argv[0] == "phrases":
        cmd_phrases(argv[1], argv[2])
    elif len(argv) == 2 and argv[0] == "file-url":
        print(Path(argv[1]).resolve().as_uri())
    elif len(argv) == 3 and argv[0] == "layout-js":
        cmd_layout_js(argv[1], argv[2])
    elif len(argv) == 3 and argv[0] == "layout-report":
        cmd_layout_report(argv[1], argv[2])
    else:
        sys.stderr.write(__doc__)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
