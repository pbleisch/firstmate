#!/usr/bin/env bash
# Behavioral coverage for the daily default-choices Trough summary.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-default-choices-summary)
CHECK="$ROOT/bin/fm-default-choices-summary.sh"
export TZ=UTC
# 2026-12-05 18:00 UTC, the next morning 09:00, and the next evening 18:00.
DAY1_EVENING=1796493600
DAY1_LATER=$((DAY1_EVENING + 3600))
DAY1_MORNING=$((DAY1_EVENING - 9 * 3600))
DAY2_MORNING=$((DAY1_EVENING + 15 * 3600))
DAY2_EVENING=$((DAY1_EVENING + 24 * 3600))

make_home() {  # <name> -> home; with a stub trough that logs each call
  local home="$TMP_ROOT/$1/home" bin="$TMP_ROOT/$1/bin"
  mkdir -p "$home/data" "$home/state" "$bin"
  cat > "$bin/trough" <<EOF
#!/usr/bin/env bash
calls="$TMP_ROOT/$1/calls"
n=\$(( \$(cat "\$calls" 2>/dev/null || echo 0) + 1 ))
printf '%s\n' "\$n" > "\$calls"
printf '%s\n' "\$@" > "$TMP_ROOT/$1/args.\$n"
while [ "\$#" -gt 0 ]; do
  [ "\$1" = --body-file ] && cp "\$2" "$TMP_ROOT/$1/body.\$n"
  shift
done
exit "\${STUB_TROUGH_RC:-0}"
EOF
  chmod +x "$bin/trough"
  printf '%s\n' "$home"
}

write_log() {  # <home> <entry lines...>
  local home=$1
  shift
  {
    printf '# Choices made by default\n\nOne line each: date, project, choice, why, how to undo.\n\n'
    [ "$#" -eq 0 ] || printf '%s\n' "$@"
  } > "$home/data/default-choices.md"
}

calls() { cat "$TMP_ROOT/$1/calls" 2>/dev/null || echo 0; }

run_check() {  # <name> <home> <now> [path]
  local path=${4:-"$TMP_ROOT/$1/bin:$PATH"}
  env -u FM_DEFAULT_CHOICES_SUMMARY_HOUR PATH="$path" FM_HOME="$2" FM_DEFAULT_CHOICES_NOW="$3" "$CHECK" check 2>&1
}

ENTRY_A='- 2026-12-05 | tilt | Kept the old CSV column order | Matches the importer | Swap columns back in export.py'
ENTRY_B='- 2026-12-05 | firstmate | Used a 5-minute poll | Same as other checks | Set FM_CHECK_INTERVAL'
ENTRY_C='- 2026-12-06 | tilt | Named the flag --strict | Reads naturally | Rename the flag in cli.py'

test_new_entries_post_once_and_same_day_rerun_posts_nothing() {
  local home out
  home=$(make_home once)
  write_log "$home" "$ENTRY_A" "$ENTRY_B"
  out=$(run_check once "$home" "$DAY1_EVENING") || fail "check failed: $out"
  [ -z "$out" ] || fail "a successful post should stay silent: $out"
  assert_equals 1 "$(calls once)" "new entries should post exactly one story"
  assert_grep 'emit' "$TMP_ROOT/once/args.1" "the post should use trough emit"
  assert_grep '2 choices made by default' "$TMP_ROOT/once/args.1" "the title should count the new entries"
  assert_grep 'Kept the old CSV column order' "$TMP_ROOT/once/body.1" "the body should list the first choice"
  assert_grep 'To undo: Swap columns back in export.py' "$TMP_ROOT/once/body.1" "the body should say how to undo the first choice"
  assert_grep 'To undo: Set FM_CHECK_INTERVAL' "$TMP_ROOT/once/body.1" "the body should say how to undo the second choice"

  out=$(run_check once "$home" "$DAY1_LATER") || fail "same-day rerun failed: $out"
  [ -z "$out" ] || fail "same-day rerun should stay silent: $out"
  assert_equals 1 "$(calls once)" "a second run the same day should post nothing"

  write_log "$home" "$ENTRY_A" "$ENTRY_B" "$ENTRY_C"
  out=$(run_check once "$home" "$DAY1_LATER") || fail "same-day rerun with a new entry failed: $out"
  assert_equals 1 "$(calls once)" "a new entry the same day should wait for the next day"

  out=$(run_check once "$home" "$DAY2_EVENING") || fail "next-day run failed: $out"
  assert_equals 2 "$(calls once)" "the next day should post the waiting entry"
  assert_grep '1 choice made by default' "$TMP_ROOT/once/args.2" "the next post should carry only the new entry"
  assert_grep 'Named the flag --strict' "$TMP_ROOT/once/body.2" "the next post should list the new entry"
  assert_no_grep 'Kept the old CSV column order' "$TMP_ROOT/once/body.2" "the next post should not repeat summarized entries"
}

test_no_entries_posts_nothing() {
  local home out
  home=$(make_home empty)
  write_log "$home"
  out=$(run_check empty "$home" "$DAY1_EVENING") || fail "check failed: $out"
  [ -z "$out" ] || fail "an empty log should stay silent: $out"
  assert_equals 0 "$(calls empty)" "an empty log should post nothing"
  rm -f "$home/data/default-choices.md"
  out=$(run_check empty "$home" "$DAY1_EVENING") || fail "check without a log failed: $out"
  [ -z "$out" ] || fail "an absent log should stay silent: $out"
  assert_equals 0 "$(calls empty)" "an absent log should post nothing"

  write_log "$home" "$ENTRY_A"
  run_check empty "$home" "$DAY1_EVENING" >/dev/null
  write_log "$home" "$ENTRY_A"
  run_check empty "$home" "$DAY2_EVENING" >/dev/null
  assert_equals 1 "$(calls empty)" "a day with no new entries should post nothing"
}

test_posts_wait_for_the_summary_hour() {
  local home
  home=$(make_home hour)
  write_log "$home" "$ENTRY_A"
  run_check hour "$home" "$DAY1_MORNING" >/dev/null
  assert_equals 0 "$(calls hour)" "a morning run should wait for the summary hour"
  run_check hour "$home" "$DAY1_EVENING" >/dev/null
  assert_equals 1 "$(calls hour)" "the evening run should post"
  run_check hour "$home" "$DAY2_MORNING" >/dev/null
  assert_equals 1 "$(calls hour)" "the next morning should not post again"
}

test_missing_trough_reports_once_and_posts_later() {
  local home out bare
  home=$(make_home missing)
  write_log "$home" "$ENTRY_A"
  bare="$TMP_ROOT/missing/empty-bin:/usr/bin:/bin"
  mkdir -p "$TMP_ROOT/missing/empty-bin"
  out=$(run_check missing "$home" "$DAY1_EVENING" "$bare") || fail "check failed: $out"
  assert_contains "$out" 'trough is not installed' "a missing trough should be reported"
  out=$(run_check missing "$home" "$DAY1_LATER" "$bare") || fail "check failed: $out"
  [ -z "$out" ] || fail "the same missing trough should be reported once a day: $out"
  out=$(run_check missing "$home" "$DAY1_LATER") || fail "check failed: $out"
  assert_equals 1 "$(calls missing)" "entries not posted while trough was missing should post once it is back"
}

test_failed_post_is_reported_and_retried() {
  local home out
  home=$(make_home failing)
  write_log "$home" "$ENTRY_A"
  out=$(STUB_TROUGH_RC=3 run_check failing "$home" "$DAY1_EVENING") || fail "check failed: $out"
  assert_contains "$out" 'trough emit failed (rc=3' "a failed post should be reported"
  out=$(run_check failing "$home" "$DAY1_LATER") || fail "retry failed: $out"
  [ -z "$out" ] || fail "a successful retry should stay silent: $out"
  assert_equals 2 "$(calls failing)" "a failed post should be retried"
  assert_grep 'Kept the old CSV column order' "$TMP_ROOT/failing/body.2" "the retry should carry the entry"
}

test_arm_binds_the_check_and_disarm_keeps_the_mark() {
  local home out
  home=$(make_home arm)
  write_log "$home" "$ENTRY_A"
  out=$(FM_HOME="$home" "$CHECK" arm 2>&1) || fail "arm failed: $out"
  assert_contains "$out" 'armed: state/default-choices.check.sh' "arm should name its shim"
  assert_present "$home/state/default-choices.check-trust" "arm should bind the shim for the watcher"
  out=$(env -u FM_HOME PATH="$TMP_ROOT/arm/bin:$PATH" FM_DEFAULT_CHOICES_NOW="$DAY1_EVENING" \
    "$home/state/default-choices.check.sh" 2>&1) || fail "registered shim failed: $out"
  assert_equals 1 "$(calls arm)" "the registered shim should post in its pinned home"
  out=$(FM_HOME="$home" "$CHECK" disarm 2>&1) || fail "disarm failed: $out"
  assert_absent "$home/state/default-choices.check.sh" "disarm should remove the shim"
  assert_absent "$home/state/default-choices.check-trust" "disarm should remove the trust binding"
  FM_HOME="$home" "$CHECK" arm >/dev/null 2>&1 || fail "re-arm failed"
  run_check arm "$home" "$DAY2_EVENING" >/dev/null
  assert_equals 1 "$(calls arm)" "re-arming should not re-post summarized entries"
}

test_new_entries_post_once_and_same_day_rerun_posts_nothing
test_no_entries_posts_nothing
test_posts_wait_for_the_summary_hour
test_missing_trough_reports_once_and_posts_later
test_failed_post_is_reported_and_retried
test_arm_binds_the_check_and_disarm_keeps_the_mark
pass "fm-default-choices-summary"
