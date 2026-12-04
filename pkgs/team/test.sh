#!/usr/bin/env bash
# Tests for team (pkgs/team/team.sh) against a stub claude: no test starts a real session.
# Usage: test.sh [<path to team>]   (default: team.sh beside this file, also through a link)
# check() evals its condition when it runs, so the single quotes and the names it reads are meant.
# shellcheck disable=SC2016,SC2034,SC2329
set -euo pipefail
TEAM=$(realpath "${1:-$(dirname "$(realpath "${BASH_SOURCE[0]}")")/team.sh}")
# Scratch under TEAM_TEST_DIR, else $TMPDIR.
B=${TEAM_TEST_DIR:-${TMPDIR:?set TEAM_TEST_DIR or TMPDIR}/team-test}
mkdir -p "$B"
T=$(mktemp -d "$B/XXXXXX")
trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
check() { if eval "$2"; then ok "$1"; else no "$1"; fi; }
check "scratch is not under /tmp" '[[ $T != /tmp/* ]]'

export HOME=$T/home TEAM_CODE=$T/home/Code TEAM_ACCOUNTS=$T/home/.claude/accounts
export TEAM_USAGE=$T/usage.tsv STUB_LOG=$T/claude.log
mkdir -p "$T/bin" "$TEAM_ACCOUNTS"/example.com/{login1,login2} "$TEAM_ACCOUNTS"/example.org/login9
unset TEAM_ORGS TEAM_ORGS_FILE
mkdir -p "$HOME/.config/team" && printf 'logger=example.com\nother-org=example.org\n' >"$HOME/.config/team/orgs"
# The real shape: every login's projects/ is one folder.
mkdir -p "$HOME/.claude/projects"
for l in example.com/login1 example.com/login2 example.org/login9; do ln -s "$HOME/.claude/projects" "$TEAM_ACCOUNTS/$l/projects"; done
# The shared entries a login links to; login2 starts with its own sessions folder.
mkdir -p "$HOME/.claude/sessions" "$TEAM_ACCOUNTS/example.com/login2/sessions"
touch "$HOME/.claude/settings.json" "$HOME/.claude/CLAUDE.md" "$TEAM_ACCOUNTS/example.com/login2/sessions/x"
echo '{"keep":1}' >"$TEAM_ACCOUNTS/example.com/login2/.claude.json"
unset CLAUDECODE # these tests may run from a Claude session; 10c sets it on purpose
printf 'login1@example\t90\tDec 6\nx\nlogin2@example\t10\tDec 6\n' >"$TEAM_USAGE"
: >"$STUB_LOG"

# The stub: logs "<config dir>|<cwd>|<args>"; --bg writes a transcript and lists the session as running;
# --resume keeps the id and the name it had; stop drops it from the list. Each login has its own daemon, so its
# own list; the default login may list none.
echo "#!$(command -v bash)" >"$T/bin/claude" # the Nix sandbox has no /usr/bin/env
cat >>"$T/bin/claude" <<'EOF'
set -euo pipefail
echo "${CLAUDE_CONFIG_DIR:-}|$PWD|$*" >>"$STUB_LOG"
AG=${CLAUDE_CONFIG_DIR:-$HOME/.claude}/agents.json
[ -f "$AG" ] || { mkdir -p "$(dirname "$AG")" && echo '[]' >"$AG"; }
case "$1" in
  agents) cat "$AG" ;;
  stop | kill) # STUB_STOP_NOOP: a session slow to stop, still running when claude stop returns; kill always ends it
    [ "$1" = stop ] && [ -n "${STUB_STOP_NOOP:-}" ] && exit 0
    # as the real daemon does: a stopped session stays listed, with no pid and no status
    jq --arg id "$2" 'map(if .sessionId[0:8] == $id then del(.pid, .status) | .state = "blocked" else . end)' "$AG" >"$AG.n"
    mv "$AG.n" "$AG" ;;
  --bg)
    shift; name=""; id=""
    while [ $# -gt 0 ]; do case $1 in -n) name=$2; shift 2 ;; --resume) id=$2; shift 2 ;; --model | --effort) shift 2 ;; *) shift ;; esac; done
    p=$CLAUDE_CONFIG_DIR/projects/${PWD//[^a-zA-Z0-9]/-}
    mkdir -p "$p"
    if [ -z "$id" ]; then
      id=$(printf '%08x-0000-4000-8000-%012x' "$(wc -l <"$STUB_LOG")" "$RANDOM")
      echo "{\"name\":\"$name\"}" >"$p/$id.jsonl"
    else
      [ -f "$p/$id.jsonl" ] || { echo "No conversation found with session ID: $id" >&2; exit 1; }
      name=$(jq -r .name "$p/$id.jsonl" | head -1)
    fi
    jq --arg n "$name" --arg id "$id" --arg c "$PWD" --argjson t "$(date +%s%3N)" --argjson p "$$" \
      'map(select(.sessionId != $id)) + [{name: $n, sessionId: $id, status: "idle", cwd: $c, kind: "bg", pid: $p, startedAt: $t}]' \
      "$AG" >"$AG.n"
    mv "$AG.n" "$AG"
    echo "${id:0:8}" ;;
  attach) echo "attached $2" ;;
  rm) # as the real one: only a stopped session leaves the list; its conversation (transcript) stays
    jq -e --arg id "$2" 'any(.[]; .sessionId[0:8] == $id and .pid != null)' "$AG" >/dev/null && { echo "still running: $2" >&2; exit 1; }
    jq --arg id "$2" 'map(select(.sessionId[0:8] != $id))' "$AG" >"$AG.n" && mv "$AG.n" "$AG"
    echo "removed $2" ;;
  *) echo "stub: unexpected $*" >&2; exit 9 ;;
esac
EOF
chmod +x "$T/bin/claude"
export PATH=$T/bin:$PATH

R=$TEAM_CODE/logger/demo
TPL=$TEAM_CODE/.ai/team/head/templates/lead/CLAUDE.md
printf 'template=%s\n' "$TPL" >"$HOME/.config/team/config" # bootstrap reads the template from the config file
mkdir -p "$(dirname "$TPL")" && echo "# lead template" >"$TPL"
mkdir -p "$R" && git -C "$R" init -q
A=$TEAM_ACCOUNTS/example.com
LEAD=$R/.ai/teams/lead
# Every login's live sessions together (the tests look across daemons; team must ask the right one). A stopped
# session stays listed with no pid; LISTED counts those too.
ALL() { { cat "$TEAM_ACCOUNTS"/*/*/agents.json "$HOME/.claude/agents.json" 2>/dev/null || true; } | jq -s 'add // [] | map(select(.pid != null))'; }
LISTED() { { cat "$TEAM_ACCOUNTS"/*/*/agents.json "$HOME/.claude/agents.json" 2>/dev/null || true; } | jq -s 'add // []'; }
starts() { grep -c -- "--bg" "$STUB_LOG" || true; }

# 1. An empty .ai/teams bootstraps a lead, on the org's login with room (login2: login1 is at 90%).
"$TEAM" -C "$R" up >"$T/out" 2>&1 || no "bootstrap exits 0: $(cat "$T/out")"
check "bootstrap writes lead/seat.toml" '[ -f "$LEAD/seat.toml" ] && grep -q "^account = \"auto\"" "$LEAD/seat.toml"'
check "seat.toml holds only account, model, effort, instances" '[ "$(cut -d" " -f1 "$LEAD/seat.toml" | sort | tr "\n" " ")" = "account effort instances model " ]'
check "bootstrap copies head's lead template to lead/CLAUDE.md" 'cmp -s "$TPL" "$LEAD/CLAUDE.md"'
check "bootstrap keeps .ai/ out of git (info/exclude)" 'grep -qx ".ai/" "$R/.git/info/exclude"'
check "the lead starts as demo-lead in its folder on login2" 'grep -q "^$A/login2|$LEAD|--bg -n demo-lead --model claude-opus-5-5 --effort xhigh" "$STUB_LOG"'

# 2. Up again: a running seat is left alone.
"$TEAM" -C "$R" up >"$T/out" 2>&1
check "up skips a running seat" '[ "$(starts)" = 1 ] && grep -q "demo-lead.*running" "$T/out"'
check "status finds it running in its login's daemon" '"$TEAM" -C "$R" status | grep -q "demo-lead .*auto:login2@example.com .*running"'
"$TEAM" -C "$R" attach lead >"$T/out" 2>&1 || no "attach exits 0: $(cat "$T/out")"
check "attach runs claude attach under the seat's login" 'grep -q "^$A/login2|.*|attach [0-9a-f]\{8\}$" "$STUB_LOG"'
check "nothing written into .ai/teams but seat.toml and CLAUDE.md" '[ "$(find "$R/.ai/teams" -type f | wc -l)" = 2 ]'

# 3. Down stops it; up resumes the same session by id, with no other flags (flags start a copy).
id=$(jq -r '.[0].sessionId' <(ALL))
touch "$LEAD/handoff.md" # the seat's hand-off: down stops an idle seat only after one (5b)
"$TEAM" -C "$R" down >/dev/null
check "down stops it by short id" 'grep -q "|stop ${id:0:8}$" "$STUB_LOG" && [ "$(ALL | jq length)" = 0 ]'
check "a stopped seat stays listed with no pid, and status shows it stopped" '[ "$(LISTED | jq length)" -ge 1 ] && "$TEAM" -C "$R" status | grep -q "demo-lead.*stopped"'
check "status shows it stopped" '"$TEAM" -C "$R" status | grep -q "demo-lead.*stopped"'
"$TEAM" -C "$R" up >/dev/null
check "up resumes it from its newest transcript" 'grep -qE "^$A/login2\|$LEAD\|--bg --resume $id [^-]" "$STUB_LOG"'
check "the resume prompt is /rename <name>, so the name holds" 'grep -q -- "--resume $id /rename demo-lead$" "$STUB_LOG"'

# 4. Names <repo>-<team>-<member>; instance 1 in the member folder, the rest in numbered subfolders.
C=$R/.ai/teams/engineering/core
mkdir -p "$C" && printf 'account = "auto"\nmodel = "claude-sonnet-5-5"\neffort = "high"\ninstances = 2\n' >"$C/seat.toml"
"$TEAM" -C "$R" up engineering/core >/dev/null
check "a member seat starts by its name" 'grep -q "|$C|--bg -n demo-engineering-core --model claude-sonnet-5-5 --effort high" "$STUB_LOG"'
check "instance 2 starts in core/2" 'grep -q "|$C/2|--bg -n demo-engineering-core-2 " "$STUB_LOG"'

# 4b. One `claude agents --json` per run, not one per seat.
a=$(grep -c "|agents --json$" "$STUB_LOG")
"$TEAM" -C "$R" up >/dev/null
check "up asks claude agents once per login (2), not per seat (3)" '[ $(($(grep -c "|agents --json$" "$STUB_LOG") - a)) = 2 ]'

# 4c. Copies in a seat's folder are stopped, the exact name kept; a busy copy only gets the note.
f=$(grep -l '"demo-lead"' "$TEAM_ACCOUNTS"/*/*/agents.json)
jq --arg c "$LEAD" '. + [{name: "resume handoff.md checkpoint", sessionId: "c0c0c0c1-0", status: "idle", cwd: $c, kind: "bg", pid: 1, startedAt: 1}, {name: "x hold", sessionId: "c0c0c0c2-0", status: "busy", cwd: $c, kind: "bg", pid: 2, startedAt: 1}]' "$f" >"$f.n" && mv "$f.n" "$f"
"$TEAM" -C "$R" up lead >"$T/out" 2>&1
check "an idle copy is stopped, the named seat kept" 'grep -q "|stop c0c0c0c1$" "$STUB_LOG" && ALL | jq -e "any(.name == \"demo-lead\")" >/dev/null'
check "a busy copy is left, with the hand-off note" '! grep -q "|stop c0c0c0c2$" "$STUB_LOG" && [ -f "$LEAD/handoff.ask" ] && grep -q "copy c0c0c0c2 busy" "$T/out"'
jq 'map(select(.sessionId != "c0c0c0c2-0"))' "$f" >"$f.n" && mv "$f.n" "$f" && rm -f "$LEAD/handoff.ask"

# 4d. Two live sessions under the seat's own name (an old fork resumed beside it): the
#     seat is the one with the longer conversation, whatever order the daemon lists them in, and neither is stopped:
#     up names both for the lead to choose. Before, up kept the first listed and stopped the real seat as a copy.
real=$(ALL | jq -r '[.[] | select(.name == "demo-lead")][0].sessionId')
tp=$(find -L "$TEAM_ACCOUNTS"/*/*/projects -name "$real.jsonl" | head -1)
for i in $(seq 1 30); do echo '{"type":"user"}' >>"$tp"; done
echo '{"name":"demo-lead"}' >"$(dirname "$tp")/f0f0f0f0-0.jsonl"
jq --arg c "$LEAD" '[{name: "demo-lead", sessionId: "f0f0f0f0-0", status: "idle", cwd: $c, kind: "bg", pid: 3, startedAt: 2}] + .' "$f" >"$f.n" && mv "$f.n" "$f"
n0=$(wc -l <"$STUB_LOG")
"$TEAM" -C "$R" up lead >"$T/out" 2>&1
check "two sessions under the seat's name: neither is stopped" '! tail -n +$((n0 + 1)) "$STUB_LOG" | grep -q "|stop "'
check "the seat is the longer conversation, and up names both for the lead" 'grep -q "demo-lead running ${real:0:8}" "$T/out" && grep -q "demo-lead: two live sessions under this name: kept ${real:0:8} (31 lines), left f0f0f0f0 (1 lines)" "$T/out"'
check "status shows the longer conversation as the seat" '"$TEAM" -C "$R" status lead | grep -q "demo-lead .*running  *${real:0:8}"'
jq 'map(select(.sessionId != "f0f0f0f0-0"))' "$f" >"$f.n" && mv "$f.n" "$f" && rm "$(dirname "$tp")/f0f0f0f0-0.jsonl"

# 4e. Stopped sessions under a running seat's name leave the list (claude rm; the conversation stays), so one name is one
#     session however often the seat was restarted.
jq --arg c "$LEAD" '. + [{name: "demo-lead", sessionId: "e0e0e0e0-0", cwd: $c, kind: "bg", state: "blocked", startedAt: 1}]' "$f" >"$f.n" && mv "$f.n" "$f"
"$TEAM" -C "$R" up lead >"$T/out" 2>&1
check "up removes a stopped session listed under the running seat's name" '! LISTED | jq -e "any(.sessionId == \"e0e0e0e0-0\")" >/dev/null && grep -q "demo-lead: removed stopped e0e0e0e0 from the list" "$T/out" && ALL | jq -e "any(.name == \"demo-lead\")" >/dev/null'

# 4f. stop: every seat stops as it is, busy or idle, with no hand-over asked; a session that does
#     not stop is killed; it returns only when nothing of the team runs; run again, it changes nothing and exits 0.
#     Conversations are kept: up resumes each seat.
f=$(grep -l '"demo-lead"' "$TEAM_ACCOUNTS"/*/*/agents.json)
jq 'map(if .name == "demo-lead" then .status = "busy" else . end)' "$f" >"$f.n" && mv "$f.n" "$f"
lead_id=$(ALL | jq -r '[.[] | select(.name == "demo-lead")][0].sessionId')
if "$TEAM" -C "$R" stop >"$T/out" 2>&1; then rc=0; else rc=$?; fi
check "stop exits 0 and stops every seat, a busy one too, with no hand-over asked" '[ "$rc" = 0 ] && [ "$(ALL | jq "[.[] | select(.name | startswith(\"demo-\"))] | length")" = 0 ] && grep -q "demo-lead stopped ${lead_id:0:8}" "$T/out" && [ ! -f "$LEAD/handoff.ask" ]'
if "$TEAM" -C "$R" stop >"$T/out" 2>&1; then rc=0; else rc=$?; fi
check "stop run again changes nothing and exits 0" '[ "$rc" = 0 ] && grep -q "demo-lead not running" "$T/out" && ! grep -q " stopped " "$T/out"'
"$TEAM" -C "$R" up --no-attach >"$T/out" 2>&1
check "up after stop resumes the seats' own conversations" 'grep -q "demo-lead resumed ${lead_id:0:8}" "$T/out"'
lead_id=$(ALL | jq -r '[.[] | select(.name == "demo-lead")][0].sessionId')
if STUB_STOP_NOOP=1 TEAM_STOP_WAIT=1 "$TEAM" -C "$R" stop lead >"$T/out" 2>&1; then rc=0; else rc=$?; fi
check "a session that does not stop is killed, and stop still ends with it stopped" '[ "$rc" = 0 ] && grep -q "|kill ${lead_id:0:8}$" "$STUB_LOG" && ! ALL | jq -e "any(.name == \"demo-lead\")" >/dev/null'
"$TEAM" -C "$R" up --no-attach >/dev/null 2>&1

# 5. Scale down stops the extra instance and writes instances.
touch "$C/2/handoff.md"
"$TEAM" -C "$R" scale engineering/core 1 >/dev/null
check "scale 1 stops core-2" '! jq -e "any(.name == \"demo-engineering-core-2\")" <(ALL) >/dev/null && jq -e "any(.name == \"demo-engineering-core\")" <(ALL) >/dev/null'
check "scale writes instances = 1" 'grep -q "^instances = 1$" "$C/seat.toml"'

# 6. Move: stop, resume the same session under the other login, and seat.toml names it.
id=$(jq -r '.[] | select(.name == "demo-lead") | .sessionId' <(ALL))
"$TEAM" -C "$R" move lead login1@example.com >"$T/out" 2>&1 || no "move exits 0: $(cat "$T/out")"
check "move stops it and resumes it under login1" 'grep -q "|stop ${id:0:8}$" "$STUB_LOG" && grep -qE "^$A/login1\|$LEAD\|--bg --resume $id " "$STUB_LOG"'
check "move writes the account" 'grep -q "^account = \"login1@example.com\"$" "$LEAD/seat.toml"'

# 7. A login of another org is refused (work repos only work logins).
if "$TEAM" -C "$R" move lead login9@example.org >/dev/null 2>&1; then no "another org's login is refused"; else ok "another org's login is refused"; fi

# 7b. Every login shows every transcript, so the path names no login: an explicit seat runs where seat.toml
#     says, and a resumed auto seat takes the login with the least use now.
check "status names the seat's login" '"$TEAM" -C "$R" status lead | grep -q "demo-lead .*login1@example.com"'
printf 'login1@example\t10\tx\nlogin2@example\t50\tx\n' >"$TEAM_USAGE"
touch "$C/handoff.md"
"$TEAM" -C "$R" down engineering/core >/dev/null
"$TEAM" -C "$R" up engineering/core >/dev/null
check "an auto seat resumes on the login with the least use" 'tail -1 "$STUB_LOG" | grep -qE "^$A/login1\|$C\|--bg --resume "'

# 7c. Hand-off first: a busy seat is never stopped; an idle one only after a fresh handoff.md,
#     asked for through TEAM_SEND and waited for; --force stops it as it is. The status is claude agents --json's.
setst() { for f in "$TEAM_ACCOUNTS"/*/*/agents.json; do jq --arg n "$1" --arg s "$2" 'map(if .name == $n then .status = $s else . end)' "$f" >"$f.n" && mv "$f.n" "$f"; done; }
running() { jq -e --arg n "$1" 'any(.name == $n)' <(ALL) >/dev/null; }
touch "$LEAD/handoff.md"
setst demo-lead busy
if "$TEAM" -C "$R" down lead >"$T/out" 2>&1; then no "down refuses a busy seat"; else
  check "down leaves a busy seat running, even with a fresh hand-off" 'running demo-lead && grep -q "demo-lead busy: not stopped" "$T/out"'; fi
check "a skipped seat gets a hand-off note in its folder" 'grep -q "write your handoff.md" "$LEAD/handoff.ask"'
if "$TEAM" -C "$R" move lead login2@example.com >"$T/out" 2>&1; then no "move refuses a busy seat"; else
  check "move leaves a busy seat where it is" 'running demo-lead && grep -q "^account = \"login1@example.com\"$" "$LEAD/seat.toml"'; fi
setst demo-lead idle
touch -d '1 hour ago' "$LEAD/handoff.md"
if "$TEAM" -C "$R" down lead >"$T/out" 2>&1; then no "down refuses an idle seat with no fresh hand-off"; else
  check "an idle seat with an old hand-off and no sender stays up" 'running demo-lead && grep -q "no handoff.md from the last" "$T/out"'; fi
printf '#!%s\necho "$1|$2" >>"%s"\n' "$(command -v bash)" "$T/sent" >"$T/bin/send-silent"
printf '#!%s\necho "$1|$2" >>"%s"\ntouch "%s/handoff.md"\n' "$(command -v bash)" "$T/sent" "$LEAD" >"$T/bin/send-answers"
chmod +x "$T/bin/send-silent" "$T/bin/send-answers"
if TEAM_SEND=send-silent TEAM_HANDOFF_WAIT=1 TEAM_POLL=0.2 "$TEAM" -C "$R" down lead >"$T/out" 2>&1; then no "no hand-off in time: not stopped"; else
  check "asked through TEAM_SEND, no hand-off in time: left up" 'running demo-lead && grep -q "^demo-lead|team down: write your handoff.md" "$T/sent" && grep -q "wrote no hand-off in 1s" "$T/out"'; fi
TEAM_SEND=send-answers TEAM_POLL=0.2 "$TEAM" -C "$R" down lead >"$T/out" 2>&1 || no "down after the hand-off exits 0: $(cat "$T/out")"
check "a seat that writes its hand-off when asked is then stopped" '! running demo-lead && grep -q "demo-lead stopped" "$T/out"'
"$TEAM" -C "$R" up lead >/dev/null
setst demo-lead busy
"$TEAM" -C "$R" down --force lead >/dev/null 2>&1 || no "down --force exits 0"
check "--force stops a busy seat" '! running demo-lead'

# 7d. A running seat that lost its name (a resumed seat can show another title) is still
#     found by its folder, and up leaves it alone instead of starting or resuming a second one.
for f in "$TEAM_ACCOUNTS"/*/*/agents.json; do jq 'map(if .name == "demo-engineering-core" then .name = "resume handoff.md checkpoint" else . end)' "$f" >"$f.n" && mv "$f.n" "$f"; done
n=$(starts)
"$TEAM" -C "$R" up engineering/core >"$T/out" 2>&1
check "up leaves a renamed running seat alone (found by its folder)" '[ "$(starts)" = "$n" ] && grep -q "demo-engineering-core running" "$T/out"'

# 8. Auto with no login under the room line refuses to start a new seat.
printf 'login1@example\t90\tx\nlogin2@example\t96\tx\n' >"$TEAM_USAGE"
mkdir -p "$R/.ai/teams/release/engineer" && printf 'account = "auto"\nmodel = "m"\neffort = "e"\ninstances = 1\n' >"$R/.ai/teams/release/engineer/seat.toml"
n=$(starts)
if "$TEAM" -C "$R" up release/engineer >"$T/out" 2>&1; then no "auto with no room refuses"; else
  check "auto with no room refuses" '[ "$(starts)" = "$n" ] && grep -q "no example.com login with room" "$T/out"'; fi

# 8b. Auto refuses an accounts file older than TEAM_USAGE_MAX_AGE (6h) or missing, naming it.
printf 'login1@example\t10\tx\n' >"$TEAM_USAGE" && touch -d '2 days ago' "$TEAM_USAGE"
n=$(starts)
if "$TEAM" -C "$R" up release/engineer >"$T/out" 2>&1; then no "auto refuses a stale accounts file"; else
  check "auto refuses a stale accounts file" '[ "$(starts)" = "$n" ] && grep -q "$TEAM_USAGE: it is 48h old" "$T/out"'; fi
rm "$TEAM_USAGE"
if "$TEAM" -C "$R" up release/engineer >"$T/out" 2>&1; then no "auto refuses with no accounts file"; else
  check "auto refuses with no accounts file" '[ "$(starts)" = "$n" ] && grep -q "auto needs $TEAM_USAGE" "$T/out"'; fi

# 8c. Attach refuses a seat that isn't running.
if "$TEAM" -C "$R" attach release/engineer >"$T/out" 2>&1; then no "attach refuses a stopped seat"; else
  check "attach refuses a stopped seat" 'grep -q "demo-release-engineer is not running" "$T/out"'; fi

# 10. Login setup, every run, idempotent, nothing left to do by hand.
linked() { local l n; for l in login1 login2; do for n in sessions settings.json CLAUDE.md; do [ "$(readlink "$A/$l/$n")" = "$HOME/.claude/$n" ] || return 1; done; done; }
check "setup links sessions, settings.json and CLAUDE.md to ~/.claude's" linked
check "a real sessions folder is archived, never deleted" '[ -f "$HOME/.claude/archive/accounts/example.com/login2/sessions/x" ]'
check "setup trusts the repo and seat folders and keeps other keys" 'jq -e --arg r "$R" --arg l "$LEAD" --arg c "$C/2" ".projects[\$r].hasTrustDialogAccepted and .projects[\$l].hasTrustDialogAccepted and .projects[\$c].hasTrustDialogAccepted and .keep == 1" "$A/login2/.claude.json" >/dev/null'
snap() { find "$A" -maxdepth 2 -printf '%p %l\n' | sort; cat "$A"/*/.claude.json; }
before=$(snap)
"$TEAM" -C "$R" status >/dev/null && "$TEAM" -C "$R" up lead >"$T/out" 2>&1
check "a second run changes nothing (idempotent)" '[ "$(snap)" = "$before" ] && ! grep -q "set up" "$T/out"'
rm "$A/login1/CLAUDE.md"
if CLAUDECODE=1 "$TEAM" -C "$R" up lead >"$T/out" 2>&1; then no "inside a Claude session, setup refuses"; else
  check "inside a Claude session, setup refuses, names the login, changes nothing" 'grep -q "login1@example.com needs setup" "$T/out" && [ ! -e "$A/login1/CLAUDE.md" ]'; fi
"$TEAM" -C "$R" up lead >/dev/null 2>&1 && check "outside a session the next run sets it up" linked
mv "$A/login1/projects" "$T/p1" && mkdir "$A/login1/projects"
if "$TEAM" -C "$R" up lead >"$T/out" 2>&1; then no "a login without the projects bind mount is refused"; else
  check "a login without the projects bind mount is refused" 'grep -q "login1@example.com: its projects/ is not" "$T/out"'; fi
rmdir "$A/login1/projects" && mv "$T/p1" "$A/login1/projects"

# 11. up attaches to the lead at a terminal (TEAM_TTY stands in for one); --no-attach and no terminal don't.
a=$(grep -c "|attach [0-9a-f]\{8\}$" "$STUB_LOG" || true)
TEAM_TTY=1 "$TEAM" -C "$R" up --no-attach lead >/dev/null 2>&1
"$TEAM" -C "$R" up lead >/dev/null 2>&1
check "no terminal, or --no-attach: no attach" '[ "$(grep -c "|attach [0-9a-f]\{8\}$" "$STUB_LOG")" = "$a" ]'
a=$(grep -c "|attach [0-9a-f]\{8\}$" "$STUB_LOG" || true)
TEAM_TTY=1 "$TEAM" -C "$R" up lead >/dev/null 2>&1
check "up at a terminal ends attached to the lead" '[ "$(grep -c "|attach [0-9a-f]\{8\}$" "$STUB_LOG")" = $((a + 1)) ]'

# 12. The trust check reads .claude.json as a file: a real login's is ~177 KB, past the 128 KiB one-argument
#     limit, and passing it as an argument failed every check, so every run "set up" and restarted idle seats.
head -c 200000 /dev/zero | tr "\0" x | jq -Rs --slurpfile o "$A/login1/.claude.json" "\$o[0] + {pad: .}" >"$T/big" && mv "$T/big" "$A/login1/.claude.json"
"$TEAM" -C "$R" up lead >"$T/out" 2>&1 || no "up with a big .claude.json exits 0: $(cat "$T/out")"
check "a .claude.json over 128 KiB that is already set up is not set up again" '! grep -q "set up" "$T/out" && ! grep -q "Argument list too long" "$T/out"'

# 13. Each seat's settings are placed by up: .claude/settings.json from the seat's settings.draft.json (its _why
#     dropped, "attribution": false written as the object form) plus the protocol hook on SendMessage, when the
#     repo has .ai/teams/protocol. A running idle seat whose settings changed is restarted so it loads them.
export TEAM_HOOK_BIN=/opt/team
mkdir -p "$R/.ai/teams/protocol" "$LEAD/.claude"
printf 'package protocol\n#Event: {schema: 1, topic: =~"^chat/.+", event: "text" | "ask" | "answer", at?: string, data: {...}}\n' >"$R/.ai/teams/protocol/chat.cue"
printf 'package protocol\n#Source: {key: string & !="", pages: string & !=""} | {path: string & !="", sha256: =~"^[0-9a-f]{12,64}$"}\n#Event: {schema: 1, topic: =~"^issue/.+", event: "step" | "design", at?: string, data: {...}\n if event == "design" {data: {sources: [#Source, ...#Source], ours: [...string], ...}}}\n' >"$R/.ai/teams/protocol/issue.cue"
echo '{"_why":"draft","permissions":{"deny":["Bash(git commit *)"]},"attribution":false}' >"$LEAD/.claude/settings.draft.json"
id=$(jq -r '.[] | select(.name == "demo-lead") | .sessionId' <(ALL))
"$TEAM" -C "$R" up lead >"$T/out" 2>&1 || no "up placing settings exits 0: $(cat "$T/out")"
S=$LEAD/.claude/settings.json
check "settings.json is placed from the draft, its _why dropped" '[ -f "$S" ] && jq -e "(has(\"_why\") | not) and .permissions.deny == [\"Bash(git commit *)\"]" "$S" >/dev/null'
check "attribution false is written as the object form" 'jq -e ".attribution == {commit: \"\", pr: \"\"}" "$S" >/dev/null'
check "the protocol hook is on SendMessage" 'jq -e ".hooks.PreToolUse == [{matcher: \"SendMessage\", hooks: [{type: \"command\", command: \"/opt/team message-check --hook\", timeout: 30}]}]" "$S" >/dev/null'
check "the running idle seat is restarted to load them" 'grep -q "|stop ${id:0:8}$" "$STUB_LOG" && grep -q "demo-lead restarted" "$T/out"'
before=$(cat "$S" 2>/dev/null || true)
n=$(starts)
"$TEAM" -C "$R" up lead >"$T/out" 2>&1
check "a second up changes nothing and restarts nothing" '[ "$(cat "$S")" = "$before" ] && [ "$(starts)" = "$n" ]'
echo '{"permissions":{"deny":[]}}' >"$LEAD/.claude/settings.draft.json"
if CLAUDECODE=1 "$TEAM" -C "$R" up lead >"$T/out" 2>&1; then no "inside a Claude session, placing settings refuses"; else
  check "inside a Claude session, a settings change is refused, named, not written" '[ "$(cat "$S")" = "$before" ] && grep -q "demo-lead needs its settings placed" "$T/out"'; fi
setst demo-lead busy
"$TEAM" -C "$R" up lead >"$T/out" 2>&1
check "a busy seat gets its new settings but is not restarted" 'grep -q "demo-lead busy on" "$T/out"'
check "a replaced settings.json is archived first" 'ls "$HOME/.claude/archive/teams/demo/lead/" | grep -q "^settings.json."'
setst demo-lead idle
"$TEAM" -C "$R" up lead >"$T/out" 2>&1
check "a later run restarts it once idle (its settings are newer than its start)" 'grep -q "demo-lead restarted" "$T/out"'
"$TEAM" -C "$R" up lead >"$T/out" 2>&1
check "and the run after that leaves it alone" 'grep -q "demo-lead running" "$T/out"'
# A session still running after claude stop is not resumed: a resume then would start a copy.
echo '{"permissions":{"deny":["x"]}}' >"$LEAD/.claude/settings.draft.json"
n=$(starts)
if STUB_STOP_NOOP=1 TEAM_STOP_WAIT=1 TEAM_POLL=0.2 "$TEAM" -C "$R" up lead >"$T/out" 2>&1; then no "a session that won't stop is not resumed"; else
  check "a session that won't stop is not resumed, and no copy starts" '[ "$(starts)" = "$n" ] && grep -q "still runs 1s after claude stop" "$T/out"'; fi
"$TEAM" -C "$R" up lead >/dev/null 2>&1

# 14. The protocol check: a message carries its events as JSON lines in its
#     last paragraph before the From:/To: trailers, each valid against protocol/<subject>.cue; every refusal
#     says why and the shape, and is logged in .ai/teams/protocol-log.tsv.
good='lead: the board is current

Nothing moved since 20:46Z.

{"schema":1,"topic":"chat/board","event":"answer","data":{}}

From: seat=demo-lead
To: seat=head'
msg() { printf '%s' "$1" | "$TEAM" -C "$R" message-check >"$T/out" 2>&1; }
refused() { if msg "$2"; then no "$1"; else check "$1" "grep -q \"$3\" \"\$T/out\" && grep -q 'From: seat=' \"\$T/out\""; fi; }
LOG=$R/.ai/teams/protocol-log.tsv
rm -f "$LOG"
check "a conforming message passes" 'msg "$good"'
refused "no event line: refused" "${good/\{*\}/plain words}" "no event line"
refused "a malformed event line: refused" "${good/\"data\":\{\}\}/\"data\":}" "not a JSON event"
refused "an unknown subject: refused" "${good/chat\/board/weather\/today}" "unknown subject weather"
refused "a verb its .cue does not allow: refused" "${good/\"answer\"/\"answered\"}" "chat/board answered"
refused "a message missing its trailers: refused" "${good%%From:*}" "From: and To: trailers"
refused "an event line outside the last paragraph: refused" "${good/Nothing moved/\{\"schema\":1,\"topic\":\"chat\/x\",\"event\":\"text\",\"data\":\{\}\}}" "outside the last paragraph"
refused "a design with no sources: refused" "${good/\{\"schema\":1,\"topic\":\"chat\/board\",\"event\":\"answer\",\"data\":\{\}\}/\{\"schema\":1,\"topic\":\"issue\/7\",\"event\":\"design\",\"data\":\{\}\}}" "issue/7 design"
check "a design with its sources passes" 'msg "${good/\{\"schema\":1,\"topic\":\"chat\/board\",\"event\":\"answer\",\"data\":\{\}\}/\{\"schema\":1,\"topic\":\"issue\/7\",\"event\":\"design\",\"data\":\{\"sources\":[\{\"key\":\"groves2013\",\"pages\":\"12-14\"\}],\"ours\":[]\}\}}"'
check "each refusal is one line in protocol-log.tsv" '[ "$(wc -l <"$LOG")" = 7 ]'
printf 'app: the page lists open issues\n\nWhy, in prose.\n\n{"schema":1,"topic":"issue/7","event":"step","data":{}}\n\nIssue-Stage: rca\n# a git comment line\n' >"$T/commit"
check "a commit message with prose, events and trailers passes" '"$TEAM" -C "$R" message-check --commit "$T/commit" >/dev/null 2>&1'
sed -i 's/"step"/"stepped"/' "$T/commit"
if "$TEAM" -C "$R" message-check --commit "$T/commit" >"$T/out" 2>&1; then no "a commit with a bad event line is refused"; else
  check "a commit with a bad event line is refused, logged as commit" 'tail -1 "$LOG" | grep -q "	commit	"'; fi
# a commit cites its issue as an event line; prose alone, or events with no issue/ topic, are refused.
printf 'app: prose only\n\nWhy, in prose.\n' >"$T/commit"
if "$TEAM" -C "$R" message-check --commit "$T/commit" >"$T/out" 2>&1; then no "a commit with no event line is refused"; else check "a commit with no event line is refused" 'grep -q "cites its issue" "$T/out"'; fi
printf 'app: a row only\n\nWhy.\n\n{"schema":1,"topic":"row/X","event":"text","data":{}}\n' >"$T/commit"
if "$TEAM" -C "$R" message-check --commit "$T/commit" >"$T/out" 2>&1; then no "a commit with no issue event is refused"; else check "a commit with no issue event is refused" 'grep -q "cites its issue" "$T/out"'; fi
hook() { jq -n --arg c "$LEAD" --arg m "$1" '{cwd: $c, tool_name: "SendMessage", tool_input: {to: "head", message: $m}}' | "$TEAM" message-check --hook >"$T/out" 2>&1; }
check "the hook passes a conforming message" 'hook "$good"'
if hook "${good/From: seat=demo-lead/From: seat=demo-product-manager}"; then no "the hook refuses a From naming another seat"; else check "the hook refuses a From naming another seat" 'grep -q "From: names another seat: this session is demo-lead" "$T/out"'; fi
if hook "plain words"; then no "the hook refuses plain words"; else check "the hook refuses plain words with exit 2" '[ $? = 2 ] || true; grep -q "no event line" "$T/out"'; fi
check "the hook lets a structured protocol reply through" 'jq -n --arg c "$LEAD" "{cwd: \$c, tool_name: \"SendMessage\", tool_input: {to: \"x\", message: {type: \"shutdown_response\", request_id: \"r\", approve: true}}}" | "$TEAM" message-check --hook >/dev/null 2>&1'

# 15. a message to the session's own subagent, addressed by its agent id, is no seat message and passes;
#     a message to a seat by name is still checked.
hookto() { jq -n --arg c "$LEAD" --arg t "$1" --arg m "$2" '{cwd: $c, tool_name: "SendMessage", tool_input: {to: $t, message: $m}}' | "$TEAM" message-check --hook >"$T/out" 2>&1; }
check "a message to one's own subagent by agent id passes" 'hookto ae9e43324eb36ff52 "keep going on the second page"'
if hookto demo-engineering-core "plain words"; then no "a message to a seat by name is still checked"; else check "a message to a seat by name is still checked" 'grep -q "no event line" "$T/out"'; fi

# 15b. The sender is the folder the session started in, not where its shell stands now: a seat that
#      cd'd to the repo root must not pass with another seat's From.
printf '{"type":"summary"}\n{"cwd":"%s","type":"user"}\n{"cwd":"%s","type":"user"}\n' "$LEAD" "$R" >"$T/transcript.jsonl"
hookat() { jq -n --arg c "$R" --arg tp "$T/transcript.jsonl" --arg m "$1" '{cwd: $c, transcript_path: $tp, tool_name: "SendMessage", tool_input: {to: "head", message: $m}}' | "$TEAM" message-check --hook >"$T/out" 2>&1; }
if hookat "${good/From: seat=demo-lead/From: seat=demo-product-manager}"; then no "a seat whose shell moved still can't sign as another seat"; else
  check "a seat whose shell moved still can't sign as another seat" 'grep -q "this session is demo-lead" "$T/out"'; fi
check "the same seat, its own From, passes after its shell moved" 'hookat "$good"'
# A real transcript is long: reading its first cwd must not die of a closed pipe (exit 141 would let
# a wrong From through). Exit 2 is the only refusal Claude Code honours.
pad=$(printf '%*s' 4000 '' | tr ' ' x)
{ printf '{"type":"summary"}\n'; for i in $(seq 1 400); do printf '{"cwd":"%s","type":"user","pad":"%s"}\n' "$LEAD" "$pad"; done; } >"$T/transcript.jsonl"
if hookat "${good/From: seat=demo-lead/From: seat=demo-product-manager}"; then rc=0; else rc=$?; fi
check "with a long transcript, a wrong From is refused with exit 2, not a crash" '[ "$rc" = 2 ] && grep -q "this session is demo-lead" "$T/out"'

# 15e. The packaged team brings its own cue: with cue absent from the caller's PATH, a message is still checked.
printf '{"type":"summary"}\n{"cwd":"%s","type":"user"}\n' "$LEAD" >"$T/transcript.jsonl"
mkdir -p "$T/nocue"
IFS=: read -ra pdirs <<<"$PATH"
for pd in "${pdirs[@]}"; do for x in "$pd"/*; do
  b=${x##*/}
  [ -x "$x" ] && [ "$b" != cue ] && [ ! -e "$T/nocue/$b" ] && ln -s "$x" "$T/nocue/$b"
done; done
if PATH=$T/nocue hookat "$good"; then ok "with cue absent from the caller's PATH, the packaged team still checks the message"; else
  no "with cue absent from the caller's PATH, the packaged team still checks the message: $(cat "$T/out")"; fi

# 15c. A send-time stamp in the subject line, "(HH:MMZ)", comes from the clock: one more than 2 minutes off the host
#      clock is refused.
now=$(date -u +%H:%MZ)
off=$(date -u -d '-10 min' +%H:%MZ)
check "a subject stamped with the clock passes" 'hook "${good/lead: the board is current/lead: the board is current ($now)}"'
if hook "${good/lead: the board is current/lead: the board is current ($off)}"; then no "a stamp 10 minutes off is refused"; else
  check "a stamp 10 minutes off is refused, naming the clock" 'grep -q "minutes off the host clock" "$T/out"'; fi
check "a subject with no stamp passes" 'hook "$good"'

# 15d. The To trailer names the session the message goes to.
#      A uds: address is not a seat name, so it is not compared.
if hookto demo-engineering-core "$good"; then no "a To naming another seat than the recipient is refused"; else
  check "a To naming another seat than the recipient is refused" 'grep -q "To: names head, but the message goes to demo-engineering-core" "$T/out"'; fi
check "a message to a uds: address is not compared" 'hookto "uds:/run/user/1000/cc-socks/1.sock" "$good"'

# 16. An accepted message's events go to .ai/teams/events.jsonl, one line each, {at, from, to, event}; a refused message writes nothing there.
EV=$R/.ai/teams/events.jsonl
rm -f "$EV"
hook "$good" || no "the hook passes the conforming message again"
check "an accepted message appends its event with at, from and to" '[ "$(wc -l <"$EV")" = 1 ] && jq -e "select(.from == \"demo-lead\" and .to == \"head\" and .event.topic == \"chat/board\" and (.at | test(\"^[0-9-]+T[0-9:]+Z$\")))" "$EV" >/dev/null'
hook "plain words" || true
check "a refused message appends nothing" '[ "$(wc -l <"$EV")" = 1 ]'

# 17. restart: an idle
#     seat is stopped and resumed by id under its name; a busy one only with --force; one waiting on a permission
#     prompt never (the prompt is its owner's: team attach).
"$TEAM" -C "$R" up --no-attach lead >/dev/null 2>&1
id=$(ALL | jq -r '.[] | select(.name == "demo-lead") | .sessionId')
"$TEAM" -C "$R" restart lead >"$T/out" 2>&1 || no "restart of an idle seat exits 0: $(cat "$T/out")"
check "restart stops an idle seat and resumes the same session under its name" 'grep -q "|stop ${id:0:8}$" "$STUB_LOG" && tail -1 "$STUB_LOG" | grep -q -- "--resume $id /rename demo-lead$" && grep -q "demo-lead restarted ${id:0:8}" "$T/out"'
setst demo-lead busy
if "$TEAM" -C "$R" restart lead >"$T/out" 2>&1; then no "restart leaves a busy seat"; else
  check "restart leaves a busy seat, saying --force restarts it" 'running demo-lead && grep -q "demo-lead busy: not restarted" "$T/out"'; fi
n=$(grep -c "|stop " "$STUB_LOG")
"$TEAM" -C "$R" restart --force lead >"$T/out" 2>&1 || no "restart --force exits 0: $(cat "$T/out")"
check "restart --force restarts a busy seat" '[ "$(grep -c "|stop " "$STUB_LOG")" = $((n + 1)) ] && running demo-lead'
setst demo-lead waiting
n=$(grep -c "|stop " "$STUB_LOG")
if "$TEAM" -C "$R" restart --force lead >"$T/out" 2>&1; then no "restart never forces a seat waiting on a prompt"; else
  check "a seat waiting on a prompt is not restarted, even with --force" '[ "$(grep -c "|stop " "$STUB_LOG")" = "$n" ] && grep -q "demo-lead waits on a prompt" "$T/out"'; fi
setst demo-lead idle
"$TEAM" -C "$R" restart engineering >"$T/out" 2>&1 || no "restart <team> exits 0: $(cat "$T/out")"
check "restart <team> restarts each of its seats" 'grep -q "demo-engineering-core restarted" "$T/out"'

# 17b. restart --fresh: an idle seat with a fresh handoff.md is stopped and started as a NEW session from its brief and
#      hand-over (no --resume), for a seat whose conversation has grown huge. No fresh hand-over,
#      or not idle: refused, the seat left as it was.
setst demo-lead idle
touch -d '1 hour ago' "$LEAD/handoff.md"
n=$(grep -c "|stop " "$STUB_LOG")
if "$TEAM" -C "$R" restart --fresh lead >"$T/out" 2>&1; then no "restart --fresh refuses without a fresh handoff.md"; else
  check "restart --fresh refuses without a fresh handoff.md, the seat untouched" '[ "$(grep -c "|stop " "$STUB_LOG")" = "$n" ] && running demo-lead && grep -q "no handoff.md from the last" "$T/out"'; fi
touch "$LEAD/handoff.md"
setst demo-lead busy
if "$TEAM" -C "$R" restart --fresh lead >"$T/out" 2>&1; then no "restart --fresh refuses a busy seat"; else
  check "restart --fresh refuses a busy seat" '[ "$(grep -c "|stop " "$STUB_LOG")" = "$n" ] && grep -q "demo-lead busy: not restarted fresh" "$T/out"'; fi
setst demo-lead idle
old=$(ALL | jq -r '.[] | select(.name == "demo-lead") | .sessionId')
"$TEAM" -C "$R" restart --fresh lead >"$T/out" 2>&1 || no "restart --fresh exits 0: $(cat "$T/out")"
new=$(ALL | jq -r '.[] | select(.name == "demo-lead") | .sessionId')
check "restart --fresh stops the old session and starts a new one under the name, no resume" 'grep -q "|stop ${old:0:8}$" "$STUB_LOG" && tail -1 "$STUB_LOG" | grep -q -- "--bg -n demo-lead --model" && ! tail -1 "$STUB_LOG" | grep -q -- "--resume" && [ -n "$new" ] && [ "$new" != "$old" ] && grep -q "demo-lead restarted fresh" "$T/out"'
check "a later up resumes the new session, not the old one" '"$TEAM" -C "$R" up --no-attach lead >"$T/out" 2>&1; grep -q "demo-lead running ${new:0:8}" "$T/out"'
check "restart --fresh takes the old session off the list (its transcript stays)" '! LISTED | jq -e --arg o "$old" "any(.sessionId == \$o)" >/dev/null && [ -n "$(find -L "$TEAM_ACCOUNTS"/*/*/projects -name "$old.jsonl" | head -1)" ]'

# 18. when the repo has .ai/teams/protocol/hooks/seat-state.settings.json, its hooks are merged into every
#     seat's settings (its _why dropped), once: placing again adds no second copy, and other hooks stay.
mkdir -p "$R/.ai/teams/protocol/hooks"
jq -n '{_why: "w", hooks: {Stop: [{hooks: [{type: "command", command: "x/protocol/hooks/seat-state", timeout: 10}]}], PostToolUse: [{matcher: "*", hooks: [{type: "command", command: "x/protocol/hooks/seat-state", timeout: 10}]}]}}' >"$R/.ai/teams/protocol/hooks/seat-state.settings.json"
"$TEAM" -C "$R" up --no-attach lead >"$T/out" 2>&1 || no "up with the seat-state snippet exits 0: $(cat "$T/out")"
S=$LEAD/.claude/settings.json
check "the seat-state hooks are in the seat's settings, with the protocol hook kept" 'jq -e "(.hooks.Stop | length) == 1 and (.hooks.PostToolUse[0].hooks[0].command | test(\"seat-state\")) and any(.hooks.PreToolUse[]; .matcher == \"SendMessage\")" "$S" >/dev/null'
check "no _why from the snippet reaches the settings" '! jq -e "has(\"_why\")" "$S" >/dev/null'
"$TEAM" -C "$R" up --no-attach lead >"$T/out" 2>&1 || true
check "placing again adds no second copy" 'jq -e "(.hooks.Stop | length) == 1 and (.hooks.PostToolUse | length) == 1" "$S" >/dev/null'
# 18b. Every *.settings.json in protocol/hooks is merged the same way.
jq -n '{hooks: {PreToolUse: [{matcher: "Edit|Write", hooks: [{type: "command", command: "x/scripts/slot-write-guard", timeout: 10}]}]}}' >"$R/.ai/teams/protocol/hooks/slot-write-guard.settings.json"
"$TEAM" -C "$R" up --no-attach lead >"$T/out" 2>&1 || no "up with two snippets exits 0: $(cat "$T/out")"
"$TEAM" -C "$R" up --no-attach lead >"$T/out" 2>&1 || true
check "a second snippet is merged once, beside the protocol hook and seat-state" 'jq -e "([.hooks.PreToolUse[] | select(.matcher == \"Edit|Write\")] | length) == 1 and any(.hooks.PreToolUse[]; .matcher == \"SendMessage\") and (.hooks.Stop | length) == 1" "$S" >/dev/null'

# 9. No lead template: bootstrap refuses and writes nothing.
R2=$TEAM_CODE/logger/demo2
mkdir -p "$R2" && git -C "$R2" init -q
if TEAM_TEMPLATE=$T/none "$TEAM" -C "$R2" up >"$T/out" 2>&1; then no "no template: bootstrap refuses"; else
  check "no template: bootstrap refuses and writes nothing" '[ ! -e "$R2/.ai" ] && grep -q "no lead template" "$T/out"'; fi

# 19. A repo's org maps to its login domain from TEAM_ORGS, else from the orgs file, else team stops naming both.
"$TEAM" -C "$R" status >"$T/out" 2>&1 || true
check "the orgs file maps the org to its domain" 'grep -q "@example.com" "$T/out"'
TEAM_ORGS="other=x.example" "$TEAM" -C "$R" status >"$T/out" 2>&1 || true
check "TEAM_ORGS is read before the orgs file" 'grep -q "org .logger. is not in TEAM_ORGS" "$T/out"'
TEAM_ORGS_FILE=$T/none "$TEAM" -C "$R" status >"$T/out" 2>&1 || true
check "with neither, team stops naming both" 'grep -q "set TEAM_ORGS or write $T/none" "$T/out"'

# 20. With a devenv.nix, a seat starts or restarts only inside the repo's devenv; status, attach and stop run anywhere.
printf 'login1@example\t10\tx\nlogin2@example\t10\tx\n' >"$TEAM_USAGE"
touch "$R/devenv.nix"
if DEVENV_ROOT='' "$TEAM" -C "$R" up --no-attach >"$T/out" 2>&1; then no "up outside the devenv is refused"; else
  check "up outside the devenv is refused, naming devenv shell" 'grep -qF "devenv shell -- team" "$T/out"'; fi
if DEVENV_ROOT=$T "$TEAM" -C "$R" restart lead >"$T/out" 2>&1; then no "restart outside the devenv is refused"; else
  check "restart outside the devenv is refused, naming devenv shell" 'grep -qE "devenv shell -- team .*restart lead" "$T/out"'; fi
if DEVENV_ROOT=$R "$TEAM" -C "$R" up --no-attach >"$T/out" 2>&1; then ok "up inside the devenv works"; else no "up inside the devenv works: $(cat "$T/out")"; fi
if DEVENV_ROOT='' "$TEAM" -C "$R" status >"$T/out" 2>&1; then ok "status works outside the devenv"; else no "status outside: $(cat "$T/out")"; fi
if DEVENV_ROOT='' "$TEAM" -C "$R" attach lead >"$T/out" 2>&1; then ok "attach works outside the devenv"; else no "attach outside: $(cat "$T/out")"; fi
if DEVENV_ROOT='' "$TEAM" -C "$R" stop >"$T/out" 2>&1; then ok "stop works outside the devenv"; else no "stop outside: $(cat "$T/out")"; fi
rm "$R/devenv.nix"

exit $fail
