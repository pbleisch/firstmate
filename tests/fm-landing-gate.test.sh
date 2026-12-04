#!/usr/bin/env bash
# Tests for bin/fm-landing-gate.py and its check scripts, through their command
# lines. How the gate acts inside a merge is in tests/fm-secondmate-pr-merge.test.sh.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
fm_git_identity fmtest fmtest@example.invalid

GATE="$ROOT/bin/fm-landing-gate.py"
CHECKS="$ROOT/bin/gate-checks"
TMP_ROOT=$(fm_test_tmproot fm-landing-gate)

gate() {  # <home> <args>...
  local home=$1
  shift
  FM_HOME="$home" HOME="$home" "$GATE" "$@"
}

# A home and a candidate gate: reports need one check, code needs build.
make_gate() {  # <name> -> home
  local home="$TMP_ROOT/$1" new="$TMP_ROOT/$1/new"
  mkdir -p "$home/data/charters" "$new/evidence"
  printf 'repository = "https://forge.example/o/r"\n[work]\ncode = ["build"]\nreport = ["sources"]\n' > "$new/rules.toml"
  printf 'producer = "ci"\nsource = "job"\njob = "build"\n' > "$new/evidence/build.toml"
  printf 'producer = "firstmate"\nsource = "run"\nrun = ["report-sources.py"]\n' > "$new/evidence/sources.toml"
  printf '%s\n' "$home"
}

test_decision_properties_hold() {
  "$GATE" selftest > /dev/null || fail "the decision's properties do not hold"
  pass "the decision keeps its properties on random facts"
}

test_a_report_is_judged_by_the_same_gate() {
  local home out rc=0
  home=$(make_gate report)
  gate "$home" adopt demo "$home/new" --words "turn it on" > /dev/null || fail "report: adopt failed"
  # shellcheck disable=SC2016 # Markdown backticks
  printf '# R\n\n## Summary\n\nSee `%s`.\n' "$home/raw.txt" > "$home/report.md"
  out=$(gate "$home" file demo report "$home/report.md" --author worker) || rc=$?
  expect_code 10 "$rc" "report: a cited file that does not exist"
  assert_contains "$out" "raw.txt does not exist" "report: the missing file was not named"
  : > "$home/raw.txt"
  out=$(gate "$home" file demo report "$home/report.md" --author worker) || fail "report: a sound report did not land: $out"
  assert_equals "gate: LAND" "$out" "report: a sound report did not land"
  # A new kind of evidence is a definition and a script in the project's own gate.
  printf 'producer = "firstmate"\nsource = "run"\nrun = ["short.sh"]\n' > "$home/new/evidence/short.toml"
  mkdir "$home/new/checks"
  # shellcheck disable=SC2016 # the script expands it, not this shell
  printf '#!/bin/sh\n[ "$(wc -l < "$GATE_FILE")" -lt 3 ] && exit 0\necho too long\nexit 10\n' > "$home/new/checks/short.sh"
  chmod +x "$home/new/checks/short.sh"
  sed 's/"sources"/"sources", "short"/' "$home/new/rules.toml" > "$home/rules.tmp" && mv "$home/rules.tmp" "$home/new/rules.toml"
  gate "$home" adopt demo "$home/new" --words "short reports" > /dev/null || fail "report: adding a kind failed"
  out=$(gate "$home" file demo report "$home/report.md" --author worker) && fail "report: the new kind of evidence did not count"
  assert_contains "$out" "short: too long" "report: the new kind did not give its reason"
  pass "a report is judged like code, and a definition file adds a kind of evidence"
}

test_only_proven_stricter_rules_are_adopted_without_the_person() {
  local home out rc
  home=$(make_gate adopt)
  printf 'producer = "measurement"\nsource = "recorded"\n' > "$home/new/evidence/speed.toml"
  # Saved cases: 20 good landings, and one known mistake whose measurement failed.
  jq -n 'def ev(k; r; p): {kind: k, result: r, producer: p, by: "x", proof: "p", content: "t"};
    [range(21) | {id: ., work: "code", content: "t", tested: "t", authors: ["a", "b"], paths: ["hot/x"],
      evidence: [ev("build"; "pass"; "ci"), ev("speed"; (if . == 0 then "fail" else "pass" end); "measurement")]}]' \
    > "$home/new/cases.json"
  printf '{"0": "slow"}\n' > "$home/new/known-bad.json"
  rc=0
  gate "$home" adopt demo "$home/new" > /dev/null || rc=$?
  expect_code 20 "$rc" "adopt: a new gate without the person's words"
  gate "$home" adopt demo "$home/new" --words "turn it on" > /dev/null || fail "adopt: the first adoption failed"
  cp "$home/new/rules.toml" "$home/rules.old"

  printf '[[when]]\npaths = ["docs/*"]\nneeds = ["speed"]\n' >> "$home/new/rules.toml"
  rc=0
  out=$(gate "$home" adopt demo "$home/new") || rc=$?
  expect_code 20 "$rc" "adopt: a stricter rule that stops no known mistake"
  assert_contains "$out" "it stops no landing known to be bad" "adopt: the reason was not given"

  sed 's#docs/#hot/#' "$home/new/rules.toml" > "$home/r" && mv "$home/r" "$home/new/rules.toml"
  out=$(gate "$home" adopt demo "$home/new") || fail "adopt: a proven stricter rule was held up: $out"
  assert_contains "$out" "bad landings stopped 1; good landings held up 0 of 20" "adopt: the replay is wrong"
  assert_contains "$out" "ADOPTED" "adopt: a proven stricter rule was not adopted"

  cp "$home/rules.old" "$home/new/rules.toml"
  out=$(gate "$home" adopt demo "$home/new") && fail "adopt: a looser rule was adopted without the person"
  assert_contains "$out" "PERSON: the evidence for hot/* changes; 1 past cases move to LAND" "adopt: the loosening was not named"
  pass "only a stricter rule that the replay supports is adopted without the person's words"
}

test_a_target_is_relaxed_only_by_the_person() {
  local home out
  home=$(make_gate target)
  mkdir "$home/new/plans"
  printf '[[target]]\nname = "recall"\nbar = 90.0\nmax_attempts = 3\n' > "$home/new/plans/task-x.toml"
  gate "$home" adopt demo "$home/new" --words "approved" > /dev/null || fail "target: adopt failed"
  sed 's/90.0/80.0/' "$home/new/plans/task-x.toml" > "$home/p" && mv "$home/p" "$home/new/plans/task-x.toml"
  out=$(gate "$home" adopt demo "$home/new") && fail "target: a lower bar was adopted without the person"
  assert_contains "$out" "the target recall in task-x is relaxed" "target: the lowered bar was not named: $out"
  pass "a target's bar can only be lowered on the person's word"
}

test_record_takes_only_recorded_evidence() {
  local home
  home=$(make_gate record)
  gate "$home" adopt demo "$home/new" --words "turn it on" > /dev/null || fail "record: adopt failed"
  gate "$home" record demo build --head "$(printf 'a%.0s' $(seq 40))" --result pass --by x --proof p > /dev/null 2>&1 \
    && fail "record: a CI result was accepted from the command line"
  gate "$home" record demo build --producer person --head "$(printf 'a%.0s' $(seq 40))" --result pass --by x --proof p > /dev/null 2>&1 \
    && fail "record: the person's answer was accepted for a check that must pass"
  pass "evidence the gate reads itself cannot be recorded by hand"
}

run_check() {  # <repo> <paths> <script>
  GATE_REPO=$1 GATE_BASE=main GATE_HEAD=change GATE_PATHS=$2 "$CHECKS/$3"
}

commit() {  # <repo> <message>
  git -C "$1" add -A && git -C "$1" commit -qm "$2"
}

test_schema_changes_need_an_upgrade_test() {
  local repo="$TMP_ROOT/schema" rc=0 out
  fm_git_init_commit "$repo"
  git -C "$repo" branch -M main
  printf 'package a\n\nconst fooSchemaVersion = 4\n' > "$repo/schema.go"
  commit "$repo" base
  git -C "$repo" checkout -qb change
  # shellcheck disable=SC2016 # Go source, not a command
  printf 'package a\n\nconst fooSchemaVersion = 5\n\nvar q = `ALTER TABLE t ADD COLUMN c`\n' > "$repo/schema.go"
  commit "$repo" raise
  out=$(run_check "$repo" schema.go schema-upgrade-test.py) || rc=$?
  expect_code 10 "$rc" "schema: a raised version with no upgrade test"
  assert_contains "$out" "no test upgrades fooSchemaVersion 4 to 5" "schema: the missing upgrade was not named"
  printf 'package a\n\nfunc TestFooV4ToV5(t *testing.T) {}\n' > "$repo/schema_test.go"
  commit "$repo" test
  run_check "$repo" schema.go schema-upgrade-test.py > /dev/null || fail "schema: a tested upgrade did not pass"
  GATE_REPO="$repo" GATE_BASE=nowhere GATE_HEAD=change GATE_PATHS=schema.go "$CHECKS/schema-upgrade-test.py" > /dev/null 2>&1
  rc=$?
  [ "$rc" -ne 0 ] && [ "$rc" -ne 10 ] || fail "schema: an unreadable commit gave a result"
  pass "a schema change passes only with a test that upgrades from the previous version"
}

test_decision_records_may_be_edited_but_not_changed() {
  local repo="$TMP_ROOT/decision" rc=0
  fm_git_init_commit "$repo"
  git -C "$repo" branch -M main
  printf '# Use A\n\n- **Status:** accepted\n\n## Decision\n\nWe use A.\n\nDetails.\n' > "$repo/0001.md"
  commit "$repo" base
  git -C "$repo" checkout -qb change
  printf '# Use A\n\n- **Status:** accepted; amended by 0002\n\n## Decision\n\nWe use A.\n\nMore details.\n' > "$repo/0001.md"
  printf '# Use B\n' > "$repo/0002.md"
  commit "$repo" edit
  run_check "$repo" $'0001.md\n0002.md' decision-unchanged.py > /dev/null || fail "decision: an edit that keeps the decision did not pass"
  sed 's/We use A/We use B/' "$repo/0001.md" > "$repo/t" && mv "$repo/t" "$repo/0001.md"
  commit "$repo" change
  run_check "$repo" 0001.md decision-unchanged.py > /dev/null || rc=$?
  expect_code 10 "$rc" "decision: a rewritten decision"
  pass "an edit to a decision record fails only when the decision itself changes"
}

fm_test_run \
  test_decision_properties_hold \
  test_a_report_is_judged_by_the_same_gate \
  test_only_proven_stricter_rules_are_adopted_without_the_person \
  test_a_target_is_relaxed_only_by_the_person \
  test_record_takes_only_recorded_evidence \
  test_schema_changes_need_an_upgrade_test \
  test_decision_records_may_be_edited_but_not_changed
