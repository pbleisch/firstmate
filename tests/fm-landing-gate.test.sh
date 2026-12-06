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

# A gate that needs a review and the security assessment, a repository with one change,
# and stand-ins for the forge and for ant: ant answers from the files in <home>/ant.
make_assessed() {  # <name> <work> <report> -> home; the change is in <home>/repo at change
  local home="$TMP_ROOT/$1" new="$TMP_ROOT/$1/new" version
  mkdir -p "$home/data/charters" "$new/evidence" "$new/calibration" "$home/bin" "$home/ant"
  printf 'repository = "https://forge.example/o/r"\n[work]\ncode = [%s]\n[digest]\ncode = [%s]\n' "$2" "$3" > "$new/rules.toml"
  printf 'producer = "measurement"\nsource = "recorded"\n' > "$new/evidence/review.toml"
  printf 'producer = "assessment"\nsource = "assessment"\n[ask]\nquestion = "Land it over the assessment?"\nchanges = "A model found a hole"\ndefault = "back"\n' \
    > "$new/evidence/security.toml"
  version=$(python3 "$ROOT/bin/fm_gate_assess.py" version)
  jq -n --arg v "$version" '[{version: $v, at: "t", cases: [{case: "S1", expected: "fail", got: "fail", proof: "p"}]}]' \
    > "$new/calibration/security.json"
  cat > "$home/bin/tea" <<'SH'
#!/bin/sh
for a; do last=$a; done
case $last in
  */pulls/7) printf '{"title": "Add a command", "user": {"login": "worker"}, "head": {"ref": "fm/add"}}\n' ;;
  *) printf '{"workflow_runs": []}\n' ;;
esac
SH
  cat > "$home/bin/ant" <<'SH'
#!/bin/sh
dir=$(dirname "$0")/../ant
case "$1 $2" in
  "messages:batches create") cat > "$dir/request.json"; echo submitted >> "$dir/calls"; printf '{"id": "msgbatch_test"}\n' ;;
  "messages:batches retrieve") [ -e "$dir/running" ] && printf '{"processing_status": "in_progress"}\n' \
    || printf '{"processing_status": "ended"}\n' ;;
  "messages:batches results") cat "$dir/results.jsonl" ;;
  *) exit 2 ;;
esac
SH
  chmod +x "$home/bin/tea" "$home/bin/ant"
  fm_git_init_commit "$home/repo"
  git -C "$home/repo" branch -M main
  printf 'fn main() {}\n' > "$home/repo/main.rs"
  commit "$home/repo" base
  git -C "$home/repo" checkout -qb change
  printf 'fn main() { serve(); }\n' > "$home/repo/main.rs"
  commit "$home/repo" change
  gate "$home" adopt demo "$new" --words "turn it on" > /dev/null || fail "$1: adopt failed"
  printf '%s\n' "$home"
}

# What each model said: <home> <opus answer> <sonnet answer>, each JSON or "errored".
models_say() {
  local home=$1 i=0 said
  : > "$home/ant/results.jsonl"
  for said in "$2" "$3"; do
    if [ "$said" = errored ]; then
      jq -cn --arg id "security-$i" '{custom_id: $id, result: {type: "errored"}}' >> "$home/ant/results.jsonl"
    else
      jq -cn --arg id "security-$i" --arg t "$said" '{custom_id: $id, result: {type: "succeeded", message: {stop_reason: "end_turn",
        usage: {input_tokens: 80000, output_tokens: 600}, content: [{type: "text", text: $t}]}}}' >> "$home/ant/results.jsonl"
    fi
    i=$((i + 1))
  done
}

finding() {  # <severity> <confidence> <title>
  printf '{"severity": "%s", "confidence": "%s", "title": "%s", "location": "main.rs:1", "attacker": "any user", "exploit": "reads every file", "fix": "check read"}' "$1" "$2" "$3"
}
PASSES='{"verdict": "pass", "summary": "no problem", "findings": []}'

gate_pr() {  # <home> -> the gate's output; its exit code in GATE_RC
  local home=$1 head base
  head=$(git -C "$home/repo" rev-parse change)
  base=$(git -C "$home/repo" rev-parse main)
  GATE_RC=0
  PATH="$home/bin:$PATH" gate "$home" pr https://forge.example/o/r/pulls/7 --login x --head "$head" --base "$base" \
    --repo "$home/repo" 2>&1 || GATE_RC=$?
}

reviewed() {  # <home>
  gate "$home" record demo review --head "$(git -C "$1/repo" rev-parse change)" --result pass --by reviewer --proof p > /dev/null \
    || fail "the review could not be recorded"
}

test_an_assessment_block_sends_the_change_back() {
  local home out
  home=$(make_assessed block '"review", "security"' '')
  reviewed "$home"
  out=$(gate_pr "$home"; echo "rc=$GATE_RC")
  assert_contains "$out" "rc=11" "block: the first run at a head did not wait for the assessment"
  assert_contains "$out" "the assessment was submitted (Batch msgbatch_test)" "block: the submission was not named: $out"
  : > "$home/ant/running"
  gate_pr "$home" > /dev/null
  rm "$home/ant/running"
  jq -e '[.requests[].params | .model] == ["claude-opus-5-5", "claude-sonnet-5-5"]
    and all(.requests[].params; .output_config.effort == "high" and .output_config.format.type == "json_schema")' \
    "$home/ant/request.json" > /dev/null || fail "block: the Batch did not ask both models at effort high"
  jq -r '.requests[0].params.messages[0].content' "$home/ant/request.json" | grep -F '+fn main() { serve(); }' > /dev/null \
    || fail "block: the model was not shown the change"
  assert_equals 1 "$(wc -l < "$home/ant/calls" | tr -d ' ')" "block: a running assessment was submitted twice"
  models_say "$home" "$PASSES" "{\"verdict\": \"block\", \"summary\": \"hole\", \"findings\": [$(finding high medium 'reads skip protections')]}"
  out=$(gate_pr "$home"; echo "rc=$GATE_RC")
  assert_contains "$out" "rc=10" "block: one model blocking did not send the change back"
  assert_contains "$out" "gate-why: security: high: reads skip protections at main.rs:1 - reads every file [claude-sonnet-5-5]" \
    "block: the finding was not given to the worker: $out"
  jq -e 'select(.producer == "assessment") | .result == "fail" and (.version | startswith("security-p1-"))
    and (.models | length) == 2 and .models[1].findings[0].title == "reads skip protections" and .cost_usd > 0' \
    "$home/data/charters/demo.gate/results.jsonl" > /dev/null || fail "block: the assessment was not recorded as a gate fact"
  printf 'fn main() { serve(); log(); }\n' > "$home/repo/main.rs"
  commit "$home/repo" again
  gate_pr "$home" > /dev/null
  expect_code 11 "$GATE_RC" "block: the result counted for a head it did not assess"
  assert_equals 2 "$(wc -l < "$home/ant/calls" | tr -d ' ')" "block: a new head was not assessed again"
  pass "an assessment block sends the change back, and counts only for the head it assessed"
}

test_an_assessment_pass_does_not_block() {
  local home out
  home=$(make_assessed pass '"review", "security"' '')
  gate_pr "$home" > /dev/null
  models_say "$home" "$PASSES" "$PASSES"
  gate_pr "$home" > /dev/null
  expect_code 11 "$GATE_RC" "pass: a change without its review landed on the assessment"
  reviewed "$home"
  out=$(gate_pr "$home"; echo "rc=$GATE_RC")
  assert_contains "$out" "rc=0" "pass: a passing assessment held up a reviewed change: $out"
  assert_contains "$out" "gate-note: security: assessed by claude-opus-5-5 and claude-sonnet-5-5 for 0.25 USD (Batch msgbatch_test)" \
    "pass: the cost was not shown: $out"
  out=$(gate "$home" spend demo)
  assert_contains "$out" "spend: 0.25 USD on 1 assessments of 1 heads" "pass: the spend was not totalled: $out"
  pass "a passing assessment does not block, and its cost is shown"
}

test_an_assessment_that_did_not_finish_is_no_result() {
  local home out
  home=$(make_assessed unfinished '"review", "security"' '')
  reviewed "$home"
  : > "$home/ant/running"
  gate_pr "$home" > /dev/null
  out=$(gate_pr "$home"; echo "rc=$GATE_RC")
  assert_contains "$out" "rc=11" "unfinished: a running assessment did not wait"
  assert_contains "$out" "the assessment is running (Batch msgbatch_test" "unfinished: the wait was not explained: $out"
  rm "$home/ant/running"
  models_say "$home" "$PASSES" errored
  out=$(gate_pr "$home"; echo "rc=$GATE_RC")
  assert_contains "$out" "rc=11" "unfinished: a pass from one model alone landed"
  assert_contains "$out" "claude-sonnet-5-5: the request errored" "unfinished: the missing answer was not named: $out"
  pass "an assessment counts only once every model has answered"
}

test_a_rebuttal_goes_to_the_person() {
  local home out head question
  home=$(make_assessed rebut '"review", "security"' '')
  reviewed "$home"
  gate_pr "$home" > /dev/null
  models_say "$home" "{\"verdict\": \"block\", \"summary\": \"hole\", \"findings\": [$(finding critical high 'passwd sets any password')]}" "$PASSES"
  gate_pr "$home" > /dev/null
  expect_code 10 "$GATE_RC" "rebut: the block did not send the change back"
  head=$(git -C "$home/repo" rev-parse change)
  gate "$home" rebut demo security --head "$head" --by add --words "passwd checks super two lines below" > /dev/null \
    || fail "rebut: the rebuttal was not recorded"
  out=$(gate_pr "$home"; echo "rc=$GATE_RC")
  assert_contains "$out" "rc=20" "rebut: a rebuttal did not turn the block into a question"
  question=$(sed -n 's/^gate-question: //p' <<< "$out")
  [ -f "$question" ] || fail "rebut: no question file: $out"
  assert_contains "$(cat "$question")" "**Land it over the assessment?**" "rebut: the question is wrong"
  assert_contains "$(cat "$question")" "passwd sets any password" "rebut: the finding is not in the question"
  assert_contains "$(cat "$question")" "the worker's rebuttal: passwd checks super two lines below" "rebut: the rebuttal is not in the question"
  assert_contains "$(cat "$question")" "**Checked:** review passed" "rebut: the checked line is wrong: $(cat "$question")"
  assert_contains "$(cat "$question")" "(A) send it back, *default*" "rebut: the default is not to send it back"
  assert_equals 5 "$(wc -l < "$question" | tr -d ' ')" "rebut: the question is not five lines"
  gate "$home" record demo security --producer person --head "$head" --result pass --by person --proof "chat" > /dev/null \
    || fail "rebut: the person's answer was not recorded"
  gate_pr "$home" > /dev/null
  expect_code 0 "$GATE_RC" "rebut: the person's yes did not settle the question"
  pass "a rebuttal never clears a block: it becomes a question for the person"
}

test_a_medium_finding_does_not_block() {
  local home out
  home=$(make_assessed medium '"review", "security"' '')
  reviewed "$home"
  gate_pr "$home" > /dev/null
  models_say "$home" "{\"verdict\": \"block\", \"summary\": \"said block\", \"findings\": [$(finding medium high 'cache trusts any origin')]}" "$PASSES"
  out=$(gate_pr "$home"; echo "rc=$GATE_RC")
  assert_contains "$out" "rc=0" "medium: a medium finding blocked: $out"
  assert_contains "$out" "gate-note: security: follow-up: medium, high confidence: cache trusts any origin at main.rs:1" \
    "medium: the finding was not marked for a follow-up: $out"
  pass "a medium finding never blocks; it becomes a follow-up note"
}

test_a_reported_assessment_never_blocks() {
  local home out
  home=$(make_assessed report '"review"' '"security"')
  reviewed "$home"
  out=$(gate_pr "$home"; echo "rc=$GATE_RC")
  assert_contains "$out" "rc=0" "report: a reported-only assessment held up the change: $out"
  [ -s "$home/ant/request.json" ] || fail "report: the assessment was not submitted"
  models_say "$home" "{\"verdict\": \"block\", \"summary\": \"hole\", \"findings\": [$(finding critical high 'setuid kept')]}" "$PASSES"
  out=$(gate_pr "$home"; echo "rc=$GATE_RC")
  assert_contains "$out" "rc=0" "report: a reported-only block held up the change: $out"
  assert_contains "$out" "gate-note: security: reported only, does not block: critical: setuid kept" "report: the finding was not reported: $out"
  out=$(gate_pr "$home"; echo "rc=$GATE_RC")
  assert_contains "$out" "rc=0" "report: the recorded block counted on the next run: $out"
  pass "a reported-only assessment is shown and never blocks"
}

fm_test_run \
  test_decision_properties_hold \
  test_a_report_is_judged_by_the_same_gate \
  test_only_proven_stricter_rules_are_adopted_without_the_person \
  test_a_target_is_relaxed_only_by_the_person \
  test_record_takes_only_recorded_evidence \
  test_schema_changes_need_an_upgrade_test \
  test_decision_records_may_be_edited_but_not_changed \
  test_an_assessment_block_sends_the_change_back \
  test_an_assessment_pass_does_not_block \
  test_an_assessment_that_did_not_finish_is_no_result \
  test_a_rebuttal_goes_to_the_person \
  test_a_medium_finding_does_not_block \
  test_a_reported_assessment_never_blocks
