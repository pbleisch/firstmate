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

# A home whose gate reads a writ ledger, with fakes on PATH for the forge, writ and corpus:
#   tea      answers the pull request with head ref $FAKE_PR_REF, and no CI runs
#   writ     reads <ledger>/grants, lines "<entry> <state> <word>", and needs the --at commit
#            to be readable from the ledger clone, which holds none of the corpus's commits
#   corpus   export prints the export.json the corpus holds at that commit
# The repository's docs/ carry export.json and the schemas; main holds decision 0001.
make_ledger_gate() {  # <name> -> case dir (home, repo, ledger, new)
  local dir="$TMP_ROOT/$1"
  mkdir -p "$dir/home/data/charters" "$dir/home/fakebin" "$dir/new/evidence" "$dir/new/checks"
  git -C "$dir" init -q "$dir/home/ledger"
  : > "$dir/home/ledger/grants"
  : > "$dir/home/signers"
  cat > "$dir/home/fakebin/tea" <<'SH'
#!/bin/sh
case "$*" in
  */pulls/*) printf '{"title":"t","user":{"login":"worker"},"head":{"ref":"%s"}}\n' "$FAKE_PR_REF" ;;
  *) printf '{"workflow_runs":[]}\n' ;;
esac
SH
  cat > "$dir/home/fakebin/writ" <<'SH'
#!/bin/sh
clone=$2 cmd=$3
case $cmd in check) entry=$4 at=$6 ;; status) at=$5 ;; *) exit 2 ;; esac
git -C "$clone" cat-file -e "$at^{commit}" 2>/dev/null || { echo "no commit $at" >&2; exit 2; }
if [ "$cmd" = check ]; then
  grep -q "^$entry granted " "$clone/grants" && { echo "ratified: $entry matches act fakeact00001"; exit 0; }
  echo "not approved: $entry"; exit 10
fi
awk 'BEGIN { printf "{\"entries\":[" } NF { printf "%s{\"entry\":\"%s\",\"state\":\"%s\",\"word\":\"%s\"}", n++ ? "," : "", $1, $2, $3 }
     END { print "]}" }' "$clone/grants"
SH
  # shellcheck disable=SC2016 # the fake expands it, not this shell
  printf '#!/bin/sh\ncat "$4/export.json"\n' > "$dir/home/fakebin/corpus"
  printf '#!/bin/sh\nexit 0\n' > "$dir/new/checks/ok.sh"
  chmod +x "$dir/home/fakebin/"* "$dir/new/checks/ok.sh"
  local ledger='"--ledger", "ledger", "--writ", "fakebin/writ", "--signers", "signers"'
  cat > "$dir/new/rules.toml" <<'TOML'
repository = "https://forge.example/o/r"
[work]
code = ["ok"]
[[when]]
paths = [".gitea/*", "AGENTS.md"]
needs = ["owner-rules"]
[[when]]
paths = ["docs/decision/*"]
needs = ["decisions"]
TOML
  printf 'producer = "firstmate"\nsource = "run"\nrun = ["ok.sh"]\n' > "$dir/new/evidence/ok.toml"
  printf 'producer = "firstmate"\nsource = "run"\nrun = ["approved-rules.py", %s, "--project", "demo", "--at", "base"]\n[ask]\nquestion = "Change the rules?"\nchanges = "It changes the rules"\n' \
    "$ledger" > "$dir/new/evidence/owner-rules.toml"
  printf 'producer = "firstmate"\nsource = "run"\nrun = ["decisions-ratified.py", %s]\n[ask]\nquestion = "Change a decision?"\nchanges = "It changes a decision"\n' \
    "$ledger" > "$dir/new/evidence/decisions.toml"
  FM_HOME="$dir/home" HOME="$dir/home" "$GATE" adopt demo "$dir/new" --words "turn it on" > /dev/null || fail "$1: adopt failed"
  fm_git_init_commit "$dir/repo"
  mkdir -p "$dir/repo/docs/_schema" "$dir/repo/docs/decision"
  printf 'hash: [statement, steps, out_of_scope, stopping_point]\n' > "$dir/repo/docs/_schema/breakdown.yaml"
  printf 'hash: [statement, checks, out_of_scope, stopping_point]\n' > "$dir/repo/docs/_schema/deliverable.yaml"
  jq -n '{entries: [
    {id: "breakdown:demo-steps", type: "breakdown", fields: {steps: [{id: "build-host", rule_changes: [
      {project: "demo", paths: [".gitea/workflows/build.yml"], why: "the step adds the first CI job"},
      {project: "other", paths: ["AGENTS.md"], why: "another project"}]}]}},
    {id: "deliverable:lone", type: "deliverable", fields: {rule_changes: [{project: "demo", paths: [".gitea/*", "AGENTS.md"]}]}}]}' \
    > "$dir/repo/docs/export.json"
  printf -- '---\nid: 0001-old\nfields:\n  statement: We use A.\n---\n\n## Decision\n\nWe use A.\n' > "$dir/repo/docs/decision/0001-old.md"
  commit "$dir/repo" base
  printf '%s\n' "$dir"
}

pr_gate() {  # <case dir> <branch> -> the gate's output; exit is the gate's
  local dir=$1
  FM_HOME="$dir/home" HOME="$dir/home" PATH="$dir/home/fakebin:$PATH" FAKE_PR_REF=$2 \
    "$GATE" pr https://forge.example/o/r/pulls/1 --login x --repo "$dir/repo" \
    --base "$(git -C "$dir/repo" rev-parse main)" --head "$(git -C "$dir/repo" rev-parse HEAD)"
}

test_an_approved_step_covers_only_the_rule_changes_it_names() {
  local dir out rc=0
  dir=$(make_ledger_gate step)
  printf 'breakdown:demo-steps granted ratified\n' > "$dir/home/ledger/grants"
  git -C "$dir/repo" checkout -qb fm/build-host
  mkdir -p "$dir/repo/.gitea/workflows"
  printf 'on: push\n' > "$dir/repo/.gitea/workflows/build.yml"
  commit "$dir/repo" "add the build job"
  out=$(pr_gate "$dir" fm/build-host) || fail "step: a covered rule change did not land: $out"
  assert_contains "$out" "gate: LAND" "step: a covered rule change did not land"
  assert_contains "$out" "gate-note: owner-rules: approved-rules: covered by step build-host of breakdown:demo-steps" \
    "step: the approval that covers it was not shown"
  assert_contains "$out" "fakeact00001" "step: the act behind the approval was not shown"

  printf 'more\n' > "$dir/repo/AGENTS.md"
  commit "$dir/repo" "and an agent rule"
  out=$(pr_gate "$dir" fm/build-host) || rc=$?
  expect_code 20 "$rc" "step: a rule change the step does not name"
  assert_contains "$out" "not covered: AGENTS.md" "step: the uncovered path was not named"
  rc=0
  out=$(pr_gate "$dir" fm/lone) || rc=$?
  expect_code 20 "$rc" "step: a lone deliverable with no grant"
  assert_contains "$out" "no approved deliverable or step is named lone" "step: the missing approval was not named"
  printf 'deliverable:lone granted approved\n' > "$dir/home/ledger/grants"
  rc=0
  out=$(pr_gate "$dir" fm/lone) || rc=$?
  expect_code 20 "$rc" "step: an approved deliverable whose schema does not bind rule_changes"
  assert_contains "$out" "its schema does not bind a rule_changes list" "step: the unbound list was not named"
  git -C "$dir/repo" checkout -q main
  printf 'hash: [statement, checks, out_of_scope, stopping_point, rule_changes]\n' > "$dir/repo/docs/_schema/deliverable.yaml"
  commit "$dir/repo" "bind rule_changes"
  git -C "$dir/repo" checkout -q fm/build-host
  git -C "$dir/repo" merge -q main -m "merge main"
  out=$(pr_gate "$dir" fm/lone) || fail "step: an approved deliverable that names its rule changes did not land: $out"
  assert_contains "$out" "covered by deliverable:lone" "step: the deliverable's approval was not shown"
  pass "an approval on the ledger lands the rule changes its step or deliverable names, and only those"
}

test_drafted_decisions_land_and_ratified_ones_ask() {
  local dir out rc=0
  dir=$(make_ledger_gate decide)
  printf 'decision:0001-old granted ratified\n' > "$dir/home/ledger/grants"
  git -C "$dir/repo" checkout -qb fm/draft
  printf -- '---\nid: 0002-new\nfields:\n  statement: Proposed, use B.\n---\n\n## Decision\n\nRecommended: B.\n' \
    > "$dir/repo/docs/decision/0002-new.md"
  commit "$dir/repo" "draft 0002"
  out=$(pr_gate "$dir" fm/draft) || fail "decide: a drafted decision did not land: $out"
  assert_contains "$out" "gate-note: decisions: decisions: unratified drafts only: adds decision:0002-new" \
    "decide: the draft was not named"

  printf -- '---\nid: 0002-new\nfields:\n  statement: Use B.\n  quote: yes, B\n---\n\n## Decision\n\nB.\n' \
    > "$dir/repo/docs/decision/0002-new.md"
  commit "$dir/repo" "mark 0002"
  out=$(pr_gate "$dir" fm/draft) || rc=$?
  expect_code 20 "$rc" "decide: a decision marked ratified in the file"
  assert_contains "$out" "marks decision:0002-new ratified in the file (quote)" "decide: the mark was not named"

  git -C "$dir/repo" checkout -q main && git -C "$dir/repo" checkout -qb fm/edit
  printf '\n## Consequences\n\nMore.\n' >> "$dir/repo/docs/decision/0001-old.md"
  commit "$dir/repo" "edit 0001"
  rc=0
  out=$(pr_gate "$dir" fm/edit) || rc=$?
  expect_code 20 "$rc" "decide: an edit to a ratified decision"
  assert_contains "$out" "edits decision:0001-old (ratified)" "decide: the ratified edit was not named"
  pass "a drafted decision lands, and an edit to a ratified one or a mark in the file asks"
}

test_without_a_ledger_every_decision_counts_as_ratified() {
  local repo="$TMP_ROOT/noledger" rc=0 out
  fm_git_init_commit "$repo"
  mkdir -p "$repo/docs/decision"
  printf -- '---\nid: 0001-old\n---\n\n## Decision\n\nA.\n' > "$repo/docs/decision/0001-old.md"
  commit "$repo" base
  git -C "$repo" checkout -qb change
  printf 'More.\n' >> "$repo/docs/decision/0001-old.md"
  commit "$repo" edit
  out=$(run_check "$repo" docs/decision/0001-old.md decisions-ratified.py) || rc=$?
  expect_code 10 "$rc" "no ledger: an edit to an existing decision"
  assert_contains "$out" "edits decision:0001-old (ratified: the repository has no ledger)" "no ledger: the edit was not named"
  git -C "$repo" reset -q --hard main
  printf -- '---\nid: 0002-new\n---\n\n## Decision\n\nB.\n' > "$repo/docs/decision/0002-new.md"
  commit "$repo" add
  rc=0
  out=$(run_check "$repo" docs/decision/0002-new.md decisions-ratified.py) || rc=$?
  expect_code 10 "$rc" "no ledger: a new decision"
  assert_contains "$out" "a decision in the file is its own ratification" "no ledger: the new decision was not named"
  pass "with no ledger, adding or editing any decision still asks"
}

fm_test_run \
  test_decision_properties_hold \
  test_an_approved_step_covers_only_the_rule_changes_it_names \
  test_drafted_decisions_land_and_ratified_ones_ask \
  test_without_a_ledger_every_decision_counts_as_ratified \
  test_a_report_is_judged_by_the_same_gate \
  test_only_proven_stricter_rules_are_adopted_without_the_person \
  test_a_target_is_relaxed_only_by_the_person \
  test_record_takes_only_recorded_evidence \
  test_schema_changes_need_an_upgrade_test \
  test_decision_records_may_be_edited_but_not_changed
