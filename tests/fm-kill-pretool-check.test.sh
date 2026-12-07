#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2016
# Behavior tests for the worker kill guard (docs/kill-guard.md).
#
# bin/fm-kill-command-policy.mjs owns the block/allow decision and
# bin/fm-kill-pretool-check.sh is the Claude PreToolUse transport. This suite
# proves the decision matrix through the transport (including the exact
# 2026-10-04 incident command), the deny rendering and its safe-kill guidance,
# and the fail-open transport behavior. No harness is spawned; the launch
# wiring is pinned in tests/fm-spawn-dispatch-profile.test.sh.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-kill-pretool-check)
GUARD="$ROOT/bin/fm-kill-pretool-check.sh"

payload() {  # <command>
  jq -cn --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}'
}

assert_denied() {  # <command> <code>
  local cmd=$1 code=$2 out err status
  out=$(payload "$cmd" | bash "$GUARD" 2>"$TMP_ROOT/err")
  status=$?
  err=$(cat "$TMP_ROOT/err")
  [ "$status" -eq 2 ] || fail "expected deny (exit 2) for: $cmd (got $status)"
  [ -z "$out" ] || fail "Claude deny must keep stdout empty for: $cmd"
  printf '%s' "$err" | jq -e --arg code "[$code]" \
    '.hookSpecificOutput.permissionDecision == "deny" and (.systemMessage | startswith($code))' >/dev/null \
    || fail "deny object for '$cmd' did not carry code $code: $err"
}

assert_allowed() {  # <command>
  local cmd=$1 out status
  out=$(payload "$cmd" | bash "$GUARD" 2>&1)
  status=$?
  [ "$status" -eq 0 ] || fail "expected allow (exit 0) for: $cmd (got $status: $out)"
  [ -z "$out" ] || fail "allow must print nothing for: $cmd (got: $out)"
}

test_incident_command_is_denied() {
  assert_denied 'pkill -f "cat" -P $$' broad-pkill
  bash "$GUARD" --command 'pkill -f "cat" -P $$' >/dev/null 2>&1
  [ $? -eq 2 ] || fail "--command transport did not deny the incident command"
  pass "the 2026-10-04 incident command is denied through both transports"
}

test_broad_forms_are_denied() {
  local cmd
  while IFS= read -r cmd; do
    assert_denied "$cmd" broad-pkill
  done <<'EOF'
pkill cat
pkill -9 -f node
pkill -f -P 1234 node
/usr/bin/pkill -x Chrome
sudo pkill -U someone
command pkill -fl worker
env FOO=1 pkill -f x
bash -c 'pkill -f cat'
sh -c "true; pkill node"
for x in 1; do pkill -f x; done
true && (pkill node)
echo $(pkill -f x)
pkill -P 1
pkill -P1
pkill -P 0
pkill -HUP -P "$PID" node
eval 'pkill -f node'
EOF
  while IFS= read -r cmd; do
    assert_denied "$cmd" broad-killall
  done <<'EOF'
killall Chrome
killall -9 node
timeout 5 killall node
killall -m '.*'
EOF
  assert_denied 'pgrep -f foo | xargs pkill' xargs-kill
  assert_denied 'pgrep -f foo | xargs -n1 killall' xargs-kill
  assert_denied 'case x in x) pkill -f cat ;; esac' unparsed-kill
  pass "pkill/killall with -f, a pattern, a broad selector, or a stdin pattern is denied"
}

test_narrow_and_unrelated_forms_are_allowed() {
  local cmd
  while IFS= read -r cmd; do
    assert_allowed "$cmd"
  done <<'EOF'
kill "$PID"
kill -TERM 1234
pkill -P "$PID"
pkill -TERM -P 1234
pkill -9 -P1234
pkill -F /tmp/server.pid
pkill -L -F server.pid
killall -l
echo 'pkill -f cat'
grep -rn "pkill -f" bin
git commit -m "guard pkill and killall"
ls -la
EOF
  pass "PID-held kills, data mentions, and unrelated commands are allowed"
}

test_deny_reason_says_how_to_do_it_safely() {
  local err
  payload 'pkill -f "cat" -P $$' | bash "$GUARD" 2>"$TMP_ROOT/err" >/dev/null
  err=$(jq -r '.systemMessage' "$TMP_ROOT/err")
  assert_contains "$err" 'PID=$!' "refusal does not show how to record a PID"
  assert_contains "$err" 'kill "$PID"' "refusal does not show the PID-scoped kill"
  assert_contains "$err" "stops reading options at the first pattern" "refusal does not explain the BSD pkill trap"
  assert_contains "$err" "leave the process running" "refusal does not say what to do with a lost PID"
  pass "the refusal explains the trap and the safe alternative"
}

test_transport_fails_open() {
  local out status bin
  out=$(printf '' | bash "$GUARD" 2>&1); status=$?
  [ "$status" -eq 0 ] && [ -z "$out" ] || fail "empty stdin must allow silently"
  out=$(printf 'not json' | bash "$GUARD" 2>&1); status=$?
  [ "$status" -eq 0 ] && [ -z "$out" ] || fail "malformed stdin must allow silently"
  # Without node on PATH the policy cannot run, so the transport steps aside.
  bin="$TMP_ROOT/nonode"
  mkdir -p "$bin"
  for tool in jq sed tr cat dirname; do ln -sf "$(command -v "$tool")" "$bin/$tool"; done
  out=$(payload 'pkill -f cat' | PATH="$bin" "$BASH" "$GUARD" 2>&1); status=$?
  [ "$status" -eq 0 ] && [ -z "$out" ] || fail "missing node must allow silently (got $status: $out)"
  pass "malformed transport and a missing classifier runtime fail open"
}

test_incident_command_is_denied
test_broad_forms_are_denied
test_narrow_and_unrelated_forms_are_allowed
test_deny_reason_says_how_to_do_it_safely
test_transport_fails_open
