#!/usr/bin/env bash
# fm-default-choices-summary.sh - daily Trough summary of the choices firstmate made by default.
#
# Usage:
#   fm-default-choices-summary.sh [check]
#   fm-default-choices-summary.sh arm
#   fm-default-choices-summary.sh disarm
#   fm-default-choices-summary.sh --help
#
# `check` reads the home's data/default-choices.md (format: docs/configuration.md
# "Default choices log"), finds the entries no earlier summary has carried, and
# posts them as one Trough story with `trough emit`, each with how to undo it.
# It posts at most once per local calendar day, and not before the summary hour
# (FM_DEFAULT_CHOICES_SUMMARY_HOUR, a whole 0..23, default 17), so one day's
# choices travel together.  No new entries means no post, and the day stays open
# for entries logged later that day.
#
# State lives in state/.default-choices-summary: the day of the last post and
# every entry line already summarized, which is this check's high-water mark.
# An entry line identical to one already summarized is not posted again, and
# rewriting the log never re-posts lines it kept unchanged.
#
# The check is silent on success.  When `trough` is not on PATH or the post
# fails, nothing is recorded as summarized and the check prints one line, at
# most once per day for the same problem, which the watcher turns into a
# `check:` wake; the next poll retries the post.
#
# `arm` writes state/default-choices.check.sh and binds its bytes with
# fm-check-register.sh, so the watcher's existing check sweep runs it on its
# normal cadence; no separate schedule is involved.  `disarm` removes the shim
# and its trust binding but keeps the state record, so re-arming never re-posts
# entries already summarized.
#
# Test seams: FM_DEFAULT_CHOICES_NOW (epoch seconds) pins the clock.
set -u
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA_DIR="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
LOG="$DATA_DIR/default-choices.md"
RECORD="$STATE/.default-choices-summary"
RECORD_SCHEMA=fm-default-choices-summary-v1
CHECK_ID=default-choices
CHECK_SHIM="$STATE/$CHECK_ID.check.sh"
CHECK_TRUST="$STATE/$CHECK_ID.check-trust"
REGISTER_BIN="$SCRIPT_DIR/fm-check-register.sh"
TROUGH_SOURCE=firstmate
TROUGH_BUDGET=20
MAX_LINE=240

# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-line-cap-lib.sh
. "$SCRIPT_DIR/fm-line-cap-lib.sh"
# shellcheck source=bin/fm-check-lib.sh
. "$SCRIPT_DIR/fm-check-lib.sh"

usage() {
  sed -n '2,34{s/^# \{0,1\}//;p;}' "$0"
}

now_epoch() {
  case "${FM_DEFAULT_CHOICES_NOW:-}" in
    ''|*[!0-9]*) date +%s ;;
    *) printf '%s\n' "$FM_DEFAULT_CHOICES_NOW" ;;
  esac
}

# Local calendar day and hour of an epoch, on both BSD and GNU date.
day_of() { date -r "$1" +%Y-%m-%d 2>/dev/null || date -d "@$1" +%Y-%m-%d; }
hour_of() { date -r "$1" +%H 2>/dev/null || date -d "@$1" +%H; }

summary_hour() {
  local h=${FM_DEFAULT_CHOICES_SUMMARY_HOUR:-17}
  case "$h" in
    [0-9]|1[0-9]|2[0-3]) printf '%s\n' "$h" ;;
    0[0-9]) printf '%s\n' "${h#0}" ;;
    *) printf '17\n' ;;
  esac
}

# Record: schema line, then tab-separated `posted <day>`, `reported <day> <line>`,
# and one `entry <line>` per summarized entry.
RECORD_POSTED=
RECORD_REPORTED=
RECORD_ENTRIES=

record_read() {
  local first=1 kind rest
  RECORD_POSTED=
  RECORD_REPORTED=
  RECORD_ENTRIES=
  [ -f "$RECORD" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    if [ "$first" = 1 ]; then
      first=0
      [ "$line" = "$RECORD_SCHEMA" ] || return 1
      continue
    fi
    kind=${line%%$'\t'*}
    rest=${line#*$'\t'}
    case "$kind" in
      posted) RECORD_POSTED=$rest ;;
      reported) RECORD_REPORTED=$rest ;;
      entry) RECORD_ENTRIES+="$rest"$'\n' ;;
    esac
  done < "$RECORD"
  return 0
}

record_write() {  # <posted-day> <reported> <entries, newline-terminated>
  local tmp
  mkdir -p "$STATE" || return 1
  tmp=$(umask 077; mktemp "$STATE/.default-choices-summary.XXXXXX" 2>/dev/null) || return 1
  {
    printf '%s\n' "$RECORD_SCHEMA"
    [ -z "$1" ] || printf 'posted\t%s\n' "$1"
    [ -z "$2" ] || printf 'reported\t%s\n' "$2"
    [ -z "$3" ] || printf '%s' "$3" | sed 's/^/entry	/'
  } > "$tmp" || { rm -f -- "$tmp"; return 1; }
  mv -f -- "$tmp" "$RECORD" || { rm -f -- "$tmp"; return 1; }
}

# Entry lines of the log: every line that starts with "- ", trailing space trimmed.
log_entries() {
  [ -f "$LOG" ] || return 0
  sed -n 's/[[:space:]]*$//; /^- ./p' "$LOG"
}

trim() { local v=$1; v=${v#"${v%%[![:space:]]*}"}; printf '%s' "${v%"${v##*[![:space:]]}"}"; }

# Markdown for one entry; a line without all five fields is shown as written.
render_entry() {
  local line=${1#- } date project choice why undo rest
  IFS='|' read -r date project choice why undo rest <<EOF
$line
EOF
  date=$(trim "$date"); project=$(trim "$project"); choice=$(trim "$choice")
  why=$(trim "$why"); undo=$(trim "$undo${rest:+|$rest}")
  if [ -z "$choice" ] || [ -z "$undo" ]; then
    printf -- '- %s\n' "$line"
    return 0
  fi
  printf -- '- **%s** (%s, %s)\n' "$choice" "$project" "$date"
  [ -z "$why" ] || printf '  - Why: %s\n' "$why"
  printf '  - To undo: %s\n' "$undo"
}

# Report a problem once per day: print the line unless today's record already
# names the same problem class.
report() {  # <day> <class> <message>
  local key="$1	$2"
  [ "$key" = "$RECORD_REPORTED" ] || {
    fm_cap_line_var "default-choices: $3" "$MAX_LINE"
    printf '%s\n' "$FM_LINE_CAP_LINE"
  }
  record_write "$RECORD_POSTED" "$key" "$RECORD_ENTRIES" || true
}

action_check() {
  local now today new count body_file title summary out rc=0 line
  now=$(now_epoch)
  today=$(day_of "$now")
  if ! record_read; then
    fm_cap_line_var "default-choices: $RECORD has an unknown format; nothing posted until it is fixed or removed" "$MAX_LINE"
    printf '%s\n' "$FM_LINE_CAP_LINE"
    return 0
  fi
  [ "$RECORD_POSTED" != "$today" ] || return 0
  [ "$((10#$(hour_of "$now")))" -ge "$(summary_hour)" ] || return 0

  new=
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    if ! printf '%s' "$RECORD_ENTRIES" | grep -Fxq -- "$line"; then
      new+="$line"$'\n'
    fi
  done <<EOF
$(log_entries)
EOF
  [ -n "$new" ] || return 0
  count=$(printf '%s' "$new" | grep -c '')

  if ! command -v trough >/dev/null 2>&1; then
    report "$today" no-trough "trough is not installed or not on PATH, so $count default choice(s) were not summarized"
    return 0
  fi

  body_file=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-default-choices.XXXXXX") || {
    report "$today" no-tmp "could not create a temporary file for the summary"
    return 0
  }
  {
    printf 'Choices firstmate made by default on work under an approved plan, each with how to undo it.\n\n'
    while IFS= read -r line; do
      [ -n "$line" ] && render_entry "$line"
    done <<EOF
$new
EOF
  } > "$body_file"
  if [ "$count" = 1 ]; then
    title="1 choice made by default"
  else
    title="$count choices made by default"
  fi
  summary="Firstmate took its own recommendation on $count easy-to-undo choice(s); each lists how to undo it."
  out=$(fm_run_timed "$TROUGH_BUDGET" trough emit --source "$TROUGH_SOURCE" --kind digest \
    --title "$title" --summary "$summary" --body-file "$body_file" \
    --group-key default-choices 2>&1) || rc=$?
  rm -f -- "$body_file"
  if [ "$rc" -ne 0 ]; then
    out=$(printf '%s\n' "$out" | sed -n '/./{p;q;}')
    report "$today" emit-failed "trough emit failed (rc=$rc${out:+: $out}), so $count default choice(s) were not summarized"
    return 0
  fi
  record_write "$today" "" "$RECORD_ENTRIES$new" || {
    fm_cap_line_var "default-choices: posted the summary but could not record it in $RECORD, so it may post again" "$MAX_LINE"
    printf '%s\n' "$FM_LINE_CAP_LINE"
  }
  return 0
}

# The home is embedded already resolved, because the watcher runs the shim from
# its own working directory.
shim_content() {
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    '# Auto-generated by fm-default-choices-summary.sh - daily default-choices summary shim.' \
    "export FM_HOME=$(printf '%q' "$1")" \
    "exec $(printf '%q' "$SCRIPT_DIR/fm-default-choices-summary.sh") check"
}

# Write through a private temporary and rename, refusing a symlink or foreign
# file at the shim path, the same way the other trusted check shims are written.
shim_write() {
  local want=$1 device tmp
  [ -d "$STATE" ] && [ ! -L "$STATE" ] || return 1
  device=$(fm_pr_file_device "$STATE") || return 1
  [ -n "$device" ] || return 1
  fm_pr_regular_destination_on_device_or_absent "$CHECK_SHIM" "$device" || return 1
  if [ -e "$CHECK_SHIM" ] && [ "$(fm_pr_file_mode "$CHECK_SHIM")" = 700 ] \
    && [ "$(cat "$CHECK_SHIM" 2>/dev/null)" = "$want" ]; then
    return 0
  fi
  tmp=$(umask 077; mktemp "$STATE/.default-choices-shim.XXXXXX" 2>/dev/null) || return 1
  if ! printf '%s\n' "$want" > "$tmp" || ! chmod 0700 "$tmp" \
    || ! fm_pr_private_file_valid "$tmp" 700 "$device" \
    || ! mv -f -- "$tmp" "$CHECK_SHIM"; then
    rm -f -- "$tmp"
    return 1
  fi
  fm_pr_private_file_valid "$CHECK_SHIM" 700 "$device"
}

# A shim without a matching trust binding makes the watcher alarm every cycle,
# so a failed arm leaves no unbound shim behind.
action_arm() {
  local home
  mkdir -p "$STATE" || return 1
  case "$FM_HOME" in
    /*) home=$FM_HOME ;;
    *) home=$(CDPATH='' cd -- "$FM_HOME" 2>/dev/null && pwd -P) || {
         printf 'fm-default-choices-summary: cannot resolve FM_HOME %s\n' "$FM_HOME" >&2
         return 1
       } ;;
  esac
  trap 'fm_custom_check_registered "$STATE" "$CHECK_ID" || rm -f -- "$CHECK_SHIM"; exit 1' HUP INT TERM
  if ! shim_write "$(shim_content "$home")" \
    || ! FM_HOME="$home" "$REGISTER_BIN" "$CHECK_ID" >/dev/null; then
    trap - HUP INT TERM
    fm_custom_check_registered "$STATE" "$CHECK_ID" || rm -f -- "$CHECK_SHIM"
    printf 'fm-default-choices-summary: could not write and register %s\n' "$CHECK_SHIM" >&2
    return 1
  fi
  trap - HUP INT TERM
  printf 'armed: state/%s.check.sh\n' "$CHECK_ID"
}

action_disarm() {
  rm -f -- "$CHECK_SHIM" "$CHECK_TRUST"
  printf 'disarmed: state/%s.check.sh\n' "$CHECK_ID"
}

case "${1:-check}" in
  check) action_check ;;
  arm) action_arm ;;
  disarm) action_disarm ;;
  -h|--help) usage ;;
  *) printf 'fm-default-choices-summary: unknown action: %s\n' "$1" >&2; usage >&2; exit 2 ;;
esac
