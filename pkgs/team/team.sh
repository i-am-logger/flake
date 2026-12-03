#!/usr/bin/env bash
# team: a repo's seats as named background Claude sessions (owner, decisions/0296 Changes 12-03).
# A seat is <repo>/.ai/teams/<team>/<member>/seat.toml (the lead: .ai/teams/lead/seat.toml) holding only
# account ("auto" or account@domain), model, effort and instances. Session ids are never stored: a seat's
# session is found by name in `claude agents --json` while it runs, else as the newest transcript of its
# folder under one of the org's logins. Instance 1 runs in the member folder; instance N in <member>/N.
# Names: <repo>-<team>-<member>[-N]; the lead <repo>-lead. A repo's org is its folder under ~/Code
# (TEAM_ORGS maps it to a login domain); "auto" takes that domain's login with the least use under
# TEAM_ROOM percent of its week, so a work repo gets only work logins.
set -euo pipefail
shopt -s inherit_errexit

CODE=${TEAM_CODE:-$HOME/Code}
ACCOUNTS=${TEAM_ACCOUNTS:-$HOME/.claude/accounts}
USAGE=${TEAM_USAGE:-$CODE/logger/ledger/accounts.tsv}
ORGS=${TEAM_ORGS:-logger=myoslabs.com aether-defense-systems=aetherdefensesystems.com}
ROOM=${TEAM_ROOM:-80}
TEMPLATE=${TEAM_LEAD_TEMPLATE:-$CODE/.ai/team/head/templates/lead/CLAUDE.md} # head writes it
MAX_AGE=${TEAM_USAGE_MAX_AGE:-21600} # seconds: auto reads no accounts file older than this (head's item 3)
SHARED=${TEAM_SHARED:-$HOME/.claude} # what every login links to (sessions, settings.json, CLAUDE.md, projects)
ATTACH=1
RELINKED=" "
HANDOFF_PROMPT="team down: write your handoff.md now (where you are, the next step, open questions); you are stopped after it."
HANDOFF_FRESH=${TEAM_HANDOFF_FRESH:-600} # seconds: a handoff.md this recent counts for this stop
HANDOFF_WAIT=${TEAM_HANDOFF_WAIT:-300}   # seconds to wait for the hand-off asked through TEAM_SEND
FORCE=0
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
       team [-C <repo>] scale [--force] <team>/<member> <instances>
       team [-C <repo>] move [--force] <team>/<member>|lead <account@domain>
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
  for pair in $ORGS; do
    [ "${pair%%=*}" = "$org" ] && {
      echo "${pair#*=}"
      return
    }
  done
  die "no login domain for $REPO (org '$org' is not in TEAM_ORGS)"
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

# Each login has its own daemon, and claude agents --json lists only that login's sessions (TEAM6: on
# aether5d the default login listed none of 16 running seats). A seat is looked for under its seat.toml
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
# A session counts by its name or by its folder: a resumed session can lose its name (TEAM6).
running() { # seat instance: "<login> <session id>" while it runs, else nothing
  local n l id d
  n=$(name_of "$1" "$2")
  d=$(dir_of "$1" "$2")
  for l in $(logins_of "$1"); do
    agents "$l"
    id=$(jq -r --arg n "$n" --arg d "$d" '([.[] | select(.name == $n)] + [.[] | select(.cwd == $d)])[0].sessionId // empty' <<<"${AG[$l]}")
    if [ -n "$id" ]; then
      echo "$l $id"
      return
    fi
  done
}

# The newest transcript of a folder: its session id. Every login's projects/ is one folder, so the path
# names no login: a seat's login is its seat.toml account, or auto_login for "auto" (head's review item 2).
transcript() {
  local p=${1//[^a-zA-Z0-9]/-} f
  f=$(find "$ACCOUNTS/$DOMAIN"/*/projects/"$p" -maxdepth 1 -name '*.jsonl' -printf '%T@ %p\n' 2>/dev/null |
    sort -n | tail -1 | cut -d' ' -f2-) || true
  [ -n "$f" ] || return 0
  basename "$f" .jsonl
}

# A login made ready for seats, every run, a no-op when it already is (TEAM6; the owner: "nothing manual").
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
  jq -e --argjson p "$tj" 'all($p[]; . as $k | $root.projects[$k].hasTrustDialogAccepted == true)' \
    --argjson root "$(cat "$c" 2>/dev/null || echo '{}')" -n >/dev/null || need="$need trust"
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
  local l
  for l in $(for s in $(seats "${1:-}"); do logins_of "$s"; done | sort -u); do setup_login "$l"; done
}

# Other sessions in a seat's folder are copies (a resume of a running session forks one): an idle copy is
# stopped; a busy one gets the hand-off note and is stopped by a later run once idle (TEAM6).
stop_copies() { # seat instance keep-id
  local n d l c
  n=$(name_of "$1" "$2")
  d=$(dir_of "$1" "$2")
  for l in $(logins_of "$1"); do
    agents "$l"
    for c in $(jq -r --arg d "$d" --arg k "$3" '.[] | select(.cwd == $d and .sessionId != $k) | "\(.sessionId)/\(.status)"' <<<"${AG[$l]}"); do
      if [ "${c#*/}" = idle ]; then
        CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$l claude stop "${c:0:8}" >/dev/null
        echo "$n: stopped copy ${c:0:8}"
      else
        ask_note "$d"
        echo "$n: copy ${c:0:8} busy, asked in handoff.ask; a later run stops it once idle"
      fi
    done
  done
}

up_one() { # seat instance
  local seat=$1 i=$2 n d id acct want
  n=$(name_of "$seat" "$i")
  d=$(dir_of "$seat" "$i")
  id=$(running "$seat" "$i")
  if [ -n "$id" ]; then
    stop_copies "$seat" "$i" "${id#* }"
    acct=${id% *}
    id=${id#* }
    if [[ $RELINKED == *" $acct "* ]]; then # just set up: restart it so it becomes reachable
      if [ "$(status_of "$n" "$acct")" = idle ]; then
        CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$acct claude stop "${id:0:8}" >/dev/null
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

status_of() { # name login
  agents "$2"
  jq -r --arg n "$1" '[.[] | select(.name == $n)][0].status // empty' <<<"${AG[$2]}"
}

# A skipped seat's note in its folder: what it is asked to do before it can be stopped (head, item 5).
ask_note() { echo "$HANDOFF_PROMPT" >"$1/handoff.ask"; }

handoff_since() { [ -f "$1/handoff.md" ] && [ "$(stat -c %Y "$1/handoff.md")" -ge "$2" ]; }

# Stops a seat instance only after its hand-off (head's review item 5). A seat that is not idle is never
# stopped. An idle one needs a handoff.md from the last HANDOFF_FRESH seconds; else it is asked for one
# through TEAM_SEND ("$TEAM_SEND <name> <text>": no claude verb lets a script message a session) and waited
# for up to HANDOFF_WAIT seconds. --force stops it as it is. Returns 1 when the seat is left running.
down_one() { # seat instance
  local n d id t0 l
  n=$(name_of "$1" "$2")
  d=$(dir_of "$1" "$2")
  id=$(running "$1" "$2")
  [ -n "$id" ] || return 0
  l=${id% *}
  id=${id#* }
  if [ "$FORCE" = 0 ]; then
    if [ "$(status_of "$n" "$l")" != idle ]; then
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
      until handoff_since "$d" "$t0" && [ "$(unset 'AG[$l]' && status_of "$n" "$l")" = idle ]; do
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

each() { # verb filter
  local s i
  agents_all # once per login, in this shell: running runs in $(...) and would ask again per seat (head's item 4)
  for s in $(seats "${2:-}"); do
    for ((i = 1; i <= $(instances "$s"); i++)); do
      case $1 in
        up) up_one "$s" "$i" ;;
        down) down_one "$s" "$i" || LEFT=1 ;;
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

attach() { # seat [instance]: claude attach under the login the seat runs on
  local n r
  [ -f "$TEAMS/$1/seat.toml" ] || die "no seat $1"
  n=$(name_of "$1" "$2")
  r=$(running "$1" "$2")
  [ -n "$r" ] || die "$n is not running"
  CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/${r% *} exec claude attach "$n"
}

REPO_ARG=.
if [ "${1:-}" = -C ]; then
  REPO_ARG=${2:?$(usage)}
  shift 2
fi
REPO=$(git -C "$REPO_ARG" rev-parse --show-toplevel 2>/dev/null) || die "not a git repo: $REPO_ARG"
RNAME=$(basename "$REPO")
TEAMS=$REPO/.ai/teams
DOMAIN=$(domain)
cmd=${1:-}
shift || usage
while [ "${1:-}" = --force ] || [ "${1:-}" = --no-attach ]; do
  if [ "$1" = --force ]; then FORCE=1; else ATTACH=0; fi
  shift
done
case $cmd in
  up)
    bootstrap
    setup_all "${1:-}"
    each up "${1:-}"
    case ${1:-lead} in lead) ;; *) ATTACH=0 ;; esac
    if [ "$ATTACH" = 1 ] && { [ -n "${TEAM_TTY:-}" ] || { [ -t 0 ] && [ -t 1 ]; }; }; then attach lead 1; fi
    ;;
  down) each down "${1:-}" && [ "$LEFT" = 0 ] || exit 3 ;;
  status) each status "${1:-}" ;;
  attach) [ $# -ge 1 ] || usage && attach "$1" "${2:-1}" ;;
  scale) [ $# = 2 ] || usage && scale "$1" "$2" ;;
  move) [ $# = 2 ] || usage && move "$1" "$2" ;;
  *) usage ;;
esac
