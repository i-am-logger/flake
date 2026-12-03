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
RESUME_PROMPT="team up: resumed. Read your handoff.md and carry on."
START_PROMPT="team up: you are this seat. Read your CLAUDE.md, then your handoff.md if there is one."

die() {
  echo "team: $*" >&2
  exit 2
}

usage() {
  cat >&2 <<'EOF'
usage: team [-C <repo>] up|down|status [<team>[/<member>]|lead]
       team [-C <repo>] scale <team>/<member> <instances>
       team [-C <repo>] move <team>/<member>|lead <account@domain>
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
  local d best="" bp=101 p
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

AGENTS=""
agents() { [ -n "$AGENTS" ] || AGENTS=$(claude agents --json); }
running_id() {
  agents
  jq -r --arg n "$1" '[.[] | select(.name == $n)][0].sessionId // empty' <<<"$AGENTS"
}

# The newest transcript of a folder under any of the domain's logins: "<account> <session id>".
transcript() {
  local p=${1//[^a-zA-Z0-9]/-} f
  f=$(find "$ACCOUNTS/$DOMAIN"/*/projects/"$p" -maxdepth 1 -name '*.jsonl' -printf '%T@ %p\n' 2>/dev/null |
    sort -n | tail -1 | cut -d' ' -f2-) || true
  [ -n "$f" ] || return 0
  f=${f#"$ACCOUNTS/$DOMAIN"/}
  echo "${f%%/*} $(basename "$f" .jsonl)"
}

# Copies a session's transcript (and its subagents' folder) from one login to another.
carry() {
  local p=${1//[^a-zA-Z0-9]/-} from=$ACCOUNTS/$DOMAIN/$2/projects to=$ACCOUNTS/$DOMAIN/$3/projects
  [ "$2" = "$3" ] && return
  mkdir -p "$to/$p"
  cp -a "$from/$p/$4.jsonl" "$to/$p/"
  if [ -d "$from/$p/$4" ]; then cp -a "$from/$p/$4" "$to/$p/"; fi
}

up_one() { # seat instance
  local seat=$1 i=$2 n d id acct want t
  n=$(name_of "$seat" "$i")
  d=$(dir_of "$seat" "$i")
  id=$(running_id "$n")
  if [ -n "$id" ]; then
    echo "$n running ${id:0:8}"
    return
  fi
  mkdir -p "$d"
  want=$(get "$TEAMS/$seat/seat.toml" account)
  t=$(transcript "$d")
  if [ -n "$t" ]; then
    acct=${t% *}
    id=${t#* }
    if [ "${want:-auto}" = auto ]; then
      [ "$(use_of "$acct" | cut -d. -f1)" -lt "$ROOM" ] || acct=$(auto_login)
    else
      acct=$(login "$want")
    fi
    carry "$d" "${t% *}" "$acct" "$id"
    (cd "$d" && CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$acct claude --bg --resume "$id" "$RESUME_PROMPT" >/dev/null)
    echo "$n resumed ${id:0:8} on $acct@$DOMAIN"
  else
    if [ "${want:-auto}" = auto ]; then acct=$(auto_login); else acct=$(login "$want"); fi
    (cd "$d" && CLAUDE_CONFIG_DIR=$ACCOUNTS/$DOMAIN/$acct claude --bg -n "$n" \
      --model "$(get "$TEAMS/$seat/seat.toml" model)" --effort "$(get "$TEAMS/$seat/seat.toml" effort)" \
      "$START_PROMPT" >/dev/null)
    echo "$n started on $acct@$DOMAIN"
  fi
}

down_one() { # name
  local id
  id=$(running_id "$1")
  [ -n "$id" ] || return 0
  claude stop "${id:0:8}" >/dev/null
  AGENTS=""
  echo "$1 stopped ${id:0:8}"
}

instances() { local k; k=$(get "$TEAMS/$1/seat.toml" instances); echo "${k:-1}"; }

each() { # verb filter
  local s i
  for s in $(seats "${2:-}"); do
    for ((i = 1; i <= $(instances "$s"); i++)); do
      case $1 in
        up) up_one "$s" "$i" ;;
        down) down_one "$(name_of "$s" "$i")" ;;
        status) status_one "$s" "$i" ;;
      esac
    done
  done
}

status_one() {
  local n id t acct state
  n=$(name_of "$1" "$2")
  agents
  id=$(running_id "$n")
  acct=$(get "$TEAMS/$1/seat.toml" account)
  [ "$acct" = auto ] || acct=${acct%@*}
  if [ -n "$id" ]; then
    state=running
    t=$(transcript "$(dir_of "$1" "$2")")
    [ -n "$t" ] && acct=${t% *}
  else
    t=$(transcript "$(dir_of "$1" "$2")")
    if [ -n "$t" ]; then
      state=stopped
      id=${t#* }
      acct=${t% *}
    else state=new; fi
  fi
  [ "$acct" = auto ] || acct=$acct@$DOMAIN
  printf '%-36s %-28s %-8s %s\n' "$n" "$acct" "$state" "${id:0:8}"
}

bootstrap() {
  [ -n "$(seats)" ] && return
  mkdir -p "$TEAMS/lead"
  printf 'account = "auto"\nmodel = "claude-opus-5-5"\neffort = "xhigh"\ninstances = 1\n' >"$TEAMS/lead/seat.toml"
  echo "$RNAME-lead: bootstrapped .ai/teams/lead/seat.toml"
}

scale() { # seat n
  local s=$1 n=$2 old i
  [ -f "$TEAMS/$s/seat.toml" ] || die "no seat $s"
  [[ $n =~ ^[1-9][0-9]*$ ]] || die "instances must be 1 or more, not '$n'"
  old=$(instances "$s")
  for ((i = n + 1; i <= old; i++)); do down_one "$(name_of "$s" "$i")"; done
  set_key "$TEAMS/$s/seat.toml" instances "$n"
  each up "$s"
}

move() { # seat account@domain
  local s=$1 to i d n id t
  [ -f "$TEAMS/$s/seat.toml" ] || die "no seat $s"
  to=$(login "$2")
  for ((i = 1; i <= $(instances "$s"); i++)); do
    n=$(name_of "$s" "$i")
    d=$(dir_of "$s" "$i")
    down_one "$n"
    t=$(transcript "$d")
    if [ -n "$t" ]; then carry "$d" "${t% *}" "$to" "${t#* }"; fi
  done
  set_key "$TEAMS/$s/seat.toml" account "\"$2\""
  each up "$s"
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
case $cmd in
  up) bootstrap && each up "${1:-}" ;;
  down) each down "${1:-}" ;;
  status) each status "${1:-}" ;;
  scale) [ $# = 2 ] || usage && scale "$1" "$2" ;;
  move) [ $# = 2 ] || usage && move "$1" "$2" ;;
  *) usage ;;
esac
