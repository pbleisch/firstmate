#!/usr/bin/env bash
# Behavior tests for bin/fm-deck-check.sh: banned phrases in a deck's or
# document's visible text, and text running off a slide or page in a real
# headless browser.
#
# The phrase tests need only python3. The layout tests drive the real
# chrome-devtools-axi browser and open with fm_live_gate (default-on, since they
# spend no model tokens): they run wherever chrome-devtools-axi is installed and
# skip elsewhere. FM_LIVE_DECK_CHECK=0 turns them off; =1 makes an absent
# browser tool a failure.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHECK="$ROOT/bin/fm-deck-check.sh"
FIXTURES="$ROOT/tests/fixtures/deck-check"
TMP_ROOT=$(fm_test_tmproot fm-deck-check)

command -v python3 >/dev/null 2>&1 || { echo "skip: python3 not found"; exit 0; }

test_phrases_flag_the_overflow_deck_and_pass_the_clean_one() {
  local out rc
  out=$(bash "$CHECK" --no-layout "$FIXTURES/overflow-deck.html" 2>&1); rc=$?
  expect_code 1 "$rc" "a banned phrase must exit 1 (got: $out)"
  case "$out" in
    *"phrase: $FIXTURES/overflow-deck.html:23: \"—\" in \"This line has a banned dash — right here.\""*) ;;
    *) fail "the &mdash; entity on line 23 was not reported with its line: $out" ;;
  esac
  [ "$(printf '%s\n' "$out" | grep -c '^phrase:')" = 1 ] || fail "expected exactly one phrase finding: $out"
  case "$out" in *layout:*|*checked:*) fail "--no-layout still ran the layout check: $out" ;; esac

  out=$(bash "$CHECK" --no-layout "$FIXTURES/clean-deck.html" 2>&1); rc=$?
  expect_code 0 "$rc" "the clean deck, whose only em dashes are in style and script, must pass (got: $out)"
  [ "$out" = "result: clean" ] || fail "the clean deck printed more than the clean result: $out"
  pass "fm-deck-check.sh: banned phrases are found in visible text only, with their line"
}

test_phrase_list_is_data() {
  local list doc out rc
  list="$TMP_ROOT/phrases.txt"
  doc="$TMP_ROOT/notes.md"
  printf '# a comment line\n\nthe problem is\n' > "$list"
  printf '# Notes\n\nFirst line.\nThe Problem Is that this phrase is banned here.\nHere\342\200\231s the thing.\n' > "$doc"
  out=$(bash "$CHECK" --phrases "$list" "$doc" 2>&1); rc=$?
  expect_code 1 "$rc" "a phrase added to a custom list must be found (got: $out)"
  case "$out" in
    *"phrase: $doc:4: \"the problem is\""*) ;;
    *) fail "the custom phrase was not reported case-insensitively on line 4: $out" ;;
  esac
  case "$out" in *"here's the thing"*) fail "--phrases did not replace the default list: $out" ;; esac

  out=$(bash "$CHECK" "$doc" 2>&1); rc=$?
  expect_code 1 "$rc" "the default list must flag a curly-apostrophe pivot phrase (got: $out)"
  case "$out" in
    *"phrase: $doc:5: \"here's the thing\""*) ;;
    *) fail "the default list did not match a curly apostrophe on line 5: $out" ;;
  esac
  pass "fm-deck-check.sh: the phrase list is a data file, matched case- and apostrophe-insensitively"
}

test_usage_errors_exit_two() {
  local out rc
  out=$(bash "$CHECK" "$TMP_ROOT/missing.html" 2>&1); rc=$?
  expect_code 2 "$rc" "a missing file must exit 2 (got: $out)"
  out=$(bash "$CHECK" --viewport wide "$FIXTURES/clean-deck.html" 2>&1); rc=$?
  expect_code 2 "$rc" "a malformed viewport must exit 2 (got: $out)"
  pass "fm-deck-check.sh: usage errors exit 2"
}

test_phrases_flag_the_overflow_deck_and_pass_the_clean_one
test_phrase_list_is_data
test_usage_errors_exit_two

fm_live_gate default-on FM_LIVE_DECK_CHECK chrome-devtools-axi

test_layout_finds_the_overflowing_slide() {
  local out rc
  out=$(bash "$CHECK" "$FIXTURES/overflow-deck.html" 2>&1); rc=$?
  expect_code 1 "$rc" "the overflowing deck must exit 1 (got: $out)"
  case "$out" in
    *"layout: $FIXTURES/overflow-deck.html: slide 2 (s-cards) at 1600x900:"*"past the bottom edge"*) ;;
    *) fail "slide 2's cards running off the bottom were not reported: $out" ;;
  esac
  [ "$(printf '%s\n' "$out" | grep -c '^layout:')" = 1 ] || fail "only slide 2 overflows: $out"
  case "$out" in
    *"checked: $FIXTURES/overflow-deck.html: 3 of 3 slides at 1600x900"*) ;;
    *) fail "the deck was not stepped through all three slides: $out" ;;
  esac
  pass "fm-deck-check.sh: a slide whose text runs off the bottom is a layout finding"
}

test_layout_passes_the_clean_deck() {
  local out rc
  out=$(bash "$CHECK" "$FIXTURES/clean-deck.html" 2>&1); rc=$?
  expect_code 0 "$rc" "the clean deck must pass the layout check (got: $out)"
  case "$out" in
    *"checked: $FIXTURES/clean-deck.html: 3 of 3 slides at 1600x900"*"result: clean"*) ;;
    *) fail "the clean deck was not fully checked and clean: $out" ;;
  esac
  pass "fm-deck-check.sh: a deck that fits passes"
}

test_unreachable_slides_are_not_a_pass() {
  local deck out rc
  deck="$TMP_ROOT/stuck-deck.html"
  cat > "$deck" <<'EOF'
<!DOCTYPE html>
<html><head><meta charset="utf-8"><style>
section.slide { position: absolute; inset: 0; display: none; }
section.slide.on { display: block; }
</style></head><body>
<section class="slide on"><h1>Only this slide is ever shown</h1></section>
<section class="slide"><h1>No key reaches this one</h1></section>
</body></html>
EOF
  out=$(bash "$CHECK" "$deck" 2>&1); rc=$?
  expect_code 2 "$rc" "a deck whose slides cannot all be shown must exit 2 (got: $out)"
  case "$out" in
    *"incomplete: $deck: slide 2 was never shown"*) ;;
    *) fail "the unchecked slide was not named: $out" ;;
  esac
  pass "fm-deck-check.sh: slides the keys never reach make the check incomplete, not clean"
}

test_document_overflow_is_found() {
  local doc out rc
  doc="$TMP_ROOT/wide-document.html"
  cat > "$doc" <<'EOF'
<!DOCTYPE html>
<html><head><meta charset="utf-8"></head><body>
<h1>A document</h1>
<p style="width: 2400px">This paragraph is wider than the window.</p>
<pre style="overflow: auto; width: 300px">A deliberately scrolling code block is fine even when its line is long enough to scroll.</pre>
</body></html>
EOF
  out=$(bash "$CHECK" "$doc" 2>&1); rc=$?
  expect_code 1 "$rc" "a document wider than the window must exit 1 (got: $out)"
  case "$out" in
    *"layout: $doc: document at 1600x900: 1 text element run past the right edge"*"This paragraph is wider"*) ;;
    *) fail "the wide paragraph was not reported: $out" ;;
  esac
  case "$out" in *"cut off"*) fail "a scrolling code block was reported as cut off: $out" ;; esac
  pass "fm-deck-check.sh: a document's text past the window edge is found; scroll boxes are not"
}

test_layout_finds_the_overflowing_slide
test_layout_passes_the_clean_deck
test_unreachable_slides_are_not_a_pass
test_document_overflow_is_found
