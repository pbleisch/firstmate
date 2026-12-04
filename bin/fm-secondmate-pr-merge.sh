#!/usr/bin/env bash
# Merge a Forgejo pull request a registered second mate reported, on the
# captain's explicit word or the captain's standing grant for its repository,
# from the main home.
#
# A second mate's pull request belongs to a task in the mate's own home, so
# bin/fm-pr-check.sh refuses to record it against the mate and the main home has
# no task record bin/fm-pr-merge.sh could merge it through. This script gives
# the main home one narrow, captain-bound record per pull request instead, and
# merges only through bin/fm-pr-merge.sh --secondmate-pr, so every merge gate
# that script owns applies unchanged: open, not a draft, mergeable, a successful
# combined status at the live head, the head bound to the content that was
# presented, the content guard, the away-posture and captain-hold reads, a
# head-bound merge call, and a recorded outcome. Nothing here merges without a
# recorded per-PR captain instruction or a standing captain grant.
#
# Usage:
#   fm-secondmate-pr-merge.sh arm <secondmate-id> <pr-url> --instruction <words> [--head <sha>]
#   fm-secondmate-pr-merge.sh arm <secondmate-id> <pr-url> --grant [--head <sha>]
#   fm-secondmate-pr-merge.sh auto
#   fm-secondmate-pr-merge.sh merge <record-id>
#   fm-secondmate-pr-merge.sh poll <record-id>
#   fm-secondmate-pr-merge.sh disarm <record-id> [--reason <text>]
#   fm-secondmate-pr-merge.sh list
#   fm-secondmate-pr-merge.sh -h | --help
#
# arm records the captain's instruction and binds the pull request's head. It is
# refused unless this is a main home, <secondmate-id> is a secondmate this home
# records (state/<id>.meta with kind=secondmate), <pr-url> is a Forgejo pull
# request URL that appears in a done line on that mate's routed status channel
# (state/<id>.status), --instruction carries the captain's own words and names
# that pull request by its URL or its number, and exactly one "tea login" is
# registered for the host. The head bound is the live head at arm time, and
# --head <sha>, the head that was presented, refuses the arm when the live head
# differs. arm also fetches that head into a private bare repository for the
# content guard, trying the fetch a second time before it refuses, and the
# refusal names git's own error. A refusal that a later attempt may clear - the
# pull request or its head unreadable at the forge, the content guard's head
# fetch failing or returning another commit, or the dependency diff not
# computable - exits 5; every other refusal exits 1 or 2, or 4 or 6 below. The
# record id it prints is
# <secondmate-id>-pr-<repo>-<number>, with characters outside [A-Za-z0-9_-]
# replaced by "_". arm then registers a custom watcher check, state/<record-id>.check.sh,
# that runs "poll" on every check sweep, so the merge happens once checks are
# green without another turn. An instruction creates no standing authority: one
# record names one pull request at one head, and closes for good after one
# outcome.
#
# Standing grant. The captain may grant one second mate standing merge
# authority for one Forgejo repository; firstmate writes the grant to the
# captain-private config/secondmate-pr-auto-merge, and nothing else ever does.
# One grant per line, blank lines and lines starting with # ignored:
#   <secondmate-id> <repository-url> <the captain's verbatim words>
# for example
#   agent-dev https://git.example/owner/repo merge their PRs once green
# The file must be a regular, single-link file that only its owner can write;
# otherwise it grants nothing. A line that does not parse grants nothing and is
# reported once per change of the file.
# arm --grant arms under that grant instead of a per-PR instruction: the
# record's instruction is the grant's words and its authority=grant, and every
# other arming condition above still holds. It is refused when no grant names
# the mate and the pull request's repository, and refused for escalation (exit
# 4) when the pull request's own diff, from its merge base with the fetched base
# branch, touches a dependency manifest, lockfile, or vendored tree: go.mod,
# go.sum, go.work, go.work.sum, Cargo.toml, Cargo.lock, package.json,
# package-lock.json, npm-shrinkwrap.json, yarn.lock, pnpm-lock.yaml,
# pnpm-workspace.yaml, bun.lock, bun.lockb, requirements*.txt, requirements*.in,
# constraints*.txt, pyproject.toml, uv.lock, poetry.lock, Pipfile, Pipfile.lock,
# setup.py, setup.cfg, Gemfile, Gemfile.lock, in any directory, or anything
# under a vendor/ directory. Such a pull request merges only on the captain's
# per-PR instruction. arm --grant also refuses (exit 6) a pull request its
# author holds: a draft, or one whose title starts with "WIP:" or "[WIP]" in any
# case, the work-in-progress prefixes Forgejo and Gitea recognize.
# auto is the sweep the watcher runs before its other checks while
# config/secondmate-pr-auto-merge exists (bin/fm-watch.sh). For each granted
# mate it scans only the status lines added since its last completed scan, and
# keeps the newest done line naming each pull request in a granted repository
# as that pull request's pending report (auto/<record-id>.pending) until a
# sweep resolves it. It acts once per such line: a pull request that is already
# armed, that the sweep cannot read right now, or that its author holds (a
# draft, or a "WIP:" or "[WIP]" title, as for arm --grant) waits for a later
# sweep, which reads it again; a merged or closed one is noted silently;
# otherwise it runs arm --grant, with --head <sha> when the line carries "<url>
# head <sha>". An escalation or a refused arm prints one line naming the pull
# request. An arm that exits 5, like an unreadable pull request, leaves the line
# for the next sweep; after two sweeps in a row fail that way for the same line
# the sweep prints one line naming the pull request and the last error, and
# stays silent on that line after it while it keeps retrying (the count is
# auto/<record-id>.retry). An unreadable pull request's error names the forge's
# host and its own words. A later done line for the same pull request, such as
# the mate's report of a new head after red checks or a moved head, replaces
# the pending one and is acted on again; the same line never is. What the
# sweep acted on is kept in state/secondmate-prs/auto/<record-id>.seen.
# The scan's cursor, auto/<mate>.cursor, keeps the byte offset scanned to, the
# digest of the bytes before it, and the digest of the mate's granted
# repositories. A missing or unreadable cursor, a status file now shorter than
# the offset or with other bytes before it, or a changed grant drops the mate's
# pending reports and scans the whole file again, which acts on no line twice
# because the seen records still hold every line acted on. Each scan reads one
# snapshot of the file and stops at its last newline, so a line that lands
# during a sweep, or is still being written, is scanned by a later one.
# A grant-armed record also closes, unmerged, when its grant has been removed.
#
# merge attempts the merge now. poll is what the armed check runs, and differs
# only in printing nothing while there is nothing to report, because its stdout
# becomes the watcher's wake text. Both read the pull request first:
#   - checks pending, or no status reported yet: nothing happens and the record
#     stays armed (merge exits 3 saying so);
#   - the pull request or its checks unreadable at the forge (no answer, an
#     empty one, or an error body): nothing happens and the record stays armed
#     (merge exits 1 saying so). poll reports it once per episode, on the
#     second sweep in a row, as one line naming the forge's host and its own
#     error text, and stays silent while it lasts; a read that succeeds ends
#     the episode (<record-id>.read-wait);
#   - merged, closed, a head that moved from the bound one, or a combined
#     status that is not success: the record closes and the outcome is
#     reported, with no merge attempted;
#   - green at the bound head: bin/fm-pr-merge.sh --secondmate-pr runs, and
#     whatever it decides closes the record - merged, or refused with its own
#     first error lines reported. A content-guard finding is such a refusal;
#     nothing here passes --allow-content. The one exception is a refusal whose
#     only findings are the guard being unable to fetch origin/<base> or the
#     head: that leaves the record armed for the next sweep (merge exits 1
#     saying so), and poll reports it once per episode the same way
#     (<record-id>.guard-wait).
# A repository with a landing gate (bin/fm-landing-gate.py) merges only when the
# gate says LAND. Evidence still to come leaves the record armed, reported once
# per episode the same way (<record-id>.gate-wait); a change to rework, or one
# only the captain can decide, closes the record and the report says which. An
# --instruction is the captain's answer at that head; a standing grant is not.
# A closed record never merges again; arming the same pull request again needs a
# fresh captain instruction, or under a grant a new done line from the mate.
# disarm closes an armed record without merging.
# Every close moves the record's files to state/secondmate-prs/closed/ and
# retires its watcher check. The mate's own task records and home are never read
# or written beyond its main-home status and metadata lines; the mate learns of
# the merge through the forge.
#
# A poll that merges runs inside the watcher's per-check time bound
# (bin/fm-watch.sh FM_CHECK_TIMEOUT). A cut run leaves the record armed, and the
# next sweep re-reads the pull request, so a merge that landed before the cut is
# reported as merged rather than attempted again.
#
# Record layout, all mode 0600 under state/secondmate-prs/:
#   <record-id>.meta    kind=secondmate-pr, secondmate=, reported_pr=,
#                       instruction=, instructed_at=, authority= (instruction
#                       or grant), grant_repo= under a grant, worktree= (the
#                       private bare repository), then pr= and pr_head= from
#                       the binding
#   <record-id>.git/    the private bare repository the content guard fetches into
#   <record-id>.*       the binding, guard, and authority records
#                       bin/fm-pr-check.sh and bin/fm-pr-merge.sh write there
#   <record-id>.read-wait, <record-id>.guard-wait, <record-id>.gate-wait
#                       poll's count of consecutive unreadable reads, guard
#                       fetch failures and missing evidence, and whether each
#                       was reported
#   closed/<record-id>-<epoch>/  a closed record, its meta carrying outcome=
#   auto/<record-id>.seen        the done line the auto sweep last acted on
#   auto/<record-id>.retry       that line's consecutive retryable failures
#   auto/<record-id>.pending     the newest done line not yet resolved
#   auto/<secondmate-id>.cursor  how far the sweep has scanned that mate's status
set -eu

usage() {
  sed -n '2,${/^#/!q;p;}' "$0" | sed 's/^# \{0,1\}//'
}

case "${1:-}" in
  -h | --help)
    usage
    exit 0
    ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
RECORDS="$STATE/secondmate-prs"
GRANTS="$CONFIG/secondmate-pr-auto-merge"
AUTO="$RECORDS/auto"

# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-pr-binding-lib.sh
. "$SCRIPT_DIR/fm-pr-binding-lib.sh"
# shellcheck source=bin/fm-parent-channel-lib.sh
. "$SCRIPT_DIR/fm-parent-channel-lib.sh"

die() {  # <message> [exit-code]
  printf 'error: %s\n' "$1" >&2
  exit "${2:-1}"
}

record_value() {  # <file> <key>
  grep "^$2=" "$1" 2>/dev/null | tail -1 | cut -d= -f2- || true
}

one_line() {
  printf '%s' "$1" | tr '\r\n\t' '   '
}

# 0 when a done line on the mate's routed status channel names <url>, compared
# by canonical identity so trailing punctuation or a non-canonical spelling of
# the same pull request still matches.
mate_reported_url() {  # <status-file> <canonical-url>
  local file=$1 want=$2 line token line_verb
  [ -f "$file" ] && [ ! -L "$file" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    status_line_verb "$line" line_verb
    [ "$line_verb" = "done" ] || continue
    while IFS= read -r token; do
      while :; do
        case "$token" in
          *[\).,\;:\'\"]) token=${token%?} ;;
          *) break ;;
        esac
      done
      if ( fm_pr_url_parse "$token" && [ "$FM_PR_URL" = "$want" ] ); then
        return 0
      fi
    done < <(printf '%s\n' "$line" | grep -oE 'https://[^[:space:]]+' || true)
  done < <(grep -F 'https://' "$file" | grep -F 'done' || true)
  return 1
}

# The instruction names the pull request by its URL or by its number as a whole
# token, so an instruction about PR 7 never authorizes PR 70.
instruction_names_pr() {  # <instruction> <url> <number>
  case "$1" in
    *"$2"*) return 0 ;;
  esac
  printf '%s\n' "$1" | grep -Eq "(^|[^0-9])$3([^0-9]|\$)"
}

record_lock() {  # <record-id>
  printf '%s/.secondmate-pr-%s.lock\n' "$RECORDS" "$1"
}

record_id_for() {  # <secondmate-id> <repo> <number>
  printf '%s-pr-%s-%s' "$1" "$2" "$3" | LC_ALL=C tr -c 'A-Za-z0-9_\n-' '_'
}

# 0 when the grant file may be trusted: a regular, single-link file no one but
# its owner can write. Anything else grants nothing.
grants_file_trusted() {
  [ -f "$GRANTS" ] && [ ! -L "$GRANTS" ] || return 1
  [ "$(fm_pr_file_link_count "$GRANTS" 2>/dev/null)" = 1 ] || return 1
  [ -O "$GRANTS" ] || return 1
  [ -z "$(find "$GRANTS" -maxdepth 0 \( -perm -020 -o -perm -002 \) -print 2>/dev/null)" ]
}

# Each well-formed grant as "<mate>\t<host>\t<path>\t<words>" on stdout, the
# repository canonicalized through the same parser that reads pull request
# URLs. With <malformed-var>, the numbers of the lines that grant nothing are
# stored there.
grants_read() {  # [<malformed-var>]
  local line n=0 mate repo words bad=''
  grants_file_trusted || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line=$(one_line "$line")
    case "$line" in
      '' | '#'*) continue ;;
    esac
    [ -n "$(printf '%s' "$line" | tr -d '[:space:]')" ] || continue
    read -r mate repo words <<EOF
$line
EOF
    repo=${repo%/}
    repo=${repo%.git}
    if [ -z "${words:-}" ] || ! fm_pr_task_id_valid "${mate:-}" \
      || ! ( fm_pr_url_parse "$repo/pulls/1" && [ "$FM_PR_PROVIDER" = forgejo ] ); then
      bad="${bad:+$bad }$n"
      continue
    fi
    fm_pr_url_parse "$repo/pulls/1"
    printf '%s\t%s\t%s\t%s\n' "$mate" "$FM_PR_HOST" "$FM_PR_PATH" "$words"
  done < "$GRANTS"
  [ -z "${1:-}" ] || printf -v "$1" '%s' "$bad"
}

# 0 when a grant names <mate> for the repository <host>/<path>; GRANT_WORDS and
# GRANT_REPO then hold the captain's words and the repository URL.
GRANT_WORDS=
GRANT_REPO=
grant_for() {  # <mate> <host> <path>
  local mate host path words
  GRANT_WORDS=
  GRANT_REPO=
  while IFS="$(printf '\t')" read -r mate host path words; do
    if [ "$mate" = "$1" ] && [ "$host" = "$2" ] && [ "$path" = "$3" ]; then
      GRANT_WORDS=$words
      GRANT_REPO="https://$host/$path"
      return 0
    fi
  done < <(grants_read)
  return 1
}

# 0 when <file> is a dependency manifest, lockfile, or vendored file; the
# header owns the list.
dependency_file() {  # <repo-relative path>
  case "$1" in
    vendor/* | */vendor/*) return 0 ;;
  esac
  case "${1##*/}" in
    go.mod | go.sum | go.work | go.work.sum | Cargo.toml | Cargo.lock | package.json \
      | package-lock.json | npm-shrinkwrap.json | yarn.lock | pnpm-lock.yaml \
      | pnpm-workspace.yaml | bun.lock | bun.lockb | requirements*.txt | requirements*.in \
      | constraints*.txt | pyproject.toml | uv.lock | poetry.lock | Pipfile | Pipfile.lock \
      | setup.py | setup.cfg | Gemfile | Gemfile.lock)
      return 0
      ;;
  esac
  return 1
}

# The dependency files the pull request's own diff touches, space-separated,
# from the fetched head in <cache> against its merge base with the fetched
# base branch. Returns 1 when the diff cannot be computed.
pr_dependency_files() {  # <cache> <login> <path> <number> <head>
  local cache=$1 login=$2 path=$3 number=$4 head=$5 base mb changed file found=''
  base=$(tea api --login "$login" --repo "$path" "/repos/{owner}/{repo}/pulls/$number" 2>/dev/null \
    | jq -r 'if type == "object" and (.base.ref | type) == "string" then .base.ref else empty end' 2>/dev/null) \
    || return 1
  [ -n "$base" ] && git check-ref-format --branch "$base" >/dev/null 2>&1 || return 1
  GIT_TERMINAL_PROMPT=0 git -C "$cache" fetch --no-tags --quiet origin \
    "+refs/heads/$base:refs/remotes/origin/$base" >/dev/null 2>&1 || return 1
  mb=$(git -C "$cache" merge-base "refs/remotes/origin/$base" "$head" 2>/dev/null) && [ -n "$mb" ] || return 1
  changed=$(git -C "$cache" -c core.quotePath=false diff --no-ext-diff --no-renames --name-only "$mb" "$head" -- 2>/dev/null) \
    || return 1
  while IFS= read -r file; do
    [ -n "$file" ] || continue
    dependency_file "$file" && found="${found:+$found }$file"
  done <<EOF
$changed
EOF
  printf '%s\n' "$found"
}

# Fetch the pull request's head into <cache> for the content guard, a second
# time after a pause when the first try fails or returns another commit. On
# failure GUARD_FETCH_ERROR holds git's last error line, or the commit fetched.
GUARD_FETCH_ERROR=
guard_fetch_head() {  # <cache> <number> <rid> <want-head>
  local cache=$1 number=$2 rid=$3 want=$4 try err fetched
  GUARD_FETCH_ERROR=
  for try in 1 2; do
    [ "$try" = 1 ] || sleep 2
    fetched=
    if err=$(GIT_TERMINAL_PROMPT=0 git -C "$cache" fetch --no-tags --quiet origin \
        "+refs/pull/$number/head:refs/fm-merge-guard/$rid/head" 2>&1 >/dev/null); then
      fetched=$(git -C "$cache" rev-parse --verify --quiet "refs/fm-merge-guard/$rid/head^{commit}" 2>/dev/null || true)
      [ "$fetched" != "$want" ] || return 0
      err="the forge's refs/pull/$number/head is ${fetched:-unreadable}, not $want"
    fi
    # Keep the last line git printed, without any credentials in a URL.
    GUARD_FETCH_ERROR=$(printf '%s\n' "$err" | sed -e 's#://[^/@[:space:]]*@#://#g' -e '/^[[:space:]]*$/d' | tail -1 | cut -c1-200)
  done
  return 1
}

LOCK_HELD=
SWEEP_LOCK_HELD=
SNAPSHOT=
release_lock() {
  [ -z "$LOCK_HELD" ] || fm_lock_release "$LOCK_HELD" || true
  LOCK_HELD=
}
release_locks() {
  release_lock
  [ -z "$SWEEP_LOCK_HELD" ] || fm_lock_release "$SWEEP_LOCK_HELD" || true
  SWEEP_LOCK_HELD=
  [ -z "$SNAPSHOT" ] || rm -f -- "$SNAPSHOT"
  SNAPSHOT=
}
trap release_locks EXIT

valid_record_id() {
  fm_pr_task_id_valid "$1" || die "invalid second mate PR record id" 2
}

# Move every file of an armed record to closed/, record why, and retire its
# watcher check, so a closed record can never be merged or polled again.
close_record() {  # <record-id> <outcome> <detail>
  local rid=$1 outcome=$2 detail now dest entry
  detail=$(one_line "$3")
  now=$(date +%s)
  dest="$RECORDS/closed/$rid-$now"
  mkdir -p "$RECORDS/closed" || die "could not close second mate PR record $rid"
  mkdir "$dest" || die "could not close second mate PR record $rid"
  printf 'outcome=%s\noutcome_detail=%s\nclosed_at=%s\n' "$outcome" "$detail" "$now" >> "$RECORDS/$rid.meta" \
    || die "could not close second mate PR record $rid"
  for entry in "$RECORDS/$rid".*; do
    [ -e "$entry" ] || [ -L "$entry" ] || continue
    mv -- "$entry" "$dest/" || die "could not close second mate PR record $rid"
  done
  # The fetch cache is only the content guard's input; the closed meta keeps
  # the record of what happened.
  [ ! -d "$dest/$rid.git" ] || rm -rf -- "${dest:?}/$rid.git"
  if [ -e "$STATE/$rid.check.sh" ] || [ -e "$STATE/$rid.check-trust" ]; then
    FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-check-unregister.sh" "$rid" >/dev/null \
      || printf 'warning: the watcher check for %s could not be retired\n' "$rid" >&2
  fi
}

# 0 while the pull request the last fm_pr_forgejo_read_record read is held by
# its author: a draft, or a title that starts with "WIP:" or "[WIP]" in any
# case, the work-in-progress prefixes Forgejo and Gitea recognize. HOLD_REASON
# then names the hold.
HOLD_REASON=
pr_held() {
  local title=${FM_PR_RECORD_TITLE:-}
  HOLD_REASON=
  if [ "${FM_PR_RECORD_DRAFT:-}" = true ]; then
    HOLD_REASON='it is a draft'
    return 0
  fi
  title=${title#"${title%%[![:space:]]*}"}
  case "$title" in
    [Ww][Ii][Pp]:* | \[[Ww][Ii][Pp]\]*)
      HOLD_REASON='its title marks it work in progress'
      return 0
      ;;
  esac
  return 1
}

cmd_arm() {
  local mate=${1:-} raw_url=${2:-} instruction='' presented_head='' url host path owner repo number
  local rid login cache meta tmp check check_tmp fetched bound use_grant=false instruction_given=false
  local authority=instruction grant_repo='' deps
  [ "$#" -ge 2 ] || die "usage: fm-secondmate-pr-merge.sh arm <secondmate-id> <pr-url> (--instruction <words> | --grant) [--head <sha>]" 2
  shift 2
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --instruction)
        [ "$#" -ge 2 ] || die "--instruction requires the captain's words" 2
        instruction=$(one_line "$2")
        instruction_given=true
        shift 2
        ;;
      --grant)
        use_grant=true
        shift
        ;;
      --head)
        [ "$#" -ge 2 ] || die "--head requires a commit" 2
        presented_head=$2
        shift 2
        ;;
      *) die "unknown arm argument: $1" 2 ;;
    esac
  done

  # Only the main home answers to the captain directly; a secondmate home's
  # merges belong to its own tasks.
  local home_rc=0
  fm_parent_channel_home_id "$FM_HOME" >/dev/null 2>&1 || home_rc=$?
  [ "$home_rc" -eq 1 ] \
    || die "arm is refused outside a main home: a secondmate home merges only its own tasks' pull requests"
  fm_pr_task_id_valid "$mate" || die "invalid secondmate id" 2
  [ -f "$STATE/$mate.meta" ] && [ ! -L "$STATE/$mate.meta" ] \
    && [ "$(record_value "$STATE/$mate.meta" kind)" = secondmate ] \
    || die "$mate is not a secondmate this home records"
  fm_pr_url_parse "$raw_url" || die "invalid pull request URL" 2
  url=$FM_PR_URL
  host=$FM_PR_HOST
  path=$FM_PR_PATH
  owner=$FM_PR_OWNER
  repo=$FM_PR_REPO
  number=$FM_PR_NUMBER
  [ "$FM_PR_PROVIDER" = forgejo ] \
    || die "only Forgejo pull requests are supported; $url is a $FM_PR_PROVIDER URL"
  mate_reported_url "$STATE/$mate.status" "$url" \
    || die "$url was not reported in a done line on second mate $mate's status channel; arm only a URL the mate reported"
  if [ "$use_grant" = true ]; then
    [ "$instruction_given" = false ] || die "--grant and --instruction are exclusive: a grant carries the captain's own words" 2
    grant_for "$mate" "$host" "$path" \
      || die "no standing captain grant in config/secondmate-pr-auto-merge names second mate $mate for https://$host/$path"
    instruction=$(one_line "$GRANT_WORDS")
    grant_repo=$GRANT_REPO
    authority=grant
  else
    [ -n "$(printf '%s' "$instruction" | tr -d '[:space:]')" ] \
      || die "no captain instruction recorded; pass the captain's own words with --instruction"
    instruction_names_pr "$instruction" "$url" "$number" \
      || die "the captain instruction does not name $url by its URL or number $number"
  fi
  if [ -n "$presented_head" ]; then
    fm_pr_head_valid "$presented_head" || die "--head must be a full commit id" 2
  fi
  local tool
  for tool in tea jq git; do
    command -v "$tool" >/dev/null 2>&1 || die "arming a Forgejo merge requires tea, jq, and git on PATH"
  done
  login=$(fm_pr_forgejo_login "$host") \
    || die "merging a Forgejo pull request at $host requires exactly one 'tea login' registered for that host (see 'tea login list')"

  rid=$(record_id_for "$mate" "$repo" "$number")
  fm_pr_task_id_valid "$rid" || die "could not derive a record id for $url"
  [ ! -e "$STATE/$rid.meta" ] && [ ! -e "$STATE/$rid.check.sh" ] && [ ! -e "$STATE/$rid.check-trust" ] \
    || die "record id $rid collides with an existing task or check in this home"
  [ ! -L "$RECORDS" ] || die "the second mate PR record directory is not a real directory"
  mkdir -p "$RECORDS"
  chmod 0700 "$RECORDS"
  fm_lock_acquire_wait "$(record_lock "$rid")"
  LOCK_HELD=$(record_lock "$rid")
  meta="$RECORDS/$rid.meta"
  if [ -e "$meta" ] || [ -L "$meta" ]; then
    die "$rid is already armed for $(record_value "$meta" reported_pr); disarm it before arming again"
  fi

  fm_pr_forgejo_read_record "$host" "$path" "$number" \
    || die "could not read $url: ${FM_PR_RECORD_ERROR:-the forge gave no reason}" 5
  [ "$FM_PR_RECORD_MERGED" = false ] && [ "$FM_PR_RECORD_STATE" = open ] \
    || die "$url is not an open, unmerged pull request (state=$FM_PR_RECORD_STATE, merged=$FM_PR_RECORD_MERGED)"
  fm_pr_head_valid "$FM_PR_RECORD_HEAD" || die "could not read the head of $url" 5
  # A grant never covers a pull request its author still holds.
  if [ "$use_grant" = true ] && pr_held; then
    die "$url is held: $HOLD_REASON; the standing grant arms it once the hold is lifted" 6
  fi
  if [ -n "$presented_head" ] && [ "$presented_head" != "$FM_PR_RECORD_HEAD" ]; then
    die "the head of $url is now $FM_PR_RECORD_HEAD, not the presented $presented_head; present the changed pull request to the captain again"
  fi

  # The content guard compares the head against a freshly fetched base inside
  # a git repository; a private bare one is fetched now so the merge-time fetch
  # is incremental and an unreachable repository refuses the arm, not the merge.
  cache="$RECORDS/$rid.git"
  [ ! -e "$cache" ] || rm -rf -- "${RECORDS:?}/$rid.git"
  git init -q --bare "$cache"
  git -C "$cache" remote add origin "https://$host/$owner/$repo.git"
  if ! guard_fetch_head "$cache" "$number" "$rid" "$FM_PR_RECORD_HEAD"; then
    rm -rf -- "${RECORDS:?}/$rid.git"
    die "could not fetch the head of $url from https://$host/$owner/$repo.git for the content guard: ${GUARD_FETCH_ERROR:-git reported nothing}" 5
  fi

  # A standing grant never covers a dependency change; the captain keeps those.
  if [ "$use_grant" = true ]; then
    if ! deps=$(pr_dependency_files "$cache" "$login" "$path" "$number" "$FM_PR_RECORD_HEAD"); then
      rm -rf -- "${RECORDS:?}/$rid.git"
      die "could not compute the diff of $url against its base branch to check for dependency changes; nothing is armed" 5
    fi
    if [ -n "$deps" ]; then
      rm -rf -- "${RECORDS:?}/$rid.git"
      die "$url changes dependency files ($deps); the standing grant does not cover dependency changes, so it waits for the captain's per-PR word" 4
    fi
  fi

  umask 077
  tmp=$(mktemp "$RECORDS/.secondmate-pr-meta.XXXXXX")
  {
    printf '%s\n' \
      "kind=secondmate-pr" \
      "secondmate=$mate" \
      "reported_pr=$url" \
      "instruction=$instruction" \
      "instructed_at=$(date +%s)" \
      "authority=$authority"
    [ -z "$grant_repo" ] || printf 'grant_repo=%s\n' "$grant_repo"
    printf 'worktree=%s\n' "$cache"
  } > "$tmp"
  chmod 0600 "$tmp"
  mv -f -- "$tmp" "$meta"

  # bin/fm-pr-check.sh is the only binding writer; its merge-time path is the one
  # that reads a Forgejo head, so the binding names the head read just above.
  if ! FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$RECORDS" FM_PR_CHECK_MERGE=1 \
      "$SCRIPT_DIR/fm-pr-check.sh" "$rid" "$url" >/dev/null; then
    close_record "$rid" arm-failed "the pull request binding could not be recorded"
    die "could not bind $url; nothing is armed"
  fi
  bound=
  if fm_pr_binding_read "$RECORDS" "$rid" && [ "$FM_PR_BINDING_URL" = "$url" ]; then
    bound=$FM_PR_BINDING_HEAD
  fi
  if [ "$bound" != "$FM_PR_RECORD_HEAD" ]; then
    close_record "$rid" arm-failed "the head moved while the instruction was recorded"
    die "the head of $url moved while arming (bound ${bound:-none}, read $FM_PR_RECORD_HEAD); present it to the captain again"
  fi

  check="$STATE/$rid.check.sh"
  check_tmp=$(mktemp "$STATE/.secondmate-pr-check.XXXXXX")
  {
    printf '#!/usr/bin/env bash\n'
    printf '# Armed by bin/fm-secondmate-pr-merge.sh for %s, reported by second mate %s.\n' "$url" "$mate"
    printf 'FM_HOME=%q FM_STATE_OVERRIDE=%q exec %q poll %q\n' "$FM_HOME" "$STATE" "$SCRIPT_DIR/fm-secondmate-pr-merge.sh" "$rid"
  } > "$check_tmp"
  chmod 0700 "$check_tmp"
  mv -f -- "$check_tmp" "$check"
  if ! FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-check-register.sh" "$rid" >/dev/null; then
    close_record "$rid" arm-failed "the watcher check could not be registered"
    die "could not register the watcher check for $rid; nothing is armed"
  fi
  if [ "$use_grant" = true ]; then
    printf 'armed: %s merges %s, reported by second mate %s, once its checks are green at head %s, under the standing grant for %s\n' \
      "$rid" "$url" "$mate" "$bound" "$grant_repo"
  else
    printf 'armed: %s merges %s, reported by second mate %s, once its checks are green at head %s\n' \
      "$rid" "$url" "$mate" "$bound"
  fi
}

# Count one more failure in the episode file <file>, whose <key> names what
# failed; another key starts a new episode. Returns 0 exactly once per episode,
# on its second failure in a row, when the caller reports it; EPISODE_FAILURES
# then holds the count.
EPISODE_FAILURES=0
episode_failure() {  # <file> <key>
  local file=$1 key=$2 failures=0 reported=0 report=1 tmp
  if [ -f "$file" ] && [ ! -L "$file" ] && [ "$(record_value "$file" key)" = "$key" ]; then
    failures=$(record_value "$file" failures)
    reported=$(record_value "$file" reported)
    case "$failures" in '' | *[!0-9]*) failures=0 ;; esac
  fi
  failures=$((failures + 1))
  EPISODE_FAILURES=$failures
  if [ "$failures" -ge 2 ] && [ "$reported" != 1 ]; then
    report=0
    reported=1
  fi
  if tmp=$(mktemp "${file%/*}/.episode.XXXXXX"); then
    printf 'key=%s\nfailures=%s\nreported=%s\nat=%s\n' "$key" "$failures" "$reported" "$(date +%s)" > "$tmp"
    chmod 0600 "$tmp"
    mv -f -- "$tmp" "$file" || rm -f -- "$tmp"
  fi
  return "$report"
}

# An armed record that cannot progress for a reason a later sweep may clear:
# it stays armed, and poll prints one line per episode naming the reason.
forge_wait() {  # <record-id> <read|guard|gate> <mate> <url> <what happened> <reason>
  if episode_failure "$RECORDS/$1.$2-wait" "$2"; then
    printf 'second mate %s PR %s stays armed but %s on %s sweeps in a row: %s; it is tried again on every sweep and nothing was merged\n' \
      "$3" "$4" "$5" "$EPISODE_FAILURES" "$(one_line "$6")"
  fi
}

# 0 when bin/fm-pr-merge.sh's refusal <output> is the content guard's alone and
# each of its findings is a fetch from the forge that failed, which a later
# sweep may clear; GUARD_WAIT_REASON then holds those findings. Any other
# refusal or finding returns 1 and disarms as before.
GUARD_WAIT_REASON=
guard_fetch_unavailable_only() {  # <fm-pr-merge.sh output>
  local line guard=false reasons=''
  GUARD_WAIT_REASON=
  while IFS= read -r line; do
    case "$line" in
      'error: refusing to merge '*': the content guard found') guard=true ;;
      'error: present this diff stat and these findings to the captain;'*) ;;
      error:* | actionable:*) return 1 ;;
      '  - unavailable: origin/'*' could not be fetched' \
        | '  - unavailable: the verified head '*' could not be fetched')
        reasons="${reasons:+$reasons; }${line#  - unavailable: }"
        ;;
      '  - '*) return 1 ;;
    esac
  done <<EOF
$1
EOF
  [ "$guard" = true ] && [ -n "$reasons" ] || return 1
  GUARD_WAIT_REASON=$reasons
}

# Outcome of the project's landing gate in bin/fm-pr-merge.sh's <output>, whose
# "gate" lines bin/fm-landing-gate.py owns: GATE_ANSWER is empty when no gate
# answered, GATE_WHY its reasons, GATE_NOTES what a landing is worth noting, and
# GATE_QUESTION a closing clause naming the question file for the captain.
GATE_ANSWER=
GATE_WHY=
GATE_NOTES=
GATE_QUESTION=
gate_outcome() {  # <output>
  local file
  GATE_ANSWER=$(printf '%s\n' "$1" | sed -n 's/^gate: //p' | tail -1)
  GATE_WHY=$(printf '%s\n' "$1" | sed -n 's/^gate-why: //p' | head -6 | awk '{ printf "%s%s", (NR > 1 ? "; " : ""), $0 }')
  GATE_NOTES=$(printf '%s\n' "$1" | sed -n 's/^gate-note: //p' | awk '{ printf "; %s", $0 }')
  file=$(printf '%s\n' "$1" | sed -n 's/^gate-question: //p' | tail -1)
  GATE_QUESTION=
  [ -z "$file" ] || GATE_QUESTION="; put the five lines in $file to the captain as they are"
}

# One attempt for an armed record. <mode> is merge or poll; see the header for
# what each outcome does. Prints the captain-relevant outcome on stdout.
attempt() {  # <mode> <record-id>
  local mode=$1 rid=$2 meta url mate login output rc first grant_repo again read_error
  meta="$RECORDS/$rid.meta"
  if [ ! -f "$meta" ] || [ -L "$meta" ]; then
    [ "$mode" = poll ] && return 0
    die "no second mate PR record is armed for $rid"
  fi
  url=$(record_value "$meta" reported_pr)
  mate=$(record_value "$meta" secondmate)
  grant_repo=
  again='present the changed pull request to the captain again'
  if [ "$(record_value "$meta" authority)" = grant ]; then
    grant_repo=$(record_value "$meta" grant_repo)
    again='it re-arms under the standing grant when the second mate reports done again'
    # A grant the captain withdrew stops every record armed under it.
    if ! fm_pr_url_parse "$url" || ! grant_for "$mate" "$FM_PR_HOST" "$FM_PR_PATH" \
      || [ "$GRANT_REPO" != "$grant_repo" ]; then
      close_record "$rid" grant-revoked "no standing grant names $mate for ${grant_repo:-the repository}"
      printf 'second mate %s PR %s: the standing grant for %s is gone, so the automatic merge is withdrawn and nothing was merged\n' \
        "$mate" "$url" "${grant_repo:-its repository}"
      return 0
    fi
  fi
  # A record this script cannot read back can never merge; closing it reports
  # the fault once instead of a silent poll on every sweep.
  if ! fm_pr_url_parse "$url" || ! fm_pr_binding_read "$RECORDS" "$rid" \
    || [ "$FM_PR_BINDING_URL" != "$url" ] || ! fm_pr_head_valid "$FM_PR_BINDING_HEAD"; then
    close_record "$rid" unreadable "the record or its head binding could not be read"
    printf 'second mate PR record %s was unreadable and is disarmed; nothing was merged\n' "$rid"
    [ "$mode" = poll ] && return 0
    return 1
  fi
  read_error=
  if ! login=$(fm_pr_forgejo_login "$FM_PR_HOST"); then
    read_error="no single 'tea login' is registered for $FM_PR_HOST"
  elif ! fm_pr_forgejo_read_record "$FM_PR_HOST" "$FM_PR_PATH" "$FM_PR_NUMBER"; then
    read_error=${FM_PR_RECORD_ERROR:-$FM_PR_HOST gave no reason}
  fi
  if [ -n "$read_error" ]; then
    if [ "$mode" = poll ]; then
      forge_wait "$rid" read "$mate" "$url" "could not be read" "$read_error"
      return 0
    fi
    die "could not read $url: $read_error; $rid stays armed"
  fi
  if [ "$FM_PR_RECORD_MERGED" = true ]; then
    close_record "$rid" merged-elsewhere "already merged when read"
    printf 'second mate %s PR %s is merged; this armed instruction found it already merged, so no merge was attempted\n' "$mate" "$url"
    return 0
  fi
  if [ "$FM_PR_RECORD_STATE" != open ]; then
    close_record "$rid" closed "state is $FM_PR_RECORD_STATE"
    printf 'second mate %s PR %s is %s, not open; the armed merge is withdrawn and nothing was merged\n' "$mate" "$url" "$FM_PR_RECORD_STATE"
    return 0
  fi
  if [ "$FM_PR_RECORD_HEAD" != "$FM_PR_BINDING_HEAD" ]; then
    close_record "$rid" head-moved "head moved from $FM_PR_BINDING_HEAD to $FM_PR_RECORD_HEAD"
    printf 'second mate %s PR %s: merge refused and disarmed, its head moved from the presented %s to %s; %s\n' \
      "$mate" "$url" "$FM_PR_BINDING_HEAD" "$FM_PR_RECORD_HEAD" "$again"
    return 0
  fi
  fm_pr_forgejo_combined_status "$login" "$FM_PR_PATH" "$FM_PR_RECORD_HEAD" "$FM_PR_HOST"
  if [ "$FM_PR_FORGEJO_CI_STATE" = unreadable ]; then
    read_error=${FM_PR_FORGEJO_CI_ERROR:-$FM_PR_HOST gave no reason}
    if [ "$mode" = poll ]; then
      forge_wait "$rid" read "$mate" "$url" "had checks that could not be read" "$read_error"
      return 0
    fi
    die "could not read the checks of $url: $read_error; $rid stays armed"
  fi
  rm -f -- "$RECORDS/$rid.read-wait"
  case "$FM_PR_FORGEJO_CI_STATE" in
    success) ;;
    pending | none)
      [ "$mode" = poll ] && return 0
      printf 'not green yet: %s has combined status "%s" at head %s; %s stays armed and merges once it is green\n' \
        "$url" "$FM_PR_FORGEJO_CI_STATE" "$FM_PR_RECORD_HEAD" "$rid" >&2
      return 3
      ;;
    *)
      # A failed check goes back to the mate until its attempts are used up.
      gate_outcome "$(FM_HOME="$FM_HOME" "$SCRIPT_DIR/fm-landing-gate.py" attempts "$url" --login "$login" 2>/dev/null || true)"
      close_record "$rid" checks-red "combined status $FM_PR_FORGEJO_CI_STATE at $FM_PR_RECORD_HEAD"
      if [ -n "$grant_repo" ]; then
        printf 'second mate %s PR %s: merge refused and disarmed, its checks are "%s" at head %s; nothing was merged; %s%s\n' \
          "$mate" "$url" "$FM_PR_FORGEJO_CI_STATE" "$FM_PR_RECORD_HEAD" "$again" "$GATE_QUESTION"
      else
        printf 'second mate %s PR %s: merge refused and disarmed, its checks are "%s" at head %s; nothing was merged%s\n' \
          "$mate" "$url" "$FM_PR_FORGEJO_CI_STATE" "$FM_PR_RECORD_HEAD" "$GATE_QUESTION"
      fi
      return 0
      ;;
  esac

  rc=0
  output=$(FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" \
    "$SCRIPT_DIR/fm-pr-merge.sh" "$rid" "$url" --secondmate-pr 2>&1) || rc=$?
  [ "$mode" = poll ] || printf '%s\n' "$output" >&2
  gate_outcome "$output"
  if [ "$rc" -eq 0 ]; then
    close_record "$rid" merged "merged at head $FM_PR_RECORD_HEAD"
    if [ -n "$grant_repo" ]; then
      printf 'second mate %s PR %s merged automatically at head %s under the captain'"'"'s standing grant for %s; the mate'"'"'s own home cleans up its task%s\n' \
        "$mate" "$url" "$FM_PR_RECORD_HEAD" "$grant_repo" "$GATE_NOTES"
    else
      printf 'second mate %s PR %s merged at head %s on the recorded captain instruction; the mate'"'"'s own home cleans up its task%s\n' \
        "$mate" "$url" "$FM_PR_RECORD_HEAD" "$GATE_NOTES"
    fi
    return 0
  fi
  # The guard unable to fetch from the forge found nothing; it runs again.
  if guard_fetch_unavailable_only "$output"; then
    if [ "$mode" = poll ]; then
      forge_wait "$rid" guard "$mate" "$url" "was not merged because the content guard could not fetch from the forge" \
        "$GUARD_WAIT_REASON"
      return 0
    fi
    printf 'not merged: the content guard could not fetch from the forge (%s); %s stays armed and is tried again on the next sweep\n' \
      "$GUARD_WAIT_REASON" "$rid" >&2
    return 1
  fi
  rm -f -- "$RECORDS/$rid.guard-wait"
  case "$GATE_ANSWER" in
    WAIT)
      if [ "$mode" = poll ]; then
        forge_wait "$rid" gate "$mate" "$url" "was still missing evidence" "$GATE_WHY$GATE_QUESTION"
        return 0
      fi
      printf 'not merged: evidence is still missing (%s); %s stays armed and is tried again on the next sweep%s\n' \
        "$GATE_WHY" "$rid" "$GATE_QUESTION" >&2
      return 3
      ;;
    REWORK)
      close_record "$rid" gate-rework "$GATE_WHY"
      printf 'second mate %s PR %s goes back for rework and is disarmed: %s; send the mate these reasons; nothing was merged; %s%s\n' \
        "$mate" "$url" "$(one_line "$GATE_WHY")" "$again" "$GATE_QUESTION"
      return 0
      ;;
    ASK)
      close_record "$rid" gate-ask "$GATE_WHY"
      printf 'second mate %s PR %s needs the captain and is disarmed: %s%s; on a yes, arm it again with the captain'"'"'s words\n' \
        "$mate" "$url" "$(one_line "$GATE_WHY")" "$GATE_QUESTION"
      return 0
      ;;
  esac
  first=$(printf '%s\n' "$output" | grep -E '^(error|actionable):|^  - ' | head -4 | tr '\n' ' ')
  close_record "$rid" merge-refused "${first:-bin/fm-pr-merge.sh exited $rc}"
  if [ -n "$grant_repo" ]; then
    # A merge-gate refusal, a content-guard finding among them, is never
    # overridden under a grant; the same head stays unmerged until the captain
    # rules on it.
    printf 'second mate %s PR %s: automatic merge refused and disarmed by the merge gate: %s; nothing merges past this refusal without the captain'"'"'s per-PR word\n' \
      "$mate" "$url" "$(one_line "${first:-bin/fm-pr-merge.sh exited $rc}")"
  else
    printf 'second mate %s PR %s: merge refused and disarmed by the merge gate: %s\n' \
      "$mate" "$url" "$(one_line "${first:-bin/fm-pr-merge.sh exited $rc}")"
  fi
  [ "$mode" = poll ] && return 0
  return 1
}

# This mate's granted repositories as "<host>\t<path>" lines between newlines,
# from the grant lines the sweep read once, so a per-token grant check reads
# no file.
MATE_GRANTS=
mate_grants_load() {  # <mate> <grant-lines>
  local mate host path words nl tab
  nl=$'\n'
  tab=$'\t'
  MATE_GRANTS=$nl
  while IFS="$tab" read -r mate host path words; do
    [ "$mate" = "$1" ] || continue
    MATE_GRANTS="$MATE_GRANTS$host$tab$path$nl"
  done <<EOF
$2
EOF
}

mate_granted() {  # <host> <path>
  case "$MATE_GRANTS" in
    *$'\n'"$1"$'\t'"$2"$'\n'*) return 0 ;;
  esac
  return 1
}

# Each granted pull request the done lines on stdin name, one per line as
# "<url>\t<reported-head>\t<line-key>". The reported head is the commit after
# "<url> head" on that line, or "-" when there is none, since a read splitting
# on tabs would merge an empty field; the key identifies the line itself so the
# sweep acts on it once.
granted_reports() {
  local line line_verb key token next after url head i
  local -a toks
  while IFS= read -r line || [ -n "$line" ]; do
    status_line_verb "$line" line_verb
    [ "$line_verb" = "done" ] || continue
    key=
    read -ra toks <<EOF
$line
EOF
    i=0
    while [ "$i" -lt "${#toks[@]}" ]; do
      token=${toks[$i]}
      i=$((i + 1))
      case "$token" in
        *https://*) token="https://${token#*https://}" ;;
        *) continue ;;
      esac
      while :; do
        case "$token" in
          *[\).,\;:\'\"]) token=${token%?} ;;
          *) break ;;
        esac
      done
      fm_pr_url_parse "$token" && [ "$FM_PR_PROVIDER" = forgejo ] || continue
      url=$FM_PR_URL
      mate_granted "$FM_PR_HOST" "$FM_PR_PATH" || continue
      [ -n "$key" ] || key=$(printf '%s' "$line" | cksum | awk '{print $1 "-" $2}')
      head=-
      next=${toks[$i]:-}
      after=${toks[$((i + 1))]:-}
      after=${after%%[!0-9a-f]*}
      if [ "$next" = head ] && fm_pr_head_valid "$after"; then
        head=$after
      fi
      printf '%s\t%s\t%s\n' "$url" "$head" "$key"
    done
  done
}

seen_key() {  # <record-id>
  record_value "$AUTO/$1.seen" key
}

mark_seen() {  # <record-id> <key> <outcome>
  local rid=${1:?} tmp
  tmp=$(mktemp "$AUTO/.seen.XXXXXX") || return 1
  printf 'key=%s\noutcome=%s\nat=%s\n' "$2" "$3" "$(date +%s)" > "$tmp"
  chmod 0600 "$tmp"
  mv -f -- "$tmp" "$AUTO/$rid.seen" || return 1
  rm -f -- "${AUTO:?}/$rid.retry" "${AUTO:?}/$rid.pending"
}

# The newest unresolved report of one pull request, kept until a sweep resolves
# it, so a retry or a hold outlives the cursor moving past its line.
write_pending() {  # <record-id> <mate> <url> <head> <key>
  local tmp
  tmp=$(mktemp "$AUTO/.pending.XXXXXX") || return 1
  printf 'mate=%s\nurl=%s\nhead=%s\nkey=%s\n' "$2" "$3" "$4" "$5" > "$tmp"
  chmod 0600 "$tmp"
  mv -f -- "$tmp" "$AUTO/$1.pending" || { rm -f -- "${tmp:?}"; return 1; }
}

PENDING_MATE=
PENDING_URL=
PENDING_HEAD=
PENDING_KEY=
read_pending() {  # <file>
  local k v
  PENDING_MATE=
  PENDING_URL=
  PENDING_HEAD=
  PENDING_KEY=
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  while IFS='=' read -r k v; do
    case "$k" in
      mate) PENDING_MATE=$v ;;
      url) PENDING_URL=$v ;;
      head) PENDING_HEAD=$v ;;
      key) PENDING_KEY=$v ;;
    esac
  done < "$1"
  [ -n "$PENDING_MATE" ] && [ -n "$PENDING_URL" ] && [ -n "$PENDING_KEY" ]
}

drop_pending() {  # <mate>
  local file
  for file in "$AUTO"/*.pending; do
    [ -e "$file" ] || [ -L "$file" ] || continue
    if ! read_pending "$file" || [ "$PENDING_MATE" = "$1" ]; then
      rm -f -- "${file:?}"
    fi
  done
}

# cksum of the first <bytes> bytes of <file>, as "<crc>-<length>".
prefix_sum() {  # <file> <bytes>
  if [ "$2" -gt 0 ]; then
    head -c "$2" "$1" | cksum | awk '{print $1 "-" $2}'
  else
    printf '' | cksum | awk '{print $1 "-" $2}'
  fi
}

# Turn the done lines the mate's status channel gained since the last completed
# scan into pending reports, then move the mate's cursor past them; the header
# owns the cursor's rules. Every read comes from one snapshot of the file, so
# the offset never passes a byte this scan did not read.
scan_status() {  # <mate>
  local mate=$1 file="$STATE/$1.status" cursor="$AUTO/$1.cursor" offset=0 prefix='' grants='' fp
  local size end rescan=false url head key rid tmp
  [ -f "$file" ] && [ ! -L "$file" ] || return 0
  # A scan that stopped early left its snapshot behind.
  [ -z "$SNAPSHOT" ] || rm -f -- "${SNAPSHOT:?}"
  SNAPSHOT=
  fp=$(printf '%s' "$MATE_GRANTS" | LC_ALL=C sort | cksum | awk '{print $1 "-" $2}')
  if [ -f "$cursor" ] && [ ! -L "$cursor" ]; then
    offset=$(record_value "$cursor" offset)
    prefix=$(record_value "$cursor" prefix)
    grants=$(record_value "$cursor" grants)
    case "$offset" in '' | *[!0-9]*) rescan=true ;; esac
  else
    rescan=true
  fi
  SNAPSHOT=$(mktemp "$AUTO/.status.XXXXXX") || return 1
  cat -- "$file" > "$SNAPSHOT" || return 1
  size=$(wc -c < "$SNAPSHOT" | tr -d '[:space:]')
  if [ "$rescan" = false ]; then
    if [ "$grants" != "$fp" ] || [ "$offset" -gt "$size" ] \
      || [ "$(prefix_sum "$SNAPSHOT" "$offset")" != "$prefix" ]; then
      rescan=true
    fi
  fi
  if [ "$rescan" = true ]; then
    offset=0
    drop_pending "$mate"
  fi
  # A last line without its newline is still being written; it waits.
  end=$size
  if [ -n "$(tail -c 1 "$SNAPSHOT")" ]; then
    end=$((offset + $(tail -c +"$((offset + 1))" "$SNAPSHOT" | LC_ALL=C sed '$d' | wc -c | tr -d '[:space:]')))
  fi
  if [ "$end" -gt "$offset" ]; then
    while IFS="$(printf '\t')" read -r url head key; do
      [ "$head" != - ] || head=
      fm_pr_url_parse "$url" || continue
      rid=$(record_id_for "$mate" "$FM_PR_REPO" "$FM_PR_NUMBER")
      fm_pr_task_id_valid "$rid" || continue
      if [ "$(seen_key "$rid")" = "$key" ]; then
        rm -f -- "${AUTO:?}/$rid.pending"
        continue
      fi
      write_pending "$rid" "$mate" "$url" "$head" "$key" || return 1
    done < <(tail -c +"$((offset + 1))" "$SNAPSHOT" | head -c "$((end - offset))" \
      | grep -F 'https://' | grep -F 'done' | granted_reports \
      | awk -F '\t' '{ last[$1] = $0; if (!($1 in order)) { order[$1] = ++n; urls[n] = $1 } }
        END { for (i = 1; i <= n; i++) print last[urls[i]] }')
  fi
  if [ "$rescan" = true ] || [ "$end" -gt "$offset" ]; then
    tmp=$(mktemp "$AUTO/.cursor.XXXXXX") || return 1
    printf 'offset=%s\nprefix=%s\ngrants=%s\n' "$end" "$(prefix_sum "$SNAPSHOT" "$end")" "$fp" > "$tmp"
    chmod 0600 "$tmp"
    mv -f -- "$tmp" "$cursor" || { rm -f -- "${tmp:?}"; return 1; }
  fi
  rm -f -- "${SNAPSHOT:?}"
  SNAPSHOT=
}

# Count one retryable failure of the done line <key>, which stays pending so the
# next sweep tries it again. The second failure in a row prints one line; later
# ones for the same line stay silent.
note_retryable() {  # <record-id> <key> <mate> <url> <error>
  if episode_failure "$AUTO/$1.retry" "$2"; then
    printf 'second mate %s PR %s could not be armed under the standing grant on %s sweeps in a row and is retried on every sweep: %s\n' \
      "$3" "$4" "$EPISODE_FAILURES" "$(one_line "$5")"
  fi
}

# Close a grant-armed record that an interrupted arm left without its watcher
# check, so the sweep can arm it again; the caller holds no lock on it.
close_orphaned_grant_record() {  # <record-id>
  local rid=$1 meta="$RECORDS/$1.meta"
  [ "$(record_value "$meta" authority)" = grant ] || return 1
  [ ! -e "$STATE/$rid.check-trust" ] || return 1
  fm_lock_try_acquire "$(record_lock "$rid")" || return 1
  LOCK_HELD=$(record_lock "$rid")
  if [ -f "$meta" ] && [ ! -e "$STATE/$rid.check-trust" ]; then
    close_record "$rid" arm-interrupted "the arm stopped before its watcher check was registered"
  fi
  release_lock
  [ ! -e "$meta" ]
}

# Act on each of the mate's pending reports; the header owns every outcome.
process_pending() {  # <mate>
  local mate=$1 pending rid url head key out rc
  for pending in "$AUTO"/*.pending; do
    read_pending "$pending" || continue
    [ "$PENDING_MATE" = "$mate" ] || continue
    url=$PENDING_URL
    head=$PENDING_HEAD
    key=$PENDING_KEY
    rid=${pending##*/}
    rid=${rid%.pending}
    if ! fm_pr_url_parse "$url" || [ "$FM_PR_PROVIDER" != forgejo ] \
      || [ "$(record_id_for "$mate" "$FM_PR_REPO" "$FM_PR_NUMBER")" != "$rid" ] \
      || ! mate_granted "$FM_PR_HOST" "$FM_PR_PATH" \
      || [ "$(seen_key "$rid")" = "$key" ]; then
      rm -f -- "${pending:?}"
      continue
    fi
    if [ -e "$RECORDS/$rid.meta" ] || [ -L "$RECORDS/$rid.meta" ]; then
      close_orphaned_grant_record "$rid" || continue
    fi
    # An unreadable pull request is retried on a later sweep; a merged or
    # closed one needs nothing; one its author holds waits for the hold to lift.
    if ! fm_pr_forgejo_read_record "$FM_PR_HOST" "$FM_PR_PATH" "$FM_PR_NUMBER" < /dev/null; then
      note_retryable "$rid" "$key" "$mate" "$url" \
        "could not read $url: ${FM_PR_RECORD_ERROR:-the forge gave no reason}" || true
      continue
    fi
    if [ "$FM_PR_RECORD_MERGED" != false ] || [ "$FM_PR_RECORD_STATE" != open ]; then
      mark_seen "$rid" "$key" not-open || true
      continue
    fi
    pr_held && continue
    rc=0
    out=$(FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" FM_CONFIG_OVERRIDE="$CONFIG" \
      "$SCRIPT_DIR/fm-secondmate-pr-merge.sh" arm "$mate" "$url" --grant ${head:+--head "$head"} 2>&1 >/dev/null < /dev/null) \
      || rc=$?
    out=$(printf '%s\n' "$out" | sed -n 's/^error: //p' | head -1)
    case "$rc" in
      0) mark_seen "$rid" "$key" armed || true ;;
      4)
        mark_seen "$rid" "$key" dependency-change || true
        printf 'second mate %s PR %s is not merged automatically: %s\n' "$mate" "$url" "${out:-it changes dependency files}"
        ;;
      5) note_retryable "$rid" "$key" "$mate" "$url" "${out:-arm exited $rc}" || true ;;
      6) ;;
      *)
        mark_seen "$rid" "$key" arm-refused || true
        printf 'second mate %s PR %s could not be armed under the standing grant: %s\n' "$mate" "$url" "${out:-arm exited $rc}"
        ;;
    esac
  done
}

cmd_auto() {
  local home_rc=0 malformed='' fingerprint grants mate seen_mates=' '
  [ "$#" -eq 0 ] || die "usage: fm-secondmate-pr-merge.sh auto" 2
  [ -e "$GRANTS" ] || [ -L "$GRANTS" ] || return 0
  fm_parent_channel_home_id "$FM_HOME" >/dev/null 2>&1 || home_rc=$?
  [ "$home_rc" -eq 1 ] || return 0
  [ ! -L "$RECORDS" ] || return 0
  mkdir -p "$AUTO"
  chmod 0700 "$RECORDS" "$AUTO"
  fm_lock_try_acquire "$RECORDS/.secondmate-pr-auto.lock" || return 0
  SWEEP_LOCK_HELD="$RECORDS/.secondmate-pr-auto.lock"

  # A grant file that cannot be trusted, or a line that grants nothing, is
  # reported once per change of the file.
  fingerprint=$( { ls -ln "$GRANTS" 2>/dev/null; cksum < "$GRANTS" 2>/dev/null; } | cksum | awk '{print $1}')
  if grants_file_trusted; then
    grants_read malformed >/dev/null
  else
    malformed=untrusted
  fi
  if [ "$(cat "$AUTO/.grants-reported" 2>/dev/null || true)" != "$fingerprint" ]; then
    if [ "$malformed" = untrusted ]; then
      printf 'config/secondmate-pr-auto-merge grants nothing: it must be a regular, single-link file only its owner can write\n'
    elif [ -n "$malformed" ]; then
      printf 'config/secondmate-pr-auto-merge lines %s grant nothing: each grant is "<secondmate-id> <Forgejo repository URL> <the captain'"'"'s words>"\n' "$malformed"
    fi
    printf '%s\n' "$fingerprint" > "$AUTO/.grants-reported"
  fi
  [ "$malformed" != untrusted ] || return 0

  grants=$(grants_read)
  while IFS="$(printf '\t')" read -r mate _; do
    [ -n "$mate" ] || continue
    case "$seen_mates" in *" $mate "*) continue ;; esac
    seen_mates="$seen_mates$mate "
    [ -f "$STATE/$mate.meta" ] && [ ! -L "$STATE/$mate.meta" ] \
      && [ "$(record_value "$STATE/$mate.meta" kind)" = secondmate ] || continue
    mate_grants_load "$mate" "$grants"
    scan_status "$mate" || continue
    process_pending "$mate"
  done <<EOF
$grants
EOF
  return 0
}

cmd_merge() {
  local rid=${1:-} rc=0
  [ "$#" -eq 1 ] || die "usage: fm-secondmate-pr-merge.sh merge <record-id>" 2
  valid_record_id "$rid"
  [ -d "$RECORDS" ] && [ ! -L "$RECORDS" ] || die "no second mate PR record is armed for $rid"
  fm_lock_acquire_wait "$(record_lock "$rid")"
  LOCK_HELD=$(record_lock "$rid")
  attempt merge "$rid" || rc=$?
  return "$rc"
}

cmd_poll() {
  local rid=${1:-}
  [ "$#" -eq 1 ] || die "usage: fm-secondmate-pr-merge.sh poll <record-id>" 2
  valid_record_id "$rid"
  [ -d "$RECORDS" ] && [ ! -L "$RECORDS" ] || return 0
  # A manual merge or disarm already holds the record; the next sweep re-reads.
  fm_lock_try_acquire "$(record_lock "$rid")" || return 0
  LOCK_HELD=$(record_lock "$rid")
  attempt poll "$rid" || true
}

cmd_disarm() {
  local rid=${1:-} reason='disarmed on request' meta url
  [ "$#" -ge 1 ] || die "usage: fm-secondmate-pr-merge.sh disarm <record-id> [--reason <text>]" 2
  shift
  if [ "$#" -gt 0 ]; then
    [ "$1" = --reason ] && [ "$#" -eq 2 ] || die "usage: fm-secondmate-pr-merge.sh disarm <record-id> [--reason <text>]" 2
    reason=$2
  fi
  valid_record_id "$rid"
  [ -d "$RECORDS" ] && [ ! -L "$RECORDS" ] || die "no second mate PR record is armed for $rid"
  fm_lock_acquire_wait "$(record_lock "$rid")"
  LOCK_HELD=$(record_lock "$rid")
  meta="$RECORDS/$rid.meta"
  [ -f "$meta" ] && [ ! -L "$meta" ] || die "no second mate PR record is armed for $rid"
  url=$(record_value "$meta" reported_pr)
  close_record "$rid" disarmed "$reason"
  printf 'disarmed: %s; %s will not be merged by this record\n' "$rid" "$url"
}

cmd_list() {
  local meta rid
  [ -d "$RECORDS" ] || return 0
  for meta in "$RECORDS"/*.meta; do
    [ -f "$meta" ] && [ ! -L "$meta" ] || continue
    rid=${meta##*/}
    rid=${rid%.meta}
    printf '%s secondmate=%s pr=%s head=%s instruction=%s\n' "$rid" \
      "$(record_value "$meta" secondmate)" "$(record_value "$meta" reported_pr)" \
      "$(record_value "$meta" pr_head)" "$(record_value "$meta" instruction)"
  done
}

[ "$#" -ge 1 ] || { usage >&2; exit 2; }
sub=$1
shift
case "$sub" in
  arm) cmd_arm "$@" ;;
  auto) cmd_auto "$@" ;;
  merge) cmd_merge "$@" ;;
  poll) cmd_poll "$@" ;;
  disarm) cmd_disarm "$@" ;;
  list) cmd_list ;;
  *) usage >&2; exit 2 ;;
esac
