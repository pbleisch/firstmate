#!/usr/bin/env bash
# fm-deck-check.sh - check a deck or document for layout overflow and banned
# phrases before a worker reports it done.
#
# Usage:
#   fm-deck-check.sh [--viewport WxH] [--slides <selector>] [--phrases <file>]
#                    [--no-layout] <file>...
#
# Phrases  Every file's visible text is searched for each phrase in the phrase
#          list (default bin/fm-deck-check-phrases.txt, the single owner of the
#          list and its format). HTML is parsed, so markup, scripts, and styles
#          are ignored; Markdown and other text files are read as they are.
#          Each hit prints `phrase: <file>:<line>: "<phrase>" in "<context>"`.
# Layout   Each .html or .htm file is opened from disk in a headless browser
#          through chrome-devtools-axi at the viewport (default 1600x900).
#          With elements matching the slide selector (default section.slide)
#          it is a deck, stepped through with Home and ArrowRight; otherwise
#          it is a document. bin/fm-deck-check.py's LAYOUT note owns what
#          counts as overflow. Each hit prints `layout: <file>: slide <n> ...`
#          or `layout: <file>: document ...`, and each file ends with a
#          `checked:` line. Text overlapping other text inside a slide is not
#          detected, and numbers are not checked against any source.
#          --no-layout skips the browser and checks phrases only.
#
# Exit status: 0 when every file is clean, 1 when any finding was printed,
# 2 when a file could not be fully checked (bad usage, a browser failure, or a
# deck whose slides could not all be shown, printed as `incomplete:`).
#
# Environment: FM_DECK_CHECK_TIMEOUT bounds each browser call in seconds
# (default 90) where `timeout` exists. FM_DECK_CHECK_SETTLE_MS is the wait after
# load and after each key press (default 200). The browser runs in its own
# chrome-devtools-axi session (FM_DECK_CHECK_BROWSER_SESSION, default unique
# per run), stopped on exit; other CHROME_DEVTOOLS_AXI_* settings are inherited.
#
# Requires python3; the layout check also requires chrome-devtools-axi.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HELPER="$SCRIPT_DIR/fm-deck-check.py"

usage() { sed -n '2,/^set -u$/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//'; exit 2; }
die() { printf 'error: %s\n' "$1" >&2; exit 2; }

viewport=1600x900
selector=section.slide
phrases="$SCRIPT_DIR/fm-deck-check-phrases.txt"
layout=1
files=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --viewport) [ "$#" -ge 2 ] || usage; viewport=$2; shift 2 ;;
    --slides) [ "$#" -ge 2 ] || usage; selector=$2; shift 2 ;;
    --phrases) [ "$#" -ge 2 ] || usage; phrases=$2; shift 2 ;;
    --no-layout) layout=0; shift ;;
    -h|--help) usage ;;
    --) shift; files+=("$@"); break ;;
    -*) usage ;;
    *) files+=("$1"); shift ;;
  esac
done
[ "${#files[@]}" -gt 0 ] || usage
command -v python3 >/dev/null 2>&1 || die "python3 is required"
[[ "$viewport" =~ ^[0-9]+x[0-9]+$ ]] || die "--viewport must look like 1600x900"
[ -f "$phrases" ] || die "phrase list not found: $phrases"
settle=${FM_DECK_CHECK_SETTLE_MS:-200}
[[ "$settle" =~ ^[0-9]+$ ]] || die "FM_DECK_CHECK_SETTLE_MS must be a whole number of milliseconds"
for f in "${files[@]}"; do
  [ -f "$f" ] || die "not a file: $f"
done

bounded() {  # <command...>
  if command -v timeout >/dev/null 2>&1; then
    timeout "${FM_DECK_CHECK_TIMEOUT:-90}" "$@"
  else
    "$@"
  fi
}

browser() {  # <args...>
  CHROME_DEVTOOLS_AXI_SESSION="$BROWSER_SESSION" bounded chrome-devtools-axi "$@"
}

browser_ok() {  # <label> <args...>
  local label=$1 out
  shift
  if ! out=$(browser "$@" 2>&1) || printf '%s\n' "$out" | grep -q '^error:'; then
    printf 'error: the browser failed to %s: %s\n' "$label" "$(printf '%s' "$out" | head -5)" >&2
    return 1
  fi
}

TMP=$(mktemp -d "${TMPDIR:-/tmp}/fm-deck-check.XXXXXX") || die "cannot create a temporary directory"
BROWSER_SESSION=''
# shellcheck disable=SC2329  # invoked by the EXIT trap
cleanup() {
  [ -z "$BROWSER_SESSION" ] || browser stop >/dev/null 2>&1 || true
  rm -rf -- "${TMP:?}"
}
trap cleanup EXIT

start_browser() {
  [ -z "$BROWSER_SESSION" ] || return 0
  command -v chrome-devtools-axi >/dev/null 2>&1 \
    || { printf 'error: chrome-devtools-axi is required for the layout check (or pass --no-layout)\n' >&2; return 1; }
  BROWSER_SESSION=${FM_DECK_CHECK_BROWSER_SESSION:-fm-deck-check-$$-$RANDOM$RANDOM}
  browser_ok "open a blank page" open about:blank || return 1
  browser_ok "set the $viewport viewport" emulate --viewport "${viewport}x1"
}

check_layout() {  # <file>
  local file=$1 url report
  start_browser || return 2
  url=$(python3 "$HELPER" file-url "$file") || return 2
  browser_ok "load $file" open "$url" || return 2
  browser_ok "let $file settle" eval "async () => { if (document.readyState !== 'complete') { await new Promise((resolve) => { addEventListener('load', resolve, { once: true }); setTimeout(resolve, 15000); }); } if (document.fonts) await document.fonts.ready; await new Promise((resolve) => setTimeout(resolve, $settle)); return document.readyState; }" || return 2
  browser eval --full "$(python3 "$HELPER" layout-js "$selector" "$settle")" > "$TMP/eval.txt" 2>&1 \
    || { printf 'error: the browser failed to measure %s: %s\n' "$file" "$(head -5 "$TMP/eval.txt")" >&2; return 2; }
  report=$(python3 "$HELPER" layout-report "$TMP/eval.txt" "$viewport") || return 2
  while IFS= read -r line; do
    printf '%s: %s: %s\n' "${line%%: *}" "$file" "${line#*: }"
  done <<<"$report"
  if printf '%s\n' "$report" | grep -q '^incomplete:'; then return 2; fi
  if printf '%s\n' "$report" | grep -q '^layout:'; then return 1; fi
  return 0
}

status=0
for file in "${files[@]}"; do
  hits=$(python3 "$HELPER" phrases "$file" "$phrases") || { printf 'error: cannot read %s\n' "$file" >&2; status=2; continue; }
  if [ -n "$hits" ]; then
    while IFS= read -r line; do
      printf 'phrase: %s:%s\n' "$file" "${line#phrase: line }"
    done <<<"$hits"
    [ "$status" = 2 ] || status=1
  fi
  case "$file" in
    *.html|*.htm|*.HTML|*.HTM) ;;
    *) continue ;;
  esac
  [ "$layout" = 1 ] || continue
  check_layout "$file"
  rc=$?
  if [ "$rc" = 2 ]; then
    status=2
  elif [ "$rc" = 1 ] && [ "$status" = 0 ]; then
    status=1
  fi
done

case "$status" in
  0) echo "result: clean" ;;
  1) echo "result: findings above; fix them and run this check again" ;;
  *) echo "result: not fully checked; see the errors above" ;;
esac
exit "$status"
