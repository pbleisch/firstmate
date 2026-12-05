#!/usr/bin/env bash
# Tests for bin/fm-landing-undo.py, the undo of a landing that broke its target
# branch, and the one exception bin/fm-pr-merge.sh --landing-undo makes for it.
# Forgejo is a tea mock that reads commits from a local bare repository standing
# in for the forge's git remote, reached through a url.insteadOf rewrite; the
# undo is merged through the real bin/fm-pr-merge.sh and its content guard.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
fm_git_identity fmtest fmtest@example.invalid

UNDO="$ROOT/bin/fm-landing-undo.sh"
GATE="$ROOT/bin/fm-landing-gate.py"
TMP_ROOT=$(fm_test_tmproot fm-landing-undo-tests)
JQ_BIN=$(command -v jq) || fail "these tests read tea's JSON with the real jq, which was not found"

FJ_HOST=forgejo.example
FJ_REPO_URL="https://$FJ_HOST/fixture/fixture-repo"

# A tea mock. Commits, trees and the branch head come from origin.git; workflow
# runs from runs.json (filtered like the forge does), each run's jobs from
# jobs-<run>.json and each job's log from log-<job>.txt; pull request <n> from
# pr-<n>.json. Opening a pull request writes pr-8.json for the pushed branch, and
# a merge POST marks it merged. Every call is logged to tea.log.
add_tea_mock() {
  local case_dir=$1
  mkdir -p "$case_dir/fakebin"
  cat > "$case_dir/fakebin/tea" <<'SH'
#!/usr/bin/env bash
set -u
d=$(dirname "$FM_TEST_TEA_LOG")
printf '%s\n' "$*" >> "$FM_TEST_TEA_LOG"
if [ "${1:-} ${2:-}" = "login list" ]; then
  printf '[{"name":"fm-fixture","url":"https://forgejo.example","ssh_host":"","user":"","default":"false"}]\n'
  exit 0
fi
[ "${1:-}" = api ] || exit 0
shift
endpoint= method=GET head= title=
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method=$2; shift 2 ;;
    --login|--repo) shift 2 ;;
    -f)
      case "$2" in head=*) head=${2#head=} ;; title=*) title=${2#title=} ;; esac
      shift 2
      ;;
    /repos/*) endpoint=${1#/repos/\{owner\}/\{repo\}}; shift ;;
    *) shift ;;
  esac
done
git=(git --git-dir="$d/origin.git")
case "$method $endpoint" in
  "GET /branches/"*)
    printf '{"commit":{"id":"%s"}}\n' "$("${git[@]}" rev-parse "refs/heads/${endpoint#/branches/}")" ;;
  "GET /git/commits/"*)
    sha=${endpoint#/git/commits/}
    jq -n --arg tree "$("${git[@]}" rev-parse "$sha^{tree}")" \
      --argjson parents "$("${git[@]}" rev-list --parents -n1 "$sha" | jq -R 'split(" ")[1:] | map({sha: .})')" \
      '{commit: {tree: {sha: $tree}}, parents: $parents}' ;;
  "GET /actions/runs?"*)
    jq -c --arg q "$endpoint" '{workflow_runs: [.[] | . as $r | select(
      ($q | contains("event=" + $r.event)) and (($q | contains("head_sha=") | not) or ($q | contains("head_sha=" + $r.head_sha)))
      and (($q | contains("status=failure") | not) or $r.conclusion == "failure"))]}' "$d/runs.json" ;;
  "GET /actions/runs/"*/jobs) n=${endpoint#/actions/runs/}; cat "$d/jobs-${n%/jobs}.json" ;;
  "GET /actions/jobs/"*/logs) n=${endpoint#/actions/jobs/}; cat "$d/log-${n%/logs}.txt" 2>/dev/null ;;
  "POST /actions/runs/"*/rerun-failed-jobs) printf '{}\n' ;;
  "GET /pulls?"*) jq -s '[.[] | select(.state == "open")]' "$d"/pr-*.json ;;
  "POST /pulls")
    n=$(cat "$d/next-pr" 2>/dev/null || printf 8)
    printf '%s\n' "$((n + 1))" > "$d/next-pr"
    jq -n --argjson n "$n" --arg head "$head" --arg title "$title" --arg sha "$("${git[@]}" rev-parse "refs/heads/$head")" \
      '{number: $n, html_url: ("https://forgejo.example/fixture/fixture-repo/pulls/" + ($n | tostring)), state: "open",
        mergeable: true, merged: false, draft: false, title: $title, user: {login: "fm"}, head: {sha: $sha, ref: $head},
        base: {ref: "main"}}' > "$d/pr-$n.json"
    cat "$d/pr-$n.json" ;;
  "POST /pulls/"*/merge)
    # The forge's merge: a merge commit of the head into main.
    n=${endpoint#/pulls/}; n=${n%/merge}
    head=$(jq -r .head.sha "$d/pr-$n.json")
    tree=$("${git[@]}" merge-tree --write-tree main "$head")
    merge=$("${git[@]}" commit-tree "$tree" -p main -p "$head" -m "Merge pull request $n")
    "${git[@]}" update-ref refs/heads/main "$merge"
    jq --arg m "$merge" '.merged = true | .state = "closed" | .merge_commit_sha = $m' "$d/pr-$n.json" > "$d/pr.tmp" \
      && mv "$d/pr.tmp" "$d/pr-$n.json"
    printf '{}\n' ;;
  "GET /pulls/"*/files*|"GET /pulls/"*/commits*) printf '[]\n' ;;
  "GET /pulls/"*) cat "$d/pr-${endpoint#/pulls/}.json" ;;
  "GET /commits/"*/status*)
    case "$endpoint" in
      *page=1|*page=1\&*) cat "$d/status.json" ;;
      *) printf '{"state":"","total_count":0,"statuses":[]}\n' ;;
    esac ;;
  "GET ") printf '{"default_merge_style":"merge"}\n' ;;
  *) printf '{"message":"the mock does not answer %s %s"}\n' "$method" "$endpoint" ;;
esac
exit 0
SH
  chmod +x "$case_dir/fakebin/tea"
  ln -sf "$JQ_BIN" "$case_dir/fakebin/jq"
}

status() {  # <case-dir> <state>
  printf '{"state":"%s","total_count":1,"statuses":[{"context":"ci","status":"%s"}]}\n' "$2" "$2" > "$1/status.json"
}

# set_run <case-dir> <run-id> <sha> <conclusion> [attempt]: the push run of
# workflow ci.yml on <sha>, with one job "build" (id run*10) of that conclusion.
set_run() {
  local case_dir=$1 id=$2 sha=$3 conclusion=$4 attempt=${5:-1}
  jq --argjson id "$id" --arg sha "$sha" --arg c "$conclusion" --argjson a "$attempt" \
    '[.[] | select(.id != $id)] + [{id: $id, event: "push", head_sha: $sha, status: "completed", conclusion: $c,
      path: "ci.yml@refs/heads/main", html_url: ("https://ci/" + ($id | tostring)), run_attempt: $a,
      completed_at: ("t" + ($a | tostring))}]' "$case_dir/runs.json" > "$case_dir/runs.tmp"
  mv "$case_dir/runs.tmp" "$case_dir/runs.json"
  printf '{"jobs":[{"id":%s,"name":"build","conclusion":"%s","html_url":"https://ci/job/%s"}]}\n' \
    "$((id * 10))" "$conclusion" "$id" > "$case_dir/jobs-$id.json"
  printf 'ok\n--- FAIL: TestSegments (0.01s)\nFAIL\n' > "$case_dir/log-$((id * 10)).txt"
}

# land <case-dir> <pr-number> <file> [<content>]: change <file> on a branch,
# merge it into main with a merge commit, push, and record the gate's LAND for
# it with the branch head it passed. Echoes the merge commit.
land() {
  local case_dir=$1 n=$2 file=$3 content=${4:-"change $2"} head merge
  git -C "$case_dir/src" checkout -q -b "change-$n" main
  mkdir -p "$(dirname "$case_dir/src/$file")"
  printf '%s\n' "$content" > "$case_dir/src/$file"
  git -C "$case_dir/src" add -A && git -C "$case_dir/src" commit -qm "change $n"
  head=$(git -C "$case_dir/src" rev-parse HEAD)
  git -C "$case_dir/src" checkout -q main
  git -C "$case_dir/src" merge -q --no-ff -m "Merge change $n" "change-$n"
  git -C "$case_dir/src" push -q origin main "change-$n"
  merge=$(git -C "$case_dir/src" rev-parse HEAD)
  jq -n --arg sha "$merge" --arg head "$head" --argjson n "$n" \
    '{number: $n, html_url: ("https://forgejo.example/fixture/fixture-repo/pulls/" + ($n | tostring)), state: "closed",
      merged: true, merge_commit_sha: $sha, title: ("Change " + ($n | tostring)), head: {sha: $head, ref: ("change-" + ($n | tostring))},
      base: {ref: "main"}}' > "$case_dir/pr-$n.json"
  printf '{"link":"%s/pulls/%s","on":"%s","answer":"LAND","why":[],"rules":"x","at":"now"}\n' \
    "$FJ_REPO_URL" "$n" "$head" >> "$case_dir/home/data/charters/fixture.gate/decisions.jsonl"
  printf '%s\n' "$merge"
}

# make_case <name>: a home with an adopted gate for the fixture repository that
# names undo work, a bare repository with one green commit on main, and the mock.
make_case() {
  local case_dir="$TMP_ROOT/$1" new="$TMP_ROOT/$1/new-gate"
  mkdir -p "$case_dir/home/state" "$case_dir/home/data/charters" "$case_dir/home/config" "$case_dir/user-home" "$new/evidence"
  fm_test_tasks_toml "$case_dir/home/.tasks.toml"
  printf '%s\n' '## In flight' '' '## Queued' '' '## Done' > "$case_dir/home/data/backlog.md"
  printf 'repository = "%s"\n[work]\ncode = ["build"]\nundo = ["restores", "broken"]\n' "$FJ_REPO_URL" > "$new/rules.toml"
  printf 'producer = "ci"\nsource = "job"\njob = "build"\n' > "$new/evidence/build.toml"
  printf 'producer = "firstmate"\nsource = "restores"\n' > "$new/evidence/restores.toml"
  printf 'producer = "firstmate"\nsource = "broken"\n' > "$new/evidence/broken.toml"
  FM_HOME="$case_dir/home" "$GATE" adopt fixture "$new" --words "undo a landing that breaks main" > /dev/null \
    || fail "$1: the gate was not adopted"
  fm_git_init_commit "$case_dir/src"
  git -C "$case_dir/src" branch -M main
  mkdir -p "$case_dir/src/pkg"
  printf 'v1\n' > "$case_dir/src/pkg/segments.go"
  git -C "$case_dir/src" add -A && git -C "$case_dir/src" commit -qm base
  git clone -q --bare "$case_dir/src" "$case_dir/origin.git"
  git -C "$case_dir/src" remote add origin "file://$case_dir/origin.git"
  printf '[url "file://%s/origin.git"]\n\tinsteadOf = %s.git\n' "$case_dir" "$FJ_REPO_URL" > "$case_dir/gitconfig"
  printf '[]\n' > "$case_dir/runs.json"
  set_run "$case_dir" 1 "$(git -C "$case_dir/src" rev-parse main)" success
  status "$case_dir" success
  : > "$case_dir/tea.log"
  add_tea_mock "$case_dir"
  printf '%s\n' "$case_dir"
}

sweep() {  # <case-dir>
  FM_HOME="$1/home" FM_TEST_TEA_LOG="$1/tea.log" GIT_CONFIG_GLOBAL="$1/gitconfig" HOME="$1/user-home" \
    PATH="$1/fakebin:$PATH" bash "$UNDO" sweep 2> "$1/sweep.err"
}

landings() {  # <case-dir>
  cat "$1/home/data/charters/fixture.gate/landings.jsonl" 2>/dev/null
}

# A landing that broke main and failed again on its one re-run: the case's
# second landing on top of a green first one. Echoes the merge commit.
break_main() {  # <case-dir> <pr-number> <file> [<run-id>]
  local case_dir=$1 n=$2 file=$3 run=${4:-$(($2 * 100))} merge out
  merge=$(land "$case_dir" "$n" "$file")
  set_run "$case_dir" "$run" "$merge" failure
  out=$(sweep "$case_dir")
  [ -z "$out" ] || fail "break: the re-run should be silent, got: $out"
  assert_grep "actions/runs/$run/rerun-failed-jobs" "$case_dir/tea.log" "break: the failed checks were not re-run"
  set_run "$case_dir" "$run" "$merge" failure 2
  printf '%s\n' "$merge"
}

test_green_main_keeps_the_landing() {
  local case_dir merge out
  case_dir=$(make_case green)
  merge=$(land "$case_dir" 7 pkg/segments.go v2)
  out=$(sweep "$case_dir")
  [ -z "$out" ] || fail "green: checks not yet run should be silent, got: $out"
  set_run "$case_dir" 700 "$merge" success
  out=$(sweep "$case_dir")
  [ -z "$out" ] || fail "green: a green landing should be silent, got: $out"
  assert_contains "$(landings "$case_dir")" '"state":"kept"' "green: the landing was not recorded kept"
  grep -q rerun-failed-jobs "$case_dir/tea.log" && fail "green: a green landing was re-run"
  pass "a landing whose checks pass on the target branch is kept, silently"
}

test_a_failure_that_passes_on_its_rerun_is_kept() {
  local case_dir merge out
  case_dir=$(make_case flaky)
  merge=$(land "$case_dir" 7 pkg/segments.go v2)
  set_run "$case_dir" 700 "$merge" failure
  out=$(sweep "$case_dir")
  [ -z "$out" ] || fail "flaky: the re-run should be silent, got: $out"
  out=$(sweep "$case_dir")
  [ -z "$out" ] || fail "flaky: a re-run not yet finished should be silent, got: $out"
  assert_equals 1 "$(grep -c rerun-failed-jobs "$case_dir/tea.log")" "flaky: the failed checks were re-run more than once"
  set_run "$case_dir" 700 "$merge" success 2
  out=$(sweep "$case_dir")
  assert_contains "$out" "passed on one re-run; kept" "flaky: the kept landing was not reported"
  [ -z "$(sweep "$case_dir")" ] || fail "flaky: the kept landing was reported twice"
  assert_absent "$case_dir/home/state/landing-undo/undo-fixture-7.meta" "flaky: an undo was made"
  pass "a failure that passes on its one re-run keeps the landing"
}

test_a_failure_that_holds_is_undone_to_the_exact_tree() {
  local case_dir merge before out guard
  case_dir=$(make_case undo)
  before=$(git -C "$case_dir/src" rev-parse "main^{tree}")
  merge=$(break_main "$case_dir" 7 pkg/segments.go)
  out=$(sweep "$case_dir")
  assert_contains "$out" "undid $FJ_REPO_URL/pulls/7: the target branch failed build (TestSegments) after it landed; restored ${before:0:12} by $FJ_REPO_URL/pulls/8" \
    "undo: the digest line is wrong: $out $(cat "$case_dir/sweep.err")"
  assert_contains "$out" "back: $FJ_REPO_URL/pulls/7 branch change-7 failing: build (TestSegments)" \
    "undo: the change was not sent back with its failing tests"
  assert_equals "$before" "$(git --git-dir="$case_dir/origin.git" rev-parse "refs/heads/fm-undo/7^{tree}")" \
    "undo: the undo does not hold the tree from before the landing"
  assert_equals "$merge" "$(git --git-dir="$case_dir/origin.git" rev-parse "refs/heads/fm-undo/7^")" \
    "undo: the undo is not a commit on top of the landing"
  assert_grep "pulls/8/merge" "$case_dir/tea.log" "undo: the undo was not merged"
  guard="$case_dir/home/state/landing-undo/undo-fixture-7.merge-guard"
  assert_grep "stale-tree" "$guard" "undo: the content guard did not see the old tree"
  assert_grep '"answer":"REWORK"' "$case_dir/home/data/charters/fixture.gate/decisions.jsonl" \
    "undo: the landed change was not sent back for rework"
  assert_contains "$(landings "$case_dir")" '"state":"undone"' "undo: the undo was not recorded"
  [ -z "$(sweep "$case_dir")" ] || fail "undo: a settled undo was reported again"
  pass "a failure that holds on its re-run is undone to exactly the tree from before the landing"
}

test_the_undo_check_takes_only_the_pre_landing_tree() {
  local case_dir merge revert other rc
  case_dir=$(make_case exact)
  merge=$(land "$case_dir" 7 pkg/segments.go v2)
  git -C "$case_dir/src" checkout -q --detach "$merge"
  git -C "$case_dir/src" revert --no-edit -m 1 "$merge" > /dev/null
  revert=$(git -C "$case_dir/src" rev-parse HEAD)
  printf 'more\n' > "$case_dir/src/extra.txt"
  git -C "$case_dir/src" add -A && git -C "$case_dir/src" commit -qm "revert and more"
  other=$(git -C "$case_dir/src" rev-parse HEAD)
  git -C "$case_dir/src" checkout -q main
  undo_check() {  # <head>
    FM_HOME="$case_dir/home" "$GATE" undo "$FJ_REPO_URL/pulls/8" --head "$1" --base "$merge" --repo "$case_dir/src"
  }
  rc=0; undo_check "$revert" > /dev/null || rc=$?
  expect_code 1 "$rc" "exact: an undo with no failure recorded after the landing"
  printf '{"landing":"%s","link":"%s/pulls/7","state":"broken","failing":["build"],"restores":"%s"}\n' \
    "$merge" "$FJ_REPO_URL" "$(git -C "$case_dir/src" rev-parse "$merge^1^{tree}")" \
    >> "$case_dir/home/data/charters/fixture.gate/landings.jsonl"
  undo_check "$revert" > /dev/null || fail "exact: the exact pre-landing tree was refused"
  rc=0; undo_check "$other" > /dev/null || rc=$?
  expect_code 1 "$rc" "exact: an undo whose tree is not the pre-landing tree"
  rc=0
  FM_HOME="$case_dir/home" "$GATE" undo "$FJ_REPO_URL/pulls/8" --head "$revert" --base "$merge^1" --repo "$case_dir/src" \
    > /dev/null || rc=$?
  expect_code 1 "$rc" "exact: the same tree against a base that is not the broken landing"
  pass "the undo exception takes only the exact tree from before a landing that failed"
}

test_an_undo_branch_with_other_content_is_not_merged() {
  local case_dir out
  case_dir=$(make_case mismatch)
  git -C "$case_dir/src" checkout -q -b squatter main
  printf 'not the old tree\n' > "$case_dir/src/other.txt"
  git -C "$case_dir/src" add -A && git -C "$case_dir/src" commit -qm squatter
  git -C "$case_dir/src" push -q origin "squatter:refs/heads/fm-undo/7"
  git -C "$case_dir/src" checkout -q main
  break_main "$case_dir" 7 pkg/segments.go > /dev/null
  out=$(sweep "$case_dir")
  assert_contains "$out" "not undone: the undo would hold tree" "mismatch: a wrong tree was not refused: $out"
  grep -q 'POST /repos/{owner}/{repo}/pulls ' "$case_dir/tea.log" && fail "mismatch: an undo pull request was opened"
  grep -q '/merge' "$case_dir/tea.log" && fail "mismatch: something was merged"
  [ -z "$(sweep "$case_dir")" ] || fail "mismatch: the refusal was reported twice"
  pass "an undo whose tree is not the pre-landing tree is neither opened nor merged"
}

test_a_landing_outside_the_narrow_case_is_left_alone() {
  local case_dir merge out
  case_dir=$(make_case already-red)
  set_run "$case_dir" 1 "$(git -C "$case_dir/src" rev-parse main)" failure
  merge=$(land "$case_dir" 7 pkg/segments.go v2)
  set_run "$case_dir" 700 "$merge" failure
  out=$(sweep "$case_dir")
  assert_contains "$out" "not undone: build did not pass on the target branch just before it either" \
    "already-red: a main that was already red was not left alone: $out"
  grep -q rerun-failed-jobs "$case_dir/tea.log" && fail "already-red: checks were re-run"
  [ -z "$(sweep "$case_dir")" ] || fail "already-red: the line was printed twice"

  case_dir=$(make_case other-head)
  merge=$(land "$case_dir" 7 pkg/segments.go v2)
  sed 's/"on":"[0-9a-f]*"/"on":"0000000000000000000000000000000000000000"/' \
    "$case_dir/home/data/charters/fixture.gate/decisions.jsonl" > "$case_dir/d" \
    && mv "$case_dir/d" "$case_dir/home/data/charters/fixture.gate/decisions.jsonl"
  set_run "$case_dir" 700 "$merge" failure
  out=$(sweep "$case_dir")
  assert_contains "$out" "not undone: the landing is not a merge of exactly the head the gate passed" \
    "other-head: a landing of another head was not left alone: $out"

  case_dir=$(make_case moved)
  merge=$(land "$case_dir" 7 pkg/segments.go v2)
  set_run "$case_dir" 700 "$merge" failure
  git -C "$case_dir/src" commit -q --allow-empty -m "main moved"
  git -C "$case_dir/src" push -q origin main
  out=$(sweep "$case_dir")
  [ -z "$out" ] || fail "moved: a landing main moved past should be silent, got: $out"
  assert_contains "$(landings "$case_dir")" '"state":"superseded"' "moved: the landing was not recorded superseded"
  grep -q rerun-failed-jobs "$case_dir/tea.log" && fail "moved: checks were re-run"

  case_dir=$(make_case no-rules)
  printf 'repository = "%s"\n[work]\ncode = ["build"]\n' "$FJ_REPO_URL" > "$case_dir/new-gate/rules.toml"
  rm -f "$case_dir/new-gate/evidence/restores.toml" "$case_dir/new-gate/evidence/broken.toml"
  FM_HOME="$case_dir/home" "$GATE" adopt fixture "$case_dir/new-gate" --words "no undo" > /dev/null \
    || fail "no-rules: adopt failed"
  merge=$(land "$case_dir" 7 pkg/segments.go v2)
  set_run "$case_dir" 700 "$merge" failure
  [ -z "$(sweep "$case_dir")" ] || fail "no-rules: a gate without undo rules acted"
  [ -s "$case_dir/tea.log" ] && fail "no-rules: a gate without undo rules called the forge"
  pass "main already red, another head, a moved main, or no undo rules: nothing is undone"
}

test_an_undo_that_deletes_tests_still_needs_the_person() {
  local case_dir out
  case_dir=$(make_case tests)
  break_main "$case_dir" 7 pkg/segments_test.go > /dev/null
  out=$(sweep "$case_dir")
  assert_contains "$out" "the undo $FJ_REPO_URL/pulls/8 of $FJ_REPO_URL/pulls/7 could not merge" \
    "tests: the refusal was not reported: $out"
  assert_contains "$out" "deleted-tests: deletes 1 file(s): pkg/segments_test.go" "tests: the deleted test was not named"
  grep -q 'pulls/8/merge' "$case_dir/tea.log" && fail "tests: an undo that deletes a test was merged"
  [ -z "$(sweep "$case_dir")" ] || fail "tests: the same refusal was reported twice"
  pass "the undo sets aside only the old-tree guard; deleting a test still stops it"
}

test_the_undo_waits_for_its_own_checks() {
  local case_dir out
  case_dir=$(make_case pending)
  status "$case_dir" pending
  break_main "$case_dir" 7 pkg/segments.go > /dev/null
  out=$(sweep "$case_dir")
  [ -z "$out" ] || fail "pending: an undo whose checks are running should wait silently, got: $out"
  grep -q 'pulls/8/merge' "$case_dir/tea.log" && fail "pending: merged before its checks passed"
  status "$case_dir" success
  out=$(sweep "$case_dir")
  assert_contains "$out" "undid $FJ_REPO_URL/pulls/7" "pending: the undo did not merge once green: $out"
  pass "the undo merges only once its own checks pass"
}

test_two_undos_in_a_row_pause_the_project() {
  local case_dir out question rc
  case_dir=$(make_case pause)
  break_main "$case_dir" 7 pkg/segments.go > /dev/null
  out=$(sweep "$case_dir")
  assert_contains "$out" "undid" "pause: the first undo did not happen: $out"
  [[ "$out" == *paused:* ]] && fail "pause: one undo paused the project"
  # The undo's own landing is green, and is no new landing to count.
  set_run "$case_dir" 800 "$(git --git-dir="$case_dir/origin.git" rev-parse main)" success
  [ -z "$(sweep "$case_dir")" ] || fail "pause: the undo's own green landing was reported"
  git -C "$case_dir/src" pull -q --ff-only origin main
  break_main "$case_dir" 12 pkg/index.go > /dev/null
  out=$(sweep "$case_dir")
  assert_contains "$out" "undid $FJ_REPO_URL/pulls/12: the target branch failed build (TestSegments) after it landed" \
    "pause: the second undo did not happen: $out $(cat "$case_dir/sweep.err")"
  question=$(printf '%s\n' "$out" | sed -n 's/^paused: .*gate-question: //p')
  [ -n "$question" ] || fail "pause: two undos in a row did not pause the project: $out"
  assert_equals 5 "$(wc -l < "$question" | tr -d ' ')" "pause: the question is not five lines"
  assert_grep "Keep landing fixture changes automatically?" "$question" "pause: the question does not ask"
  assert_grep "pulls/12" "$question" "pause: the question has no link"
  rc=0
  FM_HOME="$case_dir/home" FM_TEST_TEA_LOG="$case_dir/tea.log" PATH="$case_dir/fakebin:$PATH" \
    "$GATE" pr "$FJ_REPO_URL/pulls/11" --login fm-fixture --head a --base b --repo "$case_dir/src" > "$case_dir/pr.out" || rc=$?
  expect_code 20 "$rc" "pause: the gate did not ask while paused"
  assert_grep "gate: ASK" "$case_dir/pr.out" "pause: the gate's answer is not ASK"
  : > "$case_dir/tea.log"
  [ -z "$(sweep "$case_dir")" ] || fail "pause: the sweep acted while paused"
  [ -s "$case_dir/tea.log" ] && fail "pause: the sweep called the forge while paused"
  FM_HOME="$case_dir/home" "$GATE" resume fixture --words "resume landing" > /dev/null || fail "pause: resume failed"
  assert_absent "$case_dir/home/data/charters/fixture.gate/paused.json" "pause: resume left the pause"
  pass "two undos in a row pause the project with a five-line question, until the person resumes it"
}

fm_test_run \
  test_green_main_keeps_the_landing \
  test_a_failure_that_passes_on_its_rerun_is_kept \
  test_a_failure_that_holds_is_undone_to_the_exact_tree \
  test_the_undo_check_takes_only_the_pre_landing_tree \
  test_an_undo_branch_with_other_content_is_not_merged \
  test_a_landing_outside_the_narrow_case_is_left_alone \
  test_an_undo_that_deletes_tests_still_needs_the_person \
  test_the_undo_waits_for_its_own_checks \
  test_two_undos_in_a_row_pause_the_project
