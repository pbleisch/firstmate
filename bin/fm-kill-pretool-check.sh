#!/usr/bin/env bash
# Stable PreToolUse transport for the worker kill guard.
#
# `pkill -f <text>` and `killall <name>` select processes machine-wide, and on
# macOS BSD pkill stops reading options at the first pattern, so a filter such
# as `-P $$` written after the pattern is silently dropped. One such command
# from a worker killed every desktop app, the terminal multiplexer, and every
# worker session. This guard denies those forms before they run.
# bin/fm-kill-command-policy.mjs is the sole owner of the block/allow decision;
# this wrapper only acquires the harness payload, invokes that policy, and
# renders the harness response. It never executes, sources, evaluates, or
# expands the command. See docs/kill-guard.md for the contract.
#
# Scope is the launch, not the checkout: bin/fm-spawn.sh registers this hook
# only on crewmate and scout launches, so the primary and secondmate supervisor
# sessions never load it.
#
# Usage:
#   <PreToolUse JSON on stdin> | bin/fm-kill-pretool-check.sh
#   bin/fm-kill-pretool-check.sh --command '<cmd>'
#
# Stdin mode extracts .tool_input.command (Claude's PreToolUse payload).
#
# Exit/output contract (the shape of bin/fm-cd-pretool-check.sh --claude):
#   ALLOW - exit 0 and no output.
#   DENY - exit 2 and a Claude-shaped deny object on stderr; stdout stays empty.
#   FAIL OPEN - malformed or empty stdin, missing jq for stdin transport,
#               missing Node or policy owner, or an invalid policy response.
set -u

CMD=""
CMD_SET=0

usage() {
  cat <<'EOF'
Usage: fm-kill-pretool-check.sh [--command <cmd>]

With no --command, reads a Claude PreToolUse JSON payload on stdin and
classifies .tool_input.command.
Exits 0 to allow and 2 to deny a pkill or killall that can match processes
the worker did not start: -f, a name pattern, or a name/user/group/session/
terminal selector. pkill -P <recorded-pid> and pkill -F <pidfile> are allowed.
The deny reason, which says how to stop a process safely, is written to stderr
as a Claude deny object.
Malformed transport and an unavailable classifier runtime fail open.
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --command)
      [ "$#" -gt 1 ] || { echo "error: --command requires a value" >&2; exit 2; }
      CMD=$2
      CMD_SET=1
      shift 2
      ;;
    --command=*)
      CMD=${1#--command=}
      CMD_SET=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [ "$CMD_SET" -eq 0 ]; then
  PAYLOAD=$(cat 2>/dev/null || true)
  [ -n "$PAYLOAD" ] || exit 0
  command -v jq >/dev/null 2>&1 || exit 0
  CMD=$(printf '%s' "$PAYLOAD" | jq -r '(.tool_input.command // empty)' 2>/dev/null) || exit 0
fi

[ -n "$CMD" ] || exit 0

# Strict-superset prefilter (transport only; owns zero classification
# semantics): a command that cannot name pkill or killall skips Node. Quote and
# escape bytes are stripped first so a split word such as pk'ill' still
# reaches the policy, and an ANSI-C or locale quote delegates because the
# classifier decodes those.
PREFILTER=$CMD
PREFILTER=${PREFILTER//\\/}
PREFILTER=${PREFILTER//\"/}
PREFILTER=${PREFILTER//\'/}
PREFILTER=${PREFILTER//$'\n'/}
PREFILTER=${PREFILTER//$'\r'/}
case "$CMD" in
  *"\$'"*|*'$"'*) ;;
  *)
    case "$PREFILTER" in
      *pkill*|*killall*) ;;
      *) exit 0 ;;
    esac
    ;;
esac

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P) || exit 0
POLICY="$SCRIPT_DIR/fm-kill-command-policy.mjs"
command -v node >/dev/null 2>&1 || exit 0
[ -f "$POLICY" ] || exit 0

POLICY_OUTPUT=$(node "$POLICY" --command "$CMD" 2>/dev/null) || exit 0
[ -n "$POLICY_OUTPUT" ] || exit 0

TAB=$(printf '\t')
DECISION=${POLICY_OUTPUT%%"$TAB"*}
[ "$DECISION" = "deny" ] || exit 0
REST=${POLICY_OUTPUT#*"$TAB"}
[ "$REST" != "$POLICY_OUTPUT" ] || exit 0
CODE=${REST%%"$TAB"*}
REASON=${REST#*"$TAB"}
[ -n "$CODE" ] && [ -n "$REASON" ] && [ "$REASON" != "$REST" ] || exit 0

DETAIL="[$CODE] $REASON"
ESCAPED=$(printf '%s' "$DETAIL" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n' ' ')
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny"},"systemMessage":"%s"}\n' "$ESCAPED" >&2
exit 2
