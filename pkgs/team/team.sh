#!/usr/bin/env bash
# team: a repo's seats as named background Claude sessions.
# A seat is <repo>/.ai/teams/<team>/<member>/seat.toml (the lead: .ai/teams/lead/seat.toml) holding only
# account ("auto" or account@domain), model, effort and instances. Session ids are never stored: a seat's
# session is found by name in `claude agents --json` while it runs, else as the newest transcript of its
# folder under one of the org's logins. Instance 1 runs in the member folder; instance N in <member>/N.
# Names: <repo>-<team>-<member>[-N]; the lead <repo>-lead. A repo's org is its folder under ~/Code
# (TEAM_ORGS, else the orgs file, maps it to a login domain); "auto" takes that domain's login with the least use under
# TEAM_ROOM percent of its week, so a work repo gets only work logins.
set -euo pipefail
shopt -s inherit_errexit
# Development mode: a repo may link this file into its .cops/bin and put that folder on PATH from its devenv,
# which also brings cue.

CODE=${TEAM_CODE:-$HOME/Code}
ACCOUNTS=${TEAM_ACCOUNTS:-$HOME/.claude/accounts}
CONFIG=${TEAM_CONFIG:-$HOME/.config/team/config} # private: usage=<file> and template=<file> lines
conf() { sed -n "/^$1=/{s///p;q;}" "$CONFIG" 2>/dev/null || true; }
USAGE=${TEAM_USAGE:-$(conf usage)}
ORGS=${TEAM_ORGS:-}
ORGS_FILE=${TEAM_ORGS_FILE:-$HOME/.config/team/orgs} # private: one org=domain a line, read when TEAM_ORGS is unset
ROOM=${TEAM_ROOM:-80}
TEMPLATE=${TEAM_TEMPLATE:-$(conf template)} # the lead's CLAUDE.md for a bootstrap
MAX_AGE=${TEAM_USAGE_MAX_AGE:-21600} # seconds: auto reads no accounts file older than this
SHARED=${TEAM_SHARED:-$HOME/.claude} # what every login links to (sessions, settings.json, CLAUDE.md, projects)
ATTACH=1
RELINKED=" "
HANDOFF_PROMPT="team down: write your handoff.md now (where you are, the next step, open questions); you are stopped after it."
HANDOFF_FRESH=${TEAM_HANDOFF_FRESH:-600} # seconds: a handoff.md this recent counts for this stop
HANDOFF_WAIT=${TEAM_HANDOFF_WAIT:-300}   # seconds to wait for the hand-off asked through TEAM_SEND
FORCE=0
FRESH=0
LEFT=0
START_PROMPT="team up: you are this seat. Read your CLAUDE.md, then your handoff.md if there is one."

die() {
  echo "team: $*" >&2
  exit 2
}

usage() {
  cat >&2 <<'EOF'
usage: team [-C <repo>] up [--no-attach] [<team>[/<member>]|lead]
       team [-C <repo>] status [<team>[/<member>]|lead]
       team [-C <repo>] attach <team>/<member>|lead [<instance>]
       team [-C <repo>] down [--force] [<team>[/<member>]|lead]
       team [-C <repo>] stop [<team>[/<member>]|lead]   (every seat as it is, busy too, no hand-over asked; conversations kept)
       team [-C <repo>] restart [--force|--fresh] [<team>[/<member>]|lead]
       team [-C <repo>] scale [--force] <team>/<member> <instances>
       team [-C <repo>] move [--force] <team>/<member>|lead <account@domain>
       team [-C <repo>] message-check [--commit <file> | --hook]   (the protocol: text on stdin, a commit message file, or the SendMessage hook)
A seat is stopped only idle and after its hand-off (TEAM_SEND asks for one); --force stops it as it is.
EOF
  exit 2
}

# A seat.toml value, quotes stripped.
get() { sed -n "s/^$2[[:space:]]*=[[:space:]]*\"\{0,1\}\([^\"]*\)\"\{0,1\}[[:space:]]*\$/\1/p" "$1" | head -1; }

set_key() { sed -i "s|^$2[[:space:]]*=.*|$2 = $3|" "$1"; }

# The org's login domain for the repo.
domain() {
  local org=${REPO#"$CODE"/} pair
  org=${org%%/*}
  if [ -z "$ORGS" ]; then
    [ -r "$ORGS_FILE" ] || die "no login domains: set TEAM_ORGS or write $ORGS_FILE (one org=domain a line)"
    ORGS=$(sed 's/#.*//' "$ORGS_FILE")
  fi
  for pair in $ORGS; do
    [ "${pair%%=*}" = "$org" ] && {
      echo "${pair#*=}"
      return
    }
  done
  die "no login domain for $REPO (org '$org' is not in TEAM_ORGS or $ORGS_FILE)"
}

# A login's use this week, in percent (accounts.tsv keys it account@domain or account@<domain's first label>).
use_of() {
  awk -F'\t' -v a="$1@$DOMAIN" -v b="$1@${DOMAIN%%.*}" '$1 == a || $1 == b { p = $2 } END { print (p == "" ? 0 : p) }' \
    "$USAGE" 2>/dev/null || echo 0
}

# The domain's login with the least use under ROOM.
auto_login() {
  local d best="" bp=101 p age
  [ -f "$USAGE" ] || die "auto needs $USAGE, and there is none"
  age=$(($(date +%s) - $(stat -c %Y "$USAGE")))
  [ "$age" -le "$MAX_AGE" ] || die "auto won't read $USAGE: it is $((age / 3600))h old (more than $((MAX_AGE / 3600))h)"
  for d in "$ACCOUNTS/$DOMAIN"/*/; do
    [ -d "$d" ] || continue
    d=$(basename "$d")
    p=$(use_of "$d")
    p=${p%%.*}
    if [ "$p" -lt "$ROOM" ] && [ "$p" -lt "$bp" ]; then
      best=$d
      bp=$p
    fi
  done
  [ -n "$best" ] || die "no $DOMAIN login with room (all at $ROOM% or more of the week)"
  echo "$best"
}

# Checks an account@domain against the repo's org; prints its account part.
login() {
  [[ $1 == *@* ]] || die "account '$1' is not account@domain"
  [ "${1#*@}" = "$DOMAIN" ] || die "$1 is not a $DOMAIN login: $REPO takes only its org's logins"
  [ -d "$ACCOUNTS/$DOMAIN/${1%@*}" ] || die "no login folder for $1"
  echo "${1%@*}"
}

# Seat folders (relative to .ai/teams) that match the filter, one per line.
seats() {
  local f=${1:-} s
  [ -d "$TEAMS" ] || return 0
  find "$TEAMS" -name seat.toml -not -path '*/.claude/*' -printf '%h\n' | sort | while read -r s; do
    s=${s#"$TEAMS"/}
    [[ $s =~ /[0-9]+$ ]] && continue
    if [ -z "$f" ] || [ "$s" = "$f" ] || [[ $s == "$f"/* ]]; then echo "$s"; fi
  done
}

name_of() {
  local n
  if [ "$1" = lead ]; then n="$RNAME-lead"; else n="$RNAME-${1//\//-}"; fi
  [ "$2" -gt 1 ] && n="$n-$2"
  echo "$n"
}

dir_of() { if [ "$2" -gt 1 ]; then echo "$TEAMS/$1/$2"; else echo "$TEAMS/$1"; fi; }

# Each login has its own daemon, and claude agents --json lists only that login's sessions (the default
# login can list none of the running seats). A seat is looked for under its seat.toml
# login, or under each of the org's logins for "auto". AG caches one list per login for the run.
declare -A AG=()
agents() { [ -n "${AG[$1]:-}" ] || AG[$1]=$(CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$1 claude agents --json); }
org_logins() {
  local d
  for d in "$ACCOUNTS/$DOMAIN"/*/; do if [ -d "$d" ]; then basename "$d"; fi; done
}
agents_all() {
  local l
  for l in $(org_logins); do agents "$l"; done
}
logins_of() { # seat
  local want
  want=$(get "$TEAMS/$1/seat.toml" account)
  if [ "${want:-auto}" = auto ]; then org_logins; else login "$want"; fi
}
# The length of a session's transcript in lines (0 when none). Every login's projects/ is one folder, so
# the first match is the file.
lines_of() { # dir session-id
  local p=${1//[^a-zA-Z0-9]/-} f
  for f in "$ACCOUNTS/$DOMAIN"/*/projects/"$p/$2.jsonl"; do
    if [ -f "$f" ]; then
      wc -l <"$f"
      return
    fi
  done
  echo 0
}
longest() { # dir session-id...: the id with the longest transcript, or nothing
  local d=$1 best="" bl=-1 id l
  shift
  for id in "$@"; do
    l=$(lines_of "$d" "$id")
    if [ "$l" -gt "$bl" ]; then
      best=$id
      bl=$l
    fi
  done
  echo "$best"
}

# A session counts by its name or by its folder: a resumed session can lose its name.
running() { # seat instance: "<login> <session id>" while it runs, else nothing
  local n l id d named
  n=$(name_of "$1" "$2")
  d=$(dir_of "$1" "$2")
  for l in $(logins_of "$1"); do
    agents "$l"
    # Only a live session counts: claude agents also lists stopped ones (no pid, state "blocked"), and
    # counting those leaves seats down while up says "running".
    # Two live sessions under the seat's name (an old fork resumed beside it): the seat is the longer
    # conversation, never whichever the daemon lists first.
    mapfile -t named < <(jq -r --arg n "$n" '.[] | select(.pid != null and .name == $n) | .sessionId' <<<"${AG[$l]}")
    id=$(longest "$d" "${named[@]}")
    [ -n "$id" ] || id=$(jq -r --arg d "$d" '[.[] | select(.pid != null and .cwd == $d)][0].sessionId // empty' <<<"${AG[$l]}")
    if [ -n "$id" ]; then
      echo "$l $id"
      return
    fi
  done
}

# The newest transcript of a folder: its session id. Every login's projects/ is one folder, so the path
# names no login: a seat's login is its seat.toml account, or auto_login for "auto".
transcript() {
  local p=${1//[^a-zA-Z0-9]/-} f
  f=$(find "$ACCOUNTS/$DOMAIN"/*/projects/"$p" -maxdepth 1 -name '*.jsonl' -printf '%T@ %p\n' 2>/dev/null |
    sort -n | tail -1 | cut -d' ' -f2-) || true
  [ -n "$f" ] || return 0
  basename "$f" .jsonl
}

# A login made ready for seats, every run, a no-op when it already is, so nothing is left to do by hand.
# projects/ must be the shared folder (the bind mount); sessions, settings.json and CLAUDE.md link to
# ~/.claude's, a real entry moved first to ~/.claude/archive/accounts/<domain>/<account>/ (never replaced,
# never deleted, as mynixos' accounts-file links() does); the repo and seat folders trusted in .claude.json.
# Those two change Claude's configuration, so inside a Claude session team names the login and refuses.
trust_json() {
  {
    echo "$REPO"
    for s in $(seats); do for ((i = 1; i <= $(instances "$s"); i++)); do dir_of "$s" "$i"; done; done
  } | jq -R . | jq -s .
}
setup_login() { # login
  local a=$ACCOUNTS/$DOMAIN/$1 n need="" arch=$SHARED/archive/accounts/$DOMAIN/$1 c tmp tj
  [ "$(stat -L -c %d:%i "$a/projects" 2>/dev/null || true)" = "$(stat -L -c %d:%i "$SHARED/projects")" ] ||
    die "$1@$DOMAIN: its projects/ is not $SHARED/projects (the bind mount is missing): fix the mount, then run again"
  for n in sessions settings.json CLAUDE.md; do
    [ "$(readlink "$a/$n" || true)" = "$SHARED/$n" ] || need="$need $n"
  done
  c=$a/.claude.json
  tj=$(trust_json)
  # The file is jq's input, never an argument: a login's .claude.json is ~177 KB, past Linux's 128 KiB
  # one-argument limit, and as an argument every check failed (every run set every login up again).
  { if [ -f "$c" ]; then cat "$c"; else echo '{}'; fi; } |
    jq -e --argjson p "$tj" '. as $root | all($p[]; . as $k | $root.projects[$k].hasTrustDialogAccepted == true)' \
      >/dev/null || need="$need trust"
  [ -n "$need" ] || return 0
  [ -z "${CLAUDECODE:-}" ] || die "$1@$DOMAIN needs setup ($need ): run team outside a Claude session"
  for n in sessions settings.json CLAUDE.md; do
    [ "$(readlink "$a/$n" || true)" != "$SHARED/$n" ] || continue
    if [ -e "$a/$n" ] || [ -L "$a/$n" ]; then
      [ ! -e "$arch/$n" ] || die "$1@$DOMAIN: $n is in the way and $arch/$n exists; nothing moved"
      mkdir -p "$arch"
      mv -nT "$a/$n" "$arch/$n"
    fi
    ln -s "$SHARED/$n" "$a/$n"
  done
  [ -f "$c" ] || echo '{}' >"$c"
  tmp=$(mktemp "$c.XXXXXX")
  chmod --reference="$c" "$tmp"
  jq --argjson p "$tj" 'reduce $p[] as $k (.; .projects[$k].hasTrustDialogAccepted = true)' "$c" >"$tmp"
  mv "$tmp" "$c"
  RELINKED="$RELINKED$1 "
  echo "$1@$DOMAIN: set up ($need )"
}
setup_all() { # filter
  local l s i
  for l in $(for s in $(seats "${1:-}"); do logins_of "$s"; done | sort -u); do setup_login "$l"; done
  for s in $(seats "${1:-}"); do for ((i = 1; i <= $(instances "$s"); i++)); do place_settings "$s" "$i"; done; done
}

# A seat's .claude/settings.json, placed by up: the member's .claude/settings.draft.json with its _why
# dropped and "attribution": false written as the object form (a true/false there makes some Claude
# versions skip the whole file), plus the protocol hook on SendMessage when the repo has .ai/teams/protocol.
# A file that differs is archived to ~/.claude/archive/teams/<repo>/<seat>/ first. It is Claude config, so
# inside a Claude session team names the seat and refuses. A running seat that started before its file was
# written is restarted idle, by this run or a later one (settings_newer).
HOOK_BIN=${TEAM_HOOK_BIN:-$(realpath "$0")} # this file
want_settings() { # seat: the settings JSON, or nothing when there is nothing to place
  local draft=$TEAMS/$1/.claude/settings.draft.json proto=0 snips='[]' f
  [ -d "$TEAMS/protocol" ] && proto=1
  [ -f "$draft" ] || [ "$proto" = 1 ] || return 0
  # Every snippet in protocol/hooks/*.settings.json is merged in
  # once: an existing entry running one of the snippet's own commands is replaced, so placing again adds no copy.
  for f in "$TEAMS"/protocol/hooks/*.settings.json; do
    [ -f "$f" ] && snips=$(jq -c --slurpfile s "$f" '. + [$s[0].hooks // {}]' <<<"$snips")
  done
  { if [ -f "$draft" ]; then cat "$draft"; else echo '{}'; fi; } |
    jq --arg cmd "$HOOK_BIN message-check --hook" --argjson proto "$proto" --argjson snips "$snips" '
      del(._why)
      | if .attribution == false then .attribution = {commit: "", pr: ""} else . end
      | if $proto == 1 then
          .hooks.PreToolUse = ([(.hooks.PreToolUse // [])[] | select(.matcher != "SendMessage")]
            + [{matcher: "SendMessage", hooks: [{type: "command", command: $cmd, timeout: 30}]}])
        else . end
      | reduce $snips[] as $ss (.;
          ([$ss[][] | .hooks[]?.command] | unique) as $own
          | reduce ($ss | to_entries[]) as $e (.;
              .hooks[$e.key] = ([(.hooks[$e.key] // [])[]
                | select(([(.hooks // [])[].command] - $own) == [(.hooks // [])[].command])] + $e.value)))'
}
place_settings() { # seat instance
  local d f want arch
  d=$(dir_of "$1" "$2")
  f=$d/.claude/settings.json
  want=$(want_settings "$1")
  [ -n "$want" ] || return 0
  if [ -f "$f" ] && [ "$(jq -S . "$f" 2>/dev/null)" = "$(jq -S . <<<"$want")" ]; then return 0; fi
  [ -z "${CLAUDECODE:-}" ] || die "$(name_of "$1" "$2") needs its settings placed ($f): run team outside a Claude session"
  mkdir -p "$d/.claude"
  if [ -f "$f" ]; then
    arch=$SHARED/archive/teams/$RNAME/$1
    [ "$2" -gt 1 ] && arch=$arch/$2
    mkdir -p "$arch"
    cp -p "$f" "$arch/settings.json.$(date -u +%Y%m%dT%H%M%SZ)"
  fi
  printf '%s\n' "$want" >"$f"
  echo "$(name_of "$1" "$2"): settings placed"
}

# Other sessions in a seat's folder are copies (a resume of a running session forks one): an idle copy is
# stopped; a busy one gets the hand-off note and is stopped by a later run once idle.
# A second live session under the seat's own name is not a copy to stop: it may hold the real conversation
# while an old fork is the copy. Both are named; the lead chooses.
stop_copies() { # seat instance keep-id
  local n d l c cn
  n=$(name_of "$1" "$2")
  d=$(dir_of "$1" "$2")
  for l in $(logins_of "$1"); do
    agents "$l"
    while IFS=$'\t' read -r c cn; do
      [ -n "$c" ] || continue
      if [ "$cn" = "$n" ]; then
        echo "$n: two live sessions under this name: kept ${3:0:8} ($(lines_of "$d" "$3") lines), left ${c:0:8} ($(lines_of "$d" "${c%/*}") lines); neither stopped, the lead chooses"
        continue
      fi
      if [ "${c#*/}" = idle ]; then
        CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$l claude stop "${c:0:8}" >/dev/null
        echo "$n: stopped copy ${c:0:8}"
      else
        ask_note "$d"
        echo "$n: copy ${c:0:8} busy, asked in handoff.ask; a later run stops it once idle"
      fi
    done < <(jq -r --arg d "$d" --arg k "$3" '.[] | select(.pid != null and .cwd == $d and .sessionId != $k) | "\(.sessionId)/\(.status // "busy")\t\(.name // "")"' <<<"${AG[$l]}")
  done
}

# Stopped sessions still listed under a running seat's name leave the list (claude rm keeps the conversation), so one name
# is one session however often the seat was restarted (else attach finds several sessions
# under one name).
prune_stopped() { # seat instance keep-id
  local n l c
  n=$(name_of "$1" "$2")
  # every login of the org: a seat moved to another login leaves its stopped entry in the old one's list
  for l in $(org_logins); do
    agents "$l"
    for c in $(jq -r --arg n "$n" --arg k "$3" '.[] | select(.pid == null and .name == $n and .sessionId != $k) | .sessionId' <<<"${AG[$l]}"); do
      if CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$l claude rm "${c:0:8}" >/dev/null 2>&1; then
        echo "$n: removed stopped ${c:0:8} from the list (its conversation stays)"
      fi
    done
  done
}

# Waits until a stopped session no longer runs (claude stop returns before it exits), up to TEAM_STOP_WAIT s.
stopped_wait() { # login session-id
  local t0=$SECONDS
  while [ $((SECONDS - t0)) -lt "${TEAM_STOP_WAIT:-30}" ]; do
    unset 'AG[$1]'
    agents "$1"
    jq -e --arg id "$2" 'any(.[]; .pid != null and .sessionId == $id)' <<<"${AG[$1]}" >/dev/null || return 0
    sleep "${TEAM_POLL:-1}"
  done
  die "session ${2:0:8} still runs ${TEAM_STOP_WAIT:-30}s after claude stop: not resumed, so no copy is started"
}

settings_newer() { # dir login session-id: its .claude/settings.json was written after the session started
  local f=$1/.claude/settings.json t s
  [ -f "$f" ] || return 1
  t=$(stat -c %.3Y "$f" | tr -d .)
  s=$(jq -r --arg id "$3" '[.[] | select(.sessionId == $id)][0].startedAt // empty' <<<"${AG[$2]}")
  [ -n "$s" ] && [ "$t" -gt "$s" ]
}

up_one() { # seat instance
  local seat=$1 i=$2 n d id acct want
  n=$(name_of "$seat" "$i")
  d=$(dir_of "$seat" "$i")
  id=$(running "$seat" "$i")
  if [ -n "$id" ]; then
    stop_copies "$seat" "$i" "${id#* }"
    prune_stopped "$seat" "$i" "${id#* }"
    acct=${id% *}
    id=${id#* }
    # Just set up (reachable only after a restart), or started before its settings were last written (they
    # are read only at start).
    if [[ $RELINKED == *" $acct "* ]] || settings_newer "$d" "$acct" "$id"; then
      if [ "$(status_of "$id" "$acct")" = idle ]; then
        CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$acct claude stop "${id:0:8}" >/dev/null
        stopped_wait "$acct" "$id" # a resume while it still runs starts a copy
        (cd "$d" && CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$acct claude --bg --resume "$id" "/rename $n" >/dev/null)
        echo "$n restarted ${id:0:8} on $acct@$DOMAIN, set up just now"
      else
        echo "$n busy on $acct@$DOMAIN, set up just now: not restarted; a later run restarts it idle"
      fi
      return
    fi
    echo "$n running ${id:0:8} on $acct@$DOMAIN"
    return
  fi
  mkdir -p "$d"
  want=$(get "$TEAMS/$seat/seat.toml" account)
  if [ "${want:-auto}" = auto ]; then acct=$(auto_login); else acct=$(login "$want"); fi
  id=$(transcript "$d")
  if [ -n "$id" ]; then
    (cd "$d" && CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$acct claude --bg --resume "$id" "/rename $n" >/dev/null)
    echo "$n resumed ${id:0:8} on $acct@$DOMAIN"
  else
    (cd "$d" && CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$acct claude --bg -n "$n" \
      --model "$(get "$TEAMS/$seat/seat.toml" model)" --effort "$(get "$TEAMS/$seat/seat.toml" effort)" \
      "$START_PROMPT" >/dev/null)
    echo "$n started on $acct@$DOMAIN"
  fi
}

status_of() { # session-id login: idle or busy while it runs (only a live session has a status)
  agents "$2"
  jq -r --arg id "$1" '[.[] | select(.pid != null and .sessionId == $id)][0].status // empty' <<<"${AG[$2]}"
}

# A skipped seat's note in its folder: what it is asked to do before it can be stopped.
ask_note() { echo "$HANDOFF_PROMPT" >"$1/handoff.ask"; }

handoff_since() { [ -f "$1/handoff.md" ] && [ "$(stat -c %Y "$1/handoff.md")" -ge "$2" ]; }

# Stops a seat instance only after its hand-off. A seat that is not idle is never
# stopped. An idle one needs a handoff.md from the last HANDOFF_FRESH seconds; else it is asked for one
# through TEAM_SEND ("$TEAM_SEND <name> <text>": no claude verb lets a script message a session) and waited
# for up to HANDOFF_WAIT seconds. --force stops it as it is. Returns 1 when the seat is left running.
# True once a session no longer runs, within TEAM_STOP_WAIT s (claude stop and kill return before it exits).
gone() { # login session-id
  local t0=$SECONDS
  while :; do
    unset 'AG[$1]'
    agents "$1"
    jq -e --arg id "$2" 'any(.[]; .pid != null and .sessionId == $id)' <<<"${AG[$1]}" >/dev/null || return 0
    [ $((SECONDS - t0)) -lt "${TEAM_STOP_WAIT:-30}" ] || return 1
    sleep "${TEAM_POLL:-1}"
  done
}

# Stops a seat instance as it is, busy or idle, with no hand-over asked, and idempotent. Every live session of the seat
# goes, by its name or in its folder (a copy too); one still running TEAM_STOP_WAIT s after claude stop is killed.
# Returns 1 only when a session still runs after the kill. Run again, it finds nothing running and changes nothing.
# Conversations stay: up resumes each seat.
stop_one() { # seat instance
  local n d l c found="" left=0
  n=$(name_of "$1" "$2")
  d=$(dir_of "$1" "$2")
  for l in $(logins_of "$1"); do
    agents "$l"
    for c in $(jq -r --arg n "$n" --arg d "$d" '.[] | select(.pid != null and (.name == $n or .cwd == $d)) | .sessionId' <<<"${AG[$l]}"); do
      found=1
      CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$l claude stop "${c:0:8}" >/dev/null 2>&1 || true
      if gone "$l" "$c"; then
        echo "$n stopped ${c:0:8}"
        continue
      fi
      CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$l claude kill "${c:0:8}" >/dev/null 2>&1 || true
      if gone "$l" "$c"; then
        echo "$n killed ${c:0:8} (it did not stop in ${TEAM_STOP_WAIT:-30}s)"
      else
        echo "$n: ${c:0:8} still runs after stop and kill"
        left=1
      fi
    done
  done
  [ -n "$found" ] || echo "$n not running"
  rm -f "$d/handoff.ask"
  return "$left"
}

down_one() { # seat instance
  local n d id t0 l
  n=$(name_of "$1" "$2")
  d=$(dir_of "$1" "$2")
  id=$(running "$1" "$2")
  [ -n "$id" ] || return 0
  l=${id% *}
  id=${id#* }
  if [ "$FORCE" = 0 ]; then
    if [ "$(status_of "$id" "$l")" != idle ]; then
      ask_note "$d"
      echo "$n busy: not stopped, asked in handoff.ask (it stops idle, after its hand-off; --force stops it now)"
      return 1
    fi
    if ! handoff_since "$d" $(($(date +%s) - HANDOFF_FRESH)); then
      if [ -z "${TEAM_SEND:-}" ]; then
        ask_note "$d"
        echo "$n has no handoff.md from the last $((HANDOFF_FRESH / 60)) min: not stopped (ask it for one, set TEAM_SEND, or --force)"
        return 1
      fi
      t0=$(date +%s)
      "$TEAM_SEND" "$n" "$HANDOFF_PROMPT" >/dev/null || {
        echo "$n: TEAM_SEND failed: not stopped"
        return 1
      }
      until handoff_since "$d" "$t0" && [ "$(unset 'AG[$l]' && status_of "$id" "$l")" = idle ]; do
        if [ $(($(date +%s) - t0)) -ge "$HANDOFF_WAIT" ]; then
          echo "$n wrote no hand-off in ${HANDOFF_WAIT}s: not stopped"
          return 1
        fi
        sleep "${TEAM_POLL:-5}"
      done
    fi
  fi
  CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$l claude stop "${id:0:8}" >/dev/null || die "claude stop ${id:0:8} ($n) failed"
  rm -f "$d/handoff.ask"
  unset 'AG[$l]'
  agents "$l"
  echo "$n stopped ${id:0:8}"
}

instances() { local k; k=$(get "$TEAMS/$1/seat.toml" instances); echo "${k:-1}"; }

# Restarts a seat instance in place: stopped, then resumed by id under its name, so its context is kept;
# every lead may run it.
# An idle seat restarts; a busy one only with --force (a stuck turn); one waiting on a permission prompt never,
# because that prompt is its owner's to answer (team attach). A seat that isn't running is brought up.
restart_one() { # seat instance; returns 1 when the seat is left as it was
  local n d id l st
  n=$(name_of "$1" "$2")
  d=$(dir_of "$1" "$2")
  id=$(running "$1" "$2")
  if [ -z "$id" ]; then
    up_one "$1" "$2"
    return
  fi
  l=${id% *}
  id=${id#* }
  st=$(status_of "$id" "$l")
  if [ "$st" = waiting ]; then
    echo "$n waits on a prompt only its owner answers (team attach $1): not restarted"
    return 1
  fi
  # --fresh: a NEW session from the seat's brief and handoff.md, for a seat whose conversation has grown huge.
  # Only idle and only after a fresh hand-over, since nothing else carries over.
  if [ "$FRESH" = 1 ]; then
    if [ "$st" != idle ]; then
      echo "$n busy: not restarted fresh (it must be idle, after its hand-over)"
      return 1
    fi
    if ! handoff_since "$d" $(($(date +%s) - HANDOFF_FRESH)); then
      ask_note "$d"
      echo "$n has no handoff.md from the last $((HANDOFF_FRESH / 60)) min: not restarted fresh (asked in handoff.ask)"
      return 1
    fi
    CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$l claude stop "${id:0:8}" >/dev/null || die "claude stop ${id:0:8} ($n) failed"
    stopped_wait "$l" "$id"
    # off the list, so the name names only the new session (attach by name); the transcript stays
    CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$l claude rm "${id:0:8}" >/dev/null 2>&1 || true
    (cd "$d" && CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$l claude --bg -n "$n" \
      --model "$(get "$TEAMS/$1/seat.toml" model)" --effort "$(get "$TEAMS/$1/seat.toml" effort)" \
      "$START_PROMPT" >/dev/null)
    unset 'AG[$l]'
    rm -f "$d/handoff.ask"
    echo "$n restarted fresh on $l@$DOMAIN (was ${id:0:8}; its transcript stays)"
    return
  fi
  if [ "$st" != idle ] && [ "$FORCE" = 0 ]; then
    echo "$n busy: not restarted (--force restarts it as it is)"
    return 1
  fi
  CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$l claude stop "${id:0:8}" >/dev/null || die "claude stop ${id:0:8} ($n) failed"
  stopped_wait "$l" "$id" # a resume while it still runs starts a copy
  (cd "$d" && CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$l claude --bg --resume "$id" "/rename $n" >/dev/null)
  unset 'AG[$l]'
  echo "$n restarted ${id:0:8} on $l@$DOMAIN"
}

each() { # verb filter
  local s i
  agents_all # once per login, in this shell: running runs in $(...) and would ask again per seat
  for s in $(seats "${2:-}"); do
    for ((i = 1; i <= $(instances "$s"); i++)); do
      case $1 in
        up) up_one "$s" "$i" ;;
        down) down_one "$s" "$i" || LEFT=1 ;;
        stop) stop_one "$s" "$i" || LEFT=1 ;;
        restart) restart_one "$s" "$i" || LEFT=1 ;;
        status) status_one "$s" "$i" ;;
      esac
    done
  done
}

status_one() {
  local n id acct state=running
  n=$(name_of "$1" "$2")
  id=$(running "$1" "$2")
  acct=$(get "$TEAMS/$1/seat.toml" account)
  acct=${acct:-auto}
  if [ -n "$id" ]; then
    [ "$acct" != auto ] || acct="auto:${id% *}@$DOMAIN"
    id=${id#* }
  else
    id=$(transcript "$(dir_of "$1" "$2")")
    if [ -n "$id" ]; then state=stopped; else state=new; fi
  fi
  printf '%-36s %-28s %-8s %s\n' "$n" "$acct" "$state" "${id:0:8}"
}

bootstrap() {
  local ex
  [ -n "$(seats)" ] && return
  [ -f "$TEMPLATE" ] || die "no lead template $TEMPLATE: a new lead needs its CLAUDE.md"
  mkdir -p "$TEAMS/lead"
  cp "$TEMPLATE" "$TEAMS/lead/CLAUDE.md"
  ex=$(git -C "$REPO" rev-parse --absolute-git-dir)/info/exclude
  mkdir -p "$(dirname "$ex")"
  grep -qx '.ai/' "$ex" 2>/dev/null || echo '.ai/' >>"$ex"
  printf 'account = "auto"\nmodel = "claude-opus-5-5"\neffort = "xhigh"\ninstances = 1\n' >"$TEAMS/lead/seat.toml"
  echo "$RNAME-lead: bootstrapped .ai/teams/lead/{seat.toml,CLAUDE.md}; .ai/ in .git/info/exclude"
}

scale() { # seat n
  local s=$1 n=$2 old i
  [ -f "$TEAMS/$s/seat.toml" ] || die "no seat $s"
  [[ $n =~ ^[1-9][0-9]*$ ]] || die "instances must be 1 or more, not '$n'"
  old=$(instances "$s")
  for ((i = n + 1; i <= old; i++)); do
    down_one "$s" "$i" || die "$s instance $i is still up: instances stays $old"
  done
  set_key "$TEAMS/$s/seat.toml" instances "$n"
  each up "$s"
}

move() { # seat account@domain
  local s=$1 i
  [ -f "$TEAMS/$s/seat.toml" ] || die "no seat $s"
  login "$2" >/dev/null
  for ((i = 1; i <= $(instances "$s"); i++)); do
    down_one "$s" "$i" || die "$s instance $i is still up: not moved (team up restarts any stopped here)"
  done
  set_key "$TEAMS/$s/seat.toml" account "\"$2\""
  each up "$s"
}

attach() { # seat [instance] [wait seconds]: claude attach under the login the seat runs on
  local n r t0=$SECONDS l
  [ -f "$TEAMS/$1/seat.toml" ] || die "no seat $1"
  n=$(name_of "$1" "$2")
  # After up, a seat restarted a moment ago may not be listed yet (up can report it
  # not running while it comes back): ask the daemons again for up to the wait.
  while :; do
    for l in $(logins_of "$1"); do unset 'AG[$l]'; done
    r=$(running "$1" "$2")
    [ -z "$r" ] && [ $((SECONDS - t0)) -lt "${3:-0}" ] || break
    sleep 1
  done
  [ -n "$r" ] || die "$n is not running"
  # By id: a stopped session keeps its name in the list, and two names make attach ask "Use the id".
  r=${r#* }
  CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$(running "$1" "$2" | cut -d' ' -f1) exec claude attach "${r:0:8}"
}

# The seat-to-seat protocol. A message to another seat, or a commit message,
# carries its events as JSON lines, the last paragraph before any trailer block (cops README "## Commits");
# each passes `cue vet` against <repo>/.ai/teams/protocol/<subject>.cue, the subject being the topic's first
# part. A message also ends with From: and To: trailers; a commit may publish no event. Every refusal says why
# and the shape, and is one line (time, who, reason, line 1) in .ai/teams/protocol-log.tsv.
SHAPE='area: summary

The body, in Markdown.

{"schema":1,"topic":"<subject>/<id>","event":"<verb>","data":{}}

From: seat=<you>
To: seat=<them>'
proto_subjects() {
  local f s=""
  for f in "$TEAMS"/protocol/*.cue; do if [ -f "$f" ]; then s="$s${s:+, }$(basename "$f" .cue)"; fi; done
  echo "${s:-none}"
}
proto_refuse() { # who line-1 reason
  printf '%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$3" "$2" >>"$TEAMS/protocol-log.tsv"
  printf 'protocol: refused: %s\nSubjects: %s (.ai/teams/protocol/<subject>.cue). A missing event or a bug in the protocol is reported as an issue opened. The shape:\n%s\n' \
    "$3" "$(proto_subjects)" "$SHAPE" >&2
  exit 2
}
blank() { [[ -z ${L[$1]//[[:space:]]/} ]]; }
para_from() { # end: the first line of the paragraph that ends there
  local i=$1
  while ((i > 0)) && ! blank $((i - 1)); do i=$((i - 1)); done
  echo "$i"
}
proto_check() { # kind (message or commit) who; the text on stdin
  local kind=$1 who=$2 line first n s end i top subj err trailers="" K=()
  local -a L
  mapfile -t L
  if [ "$kind" = commit ]; then # git's comment lines are not part of the message
    for line in "${L[@]}"; do [[ $line == \#* ]] || K+=("$line"); done
    L=(${K[@]+"${K[@]}"})
  fi
  while ((${#L[@]} > 0)) && blank $((${#L[@]} - 1)); do unset "L[$((${#L[@]} - 1))]"; done
  first=${L[0]:-}
  n=${#L[@]}
  [ -d "$TEAMS/protocol" ] || proto_refuse "$who" "$first" "no protocol at $TEAMS/protocol"
  ((n > 0)) || proto_refuse "$who" "" "an empty message"
  end=$((n - 1))
  s=$(para_from "$end")
  if ((s > 0)); then
    trailers=1
    for ((i = s; i <= end; i++)); do [[ ${L[i]} =~ ^[A-Za-z][A-Za-z0-9-]*:\  ]] || trailers=""; done
  fi
  if [ -n "$trailers" ]; then
    trailers=$(printf '%s\n' "${L[@]:s}")
    end=$((s - 1))
    while ((end > 0)) && blank "$end"; do end=$((end - 1)); done
    s=$(para_from "$end")
  fi
  for ((i = 0; i < n; i++)); do
    if { ((i < s)) || ((i > end)); } && [[ ${L[i]} == '{"schema"'* ]]; then
      proto_refuse "$who" "$first" "an event line outside the last paragraph before the trailers (line $((i + 1)))"
    fi
  done
  # A commit cites its issue as an event line (the repo's rule: every commit cites an issue).
  # The protocol is that rule's one implementation; the commit-msg hook calls this checker.
  local cites="a commit cites its issue as an event line (topic issue/<N>) in the last paragraph before the trailers"
  if [[ ${L[s]} != '{'* ]]; then
    [ "$kind" = commit ] && proto_refuse "$who" "$first" "$cites"
    proto_refuse "$who" "$first" "no event line in the last paragraph before the trailers"
  fi
  if [ "$kind" = commit ] && ! printf '%s\n' "${L[@]:s:end-s+1}" | grep -qE '"topic": *"issue/'; then
    proto_refuse "$who" "$first" "$cites"
  fi
  if [ "$kind" = message ]; then
    if ! grep -q '^From: ' <<<"$trailers" || ! grep -q '^To: ' <<<"$trailers"; then
      proto_refuse "$who" "$first" "a message ends with From: and To: trailers"
    fi
    # A send-time stamp in the subject line, "(HH:MMZ)" or "(HH:MM:SSZ)", comes from the clock: more than 2 minutes
    # off the host clock is refused, so a guessed stamp never passes.
    if [[ $first =~ \(([0-2][0-9]):([0-5][0-9])(:[0-5][0-9])?Z\)[[:space:]]*$ ]]; then
      local said=$((10#${BASH_REMATCH[1]} * 60 + 10#${BASH_REMATCH[2]})) clock d
      clock=$((10#$(date -u +%H) * 60 + 10#$(date -u +%M)))
      d=$(((said - clock + 1440) % 1440))
      ((d <= 720)) || d=$((1440 - d))
      ((d <= 2)) || proto_refuse "$who" "$first" "the stamp is $d minutes off the host clock (now $(date -u +%H:%MZ)): a stamp comes from date -u, or is left out"
    fi
    # The sender is the seat whose folder the session runs in; a From naming another seat could pass as its
    # approval.
    if [ -n "${SENDER:-}" ] && ! grep -qx "From: seat=$SENDER" <<<"$trailers"; then
      proto_refuse "$who" "$first" "From: names another seat: this session is $SENDER, so From: seat=$SENDER"
    fi
    # To names the session the message goes to (a uds: address is no seat name, so it isn't compared).
    local named
    named=$(sed -n 's/^To: seat=//p' <<<"$trailers" | head -1)
    if [ -n "${RECIPIENT:-}" ] && [[ $RECIPIENT != uds:* ]] && [ "$named" != "$RECIPIENT" ]; then
      proto_refuse "$who" "$first" "To: names $named, but the message goes to $RECIPIENT: To: seat=$RECIPIENT"
    fi
  fi
  for ((i = s; i <= end; i++)); do
    line=${L[i]}
    top=$(jq -er 'if type == "object" and (.topic | type) == "string" then .topic else error end' <<<"$line" 2>/dev/null) ||
      proto_refuse "$who" "$first" "not a JSON event (the last paragraph holds only event lines): $line"
    subj=${top%%/*}
    [ -f "$TEAMS/protocol/$subj.cue" ] || proto_refuse "$who" "$first" "unknown subject $subj in $top"
    # Without cue the check cannot run: say so, never blame the message.
    command -v cue >/dev/null ||
      proto_refuse "$who" "$first" "the checker is missing: cue is not on this session's PATH; the message itself was not checked"
    err=$(cue vet -c -d '#Event' "$TEAMS/protocol/$subj.cue" json: - <<<"$line" 2>&1 >/dev/null) ||
      proto_refuse "$who" "$first" "$top $(jq -r '.event // "?"' <<<"$line"): $(head -1 <<<"$err")"
  done
  # Accepted: what proto_hook records in events.jsonl.
  if [ "$kind" = message ]; then
    EV_FROM=$(sed -n 's/^From: seat=//p' <<<"$trailers" | head -1)
    EV_TO=$(sed -n 's/^To: seat=//p' <<<"$trailers" | head -1)
    EV_LINES=$(printf '%s\n' "${L[@]:s:end-s+1}")
  fi
}
# The PreToolUse hook on SendMessage: a structured reply (an object), a message to one's own parent ("main") and
# one to one's own subagent, addressed by its agent id, pass; a
# session outside a repo with a protocol is not checked. An accepted message's events are appended to
# .ai/teams/events.jsonl, one line each as {at, from, to, event}, under a lock so parallel seats never interleave lines.
proto_hook() {
  local in cwd
  in=$(cat)
  [ "$(jq -r '.tool_name // empty' <<<"$in")" = SendMessage ] || exit 0
  jq -e '(.tool_input.message | type) == "string" and .tool_input.to != "main"
    and ((.tool_input.to // "") | test("^a[0-9a-f]{16}$") | not)' <<<"$in" >/dev/null || exit 0
  cwd=$(jq -r '.cwd // empty' <<<"$in")
  # The seat is the folder the session started in: its shell may have cd'd since (a seat at the repo
  # root could otherwise sign as another seat). The transcript's first recorded cwd is that
  # folder; its head is enough, so a long transcript costs nothing.
  local tp start
  tp=$(jq -r '.transcript_path // empty' <<<"$in")
  if [ -n "$tp" ] && [ -f "$tp" ]; then
    # jq reads all of head's 200 lines and prints one value: nothing closes a pipe early (a `| head -1` here died of
    # SIGPIPE on real transcripts, exit 141, and any exit but 2 lets the message through).
    start=$(head -n 200 "$tp" | jq -rn '[inputs | select(type == "object" and (.cwd | type) == "string") | .cwd][0] // empty' 2>/dev/null) || start=""
    [ -z "$start" ] || cwd=$start
  fi
  REPO=$(git -C "${cwd:-.}" rev-parse --show-toplevel 2>/dev/null) || exit 0
  TEAMS=$REPO/.ai/teams
  [ -d "$TEAMS/protocol" ] || exit 0
  local rel=${cwd#"$TEAMS"/} inst=1
  if [ "$rel" != "$cwd" ] && [ -f "$TEAMS/${rel%/[0-9]*}/seat.toml" ]; then # a seat folder: its name is the sender
    [[ $rel =~ /([0-9]+)$ ]] && inst=${BASH_REMATCH[1]} && rel=${rel%/*}
    RNAME=$(basename "$REPO")
    SENDER=$(name_of "$rel" "$inst")
  fi
  RECIPIENT=$(jq -r '.tool_input.to // empty' <<<"$in")
  proto_check message "${cwd#"$TEAMS"/}" < <(jq -r '.tool_input.message' <<<"$in")
  [ -n "${EV_LINES:-}" ] || return 0
  (
    flock 9
    jq -c --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg f "$EV_FROM" --arg t "$EV_TO" \
      '{at: $at, from: $f, to: $t, event: .}' <<<"$EV_LINES" >>"$TEAMS/events.jsonl"
  ) 9>>"$TEAMS/events.lock"
}

ARGS=$*
REPO_ARG=.
if [ "${1:-}" = -C ]; then
  REPO_ARG=${2:?$(usage)}
  shift 2
fi
if [ "${1:-}" = message-check ] && [ "${2:-}" = --hook ]; then
  proto_hook
  exit 0
fi
REPO=$(git -C "$REPO_ARG" rev-parse --show-toplevel 2>/dev/null) || die "not a git repo: $REPO_ARG"
RNAME=$(basename "$REPO")
TEAMS=$REPO/.ai/teams
if [ "${1:-}" = message-check ]; then
  if [ "${2:-}" = --commit ]; then proto_check commit commit <"${3:?$(usage)}"; else proto_check message stdin; fi
  exit 0
fi
DOMAIN=$(domain)
cmd=${1:-}
shift || usage
while [ "${1:-}" = --force ] || [ "${1:-}" = --no-attach ] || [ "${1:-}" = --fresh ]; do
  case $1 in --force) FORCE=1 ;; --fresh) FRESH=1 ;; *) ATTACH=0 ;; esac
  shift
done
# A seat starts only inside its repo's devenv, which brings the tools its hooks run (cue among them).
case $cmd in
  up | restart | move)
    if [ -f "$REPO/devenv.nix" ] && [ "$(realpath -m "${DEVENV_ROOT:-/nonexistent}")" != "$REPO" ]; then
      die "$cmd starts seats only inside $RNAME's devenv: run devenv shell -- team $ARGS"
    fi
    ;;
esac
case $cmd in
  up)
    bootstrap
    setup_all "${1:-}"
    each up "${1:-}"
    case ${1:-lead} in lead) ;; *) ATTACH=0 ;; esac
    if [ "$ATTACH" = 1 ] && { [ -n "${TEAM_TTY:-}" ] || { [ -t 0 ] && [ -t 1 ]; }; }; then attach lead 1 "${TEAM_ATTACH_WAIT:-15}"; fi
    ;;
  down) each down "${1:-}" && [ "$LEFT" = 0 ] || exit 3 ;;
  stop) each stop "${1:-}" && [ "$LEFT" = 0 ] || exit 3 ;;
  restart) each restart "${1:-}" && [ "$LEFT" = 0 ] || exit 3 ;;
  status) each status "${1:-}" ;;
  attach) [ $# -ge 1 ] || usage && attach "$1" "${2:-1}" ;;
  scale) [ $# = 2 ] || usage && scale "$1" "$2" ;;
  move) [ $# = 2 ] || usage && move "$1" "$2" ;;
  *) usage ;;
esac
