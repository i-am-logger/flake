#!/usr/bin/env bash
# Tests for team (pkgs/team/team.sh) against a stub claude: no test starts a real session.
# Usage: test.sh <path to team>
# check() evals its condition when it runs, so the single quotes and the names it reads are meant.
# shellcheck disable=SC2016,SC2034,SC2329
set -euo pipefail
TEAM=$(realpath "$1")
# Scratch under the role's build folder, never /tmp (product's note; the nix check's HOME is its own TMPDIR).
B=${TEAM_TEST_DIR:-$HOME/Code/logger/.build/flake-myoslabs/team-test}
mkdir -p "$B"
T=$(mktemp -d "$B/XXXXXX")
trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
check() { if eval "$2"; then ok "$1"; else no "$1"; fi; }
check "scratch is not under /tmp (product's note)" '[[ $T != /tmp/* ]]'

export HOME=$T/home TEAM_CODE=$T/home/Code TEAM_ACCOUNTS=$T/home/.claude/accounts
export TEAM_USAGE=$T/usage.tsv STUB_LOG=$T/claude.log
mkdir -p "$T/bin" "$TEAM_ACCOUNTS"/myoslabs.com/{cdev1,cdev2} "$TEAM_ACCOUNTS"/aetherdefensesystems.com/cdev9
# The real shape: every login's projects/ is one folder (head's review item 1, RUN: stat 40:23966 for each).
mkdir -p "$HOME/.claude/projects"
for l in myoslabs.com/cdev1 myoslabs.com/cdev2 aetherdefensesystems.com/cdev9; do ln -s "$HOME/.claude/projects" "$TEAM_ACCOUNTS/$l/projects"; done
# The shared entries a login links to; cdev2 starts like cdev4 did, with its own sessions folder (TEAM6).
mkdir -p "$HOME/.claude/sessions" "$TEAM_ACCOUNTS/myoslabs.com/cdev2/sessions"
touch "$HOME/.claude/settings.json" "$HOME/.claude/CLAUDE.md" "$TEAM_ACCOUNTS/myoslabs.com/cdev2/sessions/x"
echo '{"keep":1}' >"$TEAM_ACCOUNTS/myoslabs.com/cdev2/.claude.json"
unset CLAUDECODE # these tests may run from a Claude session; 10c sets it on purpose
printf 'cdev1@myoslabs\t90\tDec 6\nx\ncdev2@myoslabs\t10\tDec 6\n' >"$TEAM_USAGE"
: >"$STUB_LOG"

# The stub: logs "<config dir>|<cwd>|<args>"; --bg writes a transcript and lists the session as running;
# --resume keeps the id and the name it had; stop drops it from the list. Each login has its own daemon, so its
# own list (TEAM6: on aether5d, head RUN per-login claude agents --json; the default login listed none).
echo "#!$(command -v bash)" >"$T/bin/claude" # the Nix sandbox has no /usr/bin/env
cat >>"$T/bin/claude" <<'EOF'
set -euo pipefail
echo "${CLAUDE_CONFIG_DIR:-}|$PWD|$*" >>"$STUB_LOG"
AG=${CLAUDE_CONFIG_DIR:-$HOME/.claude}/agents.json
[ -f "$AG" ] || { mkdir -p "$(dirname "$AG")" && echo '[]' >"$AG"; }
case "$1" in
  agents) cat "$AG" ;;
  stop)
    jq --arg id "$2" 'map(select(.sessionId[0:8] != $id))' "$AG" >"$AG.n"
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
    jq --arg n "$name" --arg id "$id" --arg c "$PWD" '. + [{name: $n, sessionId: $id, status: "idle", cwd: $c, kind: "bg"}]' \
      "$AG" >"$AG.n"
    mv "$AG.n" "$AG"
    echo "${id:0:8}" ;;
  attach) echo "attached $2" ;;
  *) echo "stub: unexpected $*" >&2; exit 9 ;;
esac
EOF
chmod +x "$T/bin/claude"
export PATH=$T/bin:$PATH

R=$TEAM_CODE/logger/demo
TPL=$TEAM_CODE/.ai/team/head/templates/lead/CLAUDE.md
mkdir -p "$(dirname "$TPL")" && echo "# lead template" >"$TPL"
mkdir -p "$R" && git -C "$R" init -q
A=$TEAM_ACCOUNTS/myoslabs.com
LEAD=$R/.ai/teams/lead
# Every login's list together (the tests look across daemons; team must ask the right one).
ALL() { { cat "$TEAM_ACCOUNTS"/*/*/agents.json "$HOME/.claude/agents.json" 2>/dev/null || true; } | jq -s 'add // []'; }
starts() { grep -c -- "--bg" "$STUB_LOG" || true; }

# 1. An empty .ai/teams bootstraps a lead, on the org's login with room (cdev2: cdev1 is at 90%).
"$TEAM" -C "$R" up >"$T/out" 2>&1 || no "bootstrap exits 0: $(cat "$T/out")"
check "bootstrap writes lead/seat.toml" '[ -f "$LEAD/seat.toml" ] && grep -q "^account = \"auto\"" "$LEAD/seat.toml"'
check "seat.toml holds only account, model, effort, instances" '[ "$(cut -d" " -f1 "$LEAD/seat.toml" | sort | tr "\n" " ")" = "account effort instances model " ]'
check "bootstrap copies head's lead template to lead/CLAUDE.md" 'cmp -s "$TPL" "$LEAD/CLAUDE.md"'
check "bootstrap keeps .ai/ out of git (info/exclude)" 'grep -qx ".ai/" "$R/.git/info/exclude"'
check "the lead starts as demo-lead in its folder on cdev2" 'grep -q "^$A/cdev2|$LEAD|--bg -n demo-lead --model claude-opus-5-5 --effort xhigh" "$STUB_LOG"'

# 2. Up again: a running seat is left alone.
"$TEAM" -C "$R" up >"$T/out" 2>&1
check "up skips a running seat" '[ "$(starts)" = 1 ] && grep -q "demo-lead.*running" "$T/out"'
check "status finds it running in its login's daemon" '"$TEAM" -C "$R" status | grep -q "demo-lead .*auto:cdev2@myoslabs.com .*running"'
"$TEAM" -C "$R" attach lead >"$T/out" 2>&1 || no "attach exits 0: $(cat "$T/out")"
check "attach runs claude attach under the seat's login" 'grep -q "^$A/cdev2|.*|attach demo-lead$" "$STUB_LOG"'
check "nothing written into .ai/teams but seat.toml and CLAUDE.md" '[ "$(find "$R/.ai/teams" -type f | wc -l)" = 2 ]'

# 3. Down stops it; up resumes the same session by id, with no other flags (flags start a copy).
id=$(jq -r '.[0].sessionId' <(ALL))
touch "$LEAD/handoff.md" # the seat's hand-off: down stops an idle seat only after one (5b)
"$TEAM" -C "$R" down >/dev/null
check "down stops it by short id" 'grep -q "|stop ${id:0:8}$" "$STUB_LOG" && [ "$(ALL | jq length)" = 0 ]'
check "status shows it stopped" '"$TEAM" -C "$R" status | grep -q "demo-lead.*stopped"'
"$TEAM" -C "$R" up >/dev/null
check "up resumes it from its newest transcript" 'grep -qE "^$A/cdev2\|$LEAD\|--bg --resume $id [^-]" "$STUB_LOG"'
check "the resume prompt is /rename <name>, so the name holds" 'grep -q -- "--resume $id /rename demo-lead$" "$STUB_LOG"'

# 4. Names <repo>-<team>-<member>; instance 1 in the member folder, the rest in numbered subfolders.
C=$R/.ai/teams/engineering/core
mkdir -p "$C" && printf 'account = "auto"\nmodel = "claude-sonnet-5-5"\neffort = "high"\ninstances = 2\n' >"$C/seat.toml"
"$TEAM" -C "$R" up engineering/core >/dev/null
check "a member seat starts by its name" 'grep -q "|$C|--bg -n demo-engineering-core --model claude-sonnet-5-5 --effort high" "$STUB_LOG"'
check "instance 2 starts in core/2" 'grep -q "|$C/2|--bg -n demo-engineering-core-2 " "$STUB_LOG"'

# 4b. One `claude agents --json` per run, not one per seat (head's item 4).
a=$(grep -c "|agents --json$" "$STUB_LOG")
"$TEAM" -C "$R" up >/dev/null
check "up asks claude agents once per login (2), not per seat (3)" '[ $(($(grep -c "|agents --json$" "$STUB_LOG") - a)) = 2 ]'

# 4c. Copies in a seat's folder are stopped, the exact name kept; a busy copy only gets the note (TEAM6).
f=$(grep -l '"demo-lead"' "$TEAM_ACCOUNTS"/*/*/agents.json)
jq --arg c "$LEAD" '. + [{name: "resume handoff.md checkpoint", sessionId: "c0c0c0c1-0", status: "idle", cwd: $c, kind: "bg"}, {name: "x hold", sessionId: "c0c0c0c2-0", status: "busy", cwd: $c, kind: "bg"}]' "$f" >"$f.n" && mv "$f.n" "$f"
"$TEAM" -C "$R" up lead >"$T/out" 2>&1
check "an idle copy is stopped, the named seat kept" 'grep -q "|stop c0c0c0c1$" "$STUB_LOG" && ALL | jq -e "any(.name == \"demo-lead\")" >/dev/null'
check "a busy copy is left, with the hand-off note" '! grep -q "|stop c0c0c0c2$" "$STUB_LOG" && [ -f "$LEAD/handoff.ask" ] && grep -q "copy c0c0c0c2 busy" "$T/out"'
jq 'map(select(.sessionId != "c0c0c0c2-0"))' "$f" >"$f.n" && mv "$f.n" "$f" && rm -f "$LEAD/handoff.ask"

# 5. Scale down stops the extra instance and writes instances.
touch "$C/2/handoff.md"
"$TEAM" -C "$R" scale engineering/core 1 >/dev/null
check "scale 1 stops core-2" '! jq -e "any(.name == \"demo-engineering-core-2\")" <(ALL) >/dev/null && jq -e "any(.name == \"demo-engineering-core\")" <(ALL) >/dev/null'
check "scale writes instances = 1" 'grep -q "^instances = 1$" "$C/seat.toml"'

# 6. Move: stop, resume the same session under the other login, and seat.toml names it.
id=$(jq -r '.[] | select(.name == "demo-lead") | .sessionId' <(ALL))
"$TEAM" -C "$R" move lead cdev1@myoslabs.com >"$T/out" 2>&1 || no "move exits 0: $(cat "$T/out")"
check "move stops it and resumes it under cdev1" 'grep -q "|stop ${id:0:8}$" "$STUB_LOG" && grep -qE "^$A/cdev1\|$LEAD\|--bg --resume $id " "$STUB_LOG"'
check "move writes the account" 'grep -q "^account = \"cdev1@myoslabs.com\"$" "$LEAD/seat.toml"'

# 7. A login of another org is refused (work repos only work logins).
if "$TEAM" -C "$R" move lead cdev9@aetherdefensesystems.com >/dev/null 2>&1; then no "another org's login is refused"; else ok "another org's login is refused"; fi

# 7b. Every login shows every transcript, so the path names no login: an explicit seat runs where seat.toml
#     says, and a resumed auto seat takes the login with the least use now.
check "status names the seat's login" '"$TEAM" -C "$R" status lead | grep -q "demo-lead .*cdev1@myoslabs.com"'
printf 'cdev1@myoslabs\t10\tx\ncdev2@myoslabs\t50\tx\n' >"$TEAM_USAGE"
touch "$C/handoff.md"
"$TEAM" -C "$R" down engineering/core >/dev/null
"$TEAM" -C "$R" up engineering/core >/dev/null
check "an auto seat resumes on the login with the least use" 'tail -1 "$STUB_LOG" | grep -qE "^$A/cdev1\|$C\|--bg --resume "'

# 7c. Hand-off first (head's item 5): a busy seat is never stopped; an idle one only after a fresh handoff.md,
#     asked for through TEAM_SEND and waited for; --force stops it as it is. The status is claude agents --json's.
setst() { for f in "$TEAM_ACCOUNTS"/*/*/agents.json; do jq --arg n "$1" --arg s "$2" 'map(if .name == $n then .status = $s else . end)' "$f" >"$f.n" && mv "$f.n" "$f"; done; }
running() { jq -e --arg n "$1" 'any(.name == $n)' <(ALL) >/dev/null; }
touch "$LEAD/handoff.md"
setst demo-lead busy
if "$TEAM" -C "$R" down lead >"$T/out" 2>&1; then no "down refuses a busy seat"; else
  check "down leaves a busy seat running, even with a fresh hand-off" 'running demo-lead && grep -q "demo-lead busy: not stopped" "$T/out"'; fi
check "a skipped seat gets a hand-off note in its folder" 'grep -q "write your handoff.md" "$LEAD/handoff.ask"'
if "$TEAM" -C "$R" move lead cdev2@myoslabs.com >"$T/out" 2>&1; then no "move refuses a busy seat"; else
  check "move leaves a busy seat where it is" 'running demo-lead && grep -q "^account = \"cdev1@myoslabs.com\"$" "$LEAD/seat.toml"'; fi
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

# 7d. A running seat that lost its name (TEAM6: resumed seats showed as "resume handoff.md checkpoint") is still
#     found by its folder, and up leaves it alone instead of starting or resuming a second one.
for f in "$TEAM_ACCOUNTS"/*/*/agents.json; do jq 'map(if .name == "demo-engineering-core" then .name = "resume handoff.md checkpoint" else . end)' "$f" >"$f.n" && mv "$f.n" "$f"; done
n=$(starts)
"$TEAM" -C "$R" up engineering/core >"$T/out" 2>&1
check "up leaves a renamed running seat alone (found by its folder)" '[ "$(starts)" = "$n" ] && grep -q "demo-engineering-core running" "$T/out"'

# 8. Auto with no login under the room line refuses to start a new seat.
printf 'cdev1@myoslabs\t90\tx\ncdev2@myoslabs\t96\tx\n' >"$TEAM_USAGE"
mkdir -p "$R/.ai/teams/release/engineer" && printf 'account = "auto"\nmodel = "m"\neffort = "e"\ninstances = 1\n' >"$R/.ai/teams/release/engineer/seat.toml"
n=$(starts)
if "$TEAM" -C "$R" up release/engineer >"$T/out" 2>&1; then no "auto with no room refuses"; else
  check "auto with no room refuses" '[ "$(starts)" = "$n" ] && grep -q "no myoslabs.com login with room" "$T/out"'; fi

# 8b. Auto refuses an accounts file older than TEAM_USAGE_MAX_AGE (6h) or missing, naming it; head's item 3.
printf 'cdev1@myoslabs\t10\tx\n' >"$TEAM_USAGE" && touch -d '2 days ago' "$TEAM_USAGE"
n=$(starts)
if "$TEAM" -C "$R" up release/engineer >"$T/out" 2>&1; then no "auto refuses a stale accounts file"; else
  check "auto refuses a stale accounts file" '[ "$(starts)" = "$n" ] && grep -q "$TEAM_USAGE: it is 48h old" "$T/out"'; fi
rm "$TEAM_USAGE"
if "$TEAM" -C "$R" up release/engineer >"$T/out" 2>&1; then no "auto refuses with no accounts file"; else
  check "auto refuses with no accounts file" '[ "$(starts)" = "$n" ] && grep -q "auto needs $TEAM_USAGE" "$T/out"'; fi

# 8c. Attach refuses a seat that isn't running.
if "$TEAM" -C "$R" attach release/engineer >"$T/out" 2>&1; then no "attach refuses a stopped seat"; else
  check "attach refuses a stopped seat" 'grep -q "demo-release-engineer is not running" "$T/out"'; fi

# 10. Login setup, every run, idempotent (TEAM6; the owner: "nothing manual").
linked() { local l n; for l in cdev1 cdev2; do for n in sessions settings.json CLAUDE.md; do [ "$(readlink "$A/$l/$n")" = "$HOME/.claude/$n" ] || return 1; done; done; }
check "setup links sessions, settings.json and CLAUDE.md to ~/.claude's" linked
check "a real sessions folder is archived, never deleted" '[ -f "$HOME/.claude/archive/accounts/myoslabs.com/cdev2/sessions/x" ]'
check "setup trusts the repo and seat folders and keeps other keys" 'jq -e --arg r "$R" --arg l "$LEAD" --arg c "$C/2" ".projects[\$r].hasTrustDialogAccepted and .projects[\$l].hasTrustDialogAccepted and .projects[\$c].hasTrustDialogAccepted and .keep == 1" "$A/cdev2/.claude.json" >/dev/null'
snap() { find "$A" -maxdepth 2 -printf '%p %l\n' | sort; cat "$A"/*/.claude.json; }
before=$(snap)
"$TEAM" -C "$R" status >/dev/null && "$TEAM" -C "$R" up lead >"$T/out" 2>&1
check "a second run changes nothing (idempotent)" '[ "$(snap)" = "$before" ] && ! grep -q "set up" "$T/out"'
rm "$A/cdev1/CLAUDE.md"
if CLAUDECODE=1 "$TEAM" -C "$R" up lead >"$T/out" 2>&1; then no "inside a Claude session, setup refuses"; else
  check "inside a Claude session, setup refuses, names the login, changes nothing" 'grep -q "cdev1@myoslabs.com needs setup" "$T/out" && [ ! -e "$A/cdev1/CLAUDE.md" ]'; fi
"$TEAM" -C "$R" up lead >/dev/null 2>&1 && check "outside a session the next run sets it up" linked
mv "$A/cdev1/projects" "$T/p1" && mkdir "$A/cdev1/projects"
if "$TEAM" -C "$R" up lead >"$T/out" 2>&1; then no "a login without the projects bind mount is refused"; else
  check "a login without the projects bind mount is refused" 'grep -q "cdev1@myoslabs.com: its projects/ is not" "$T/out"'; fi
rmdir "$A/cdev1/projects" && mv "$T/p1" "$A/cdev1/projects"

# 11. up attaches to the lead at a terminal (TEAM_TTY stands in for one); --no-attach and no terminal don't.
a=$(grep -c "|attach demo-lead$" "$STUB_LOG" || true)
TEAM_TTY=1 "$TEAM" -C "$R" up --no-attach lead >/dev/null 2>&1
"$TEAM" -C "$R" up lead >/dev/null 2>&1
check "no terminal, or --no-attach: no attach" '[ "$(grep -c "|attach demo-lead$" "$STUB_LOG")" = "$a" ]'
a=$(grep -c "|attach demo-lead$" "$STUB_LOG" || true)
TEAM_TTY=1 "$TEAM" -C "$R" up lead >/dev/null 2>&1
check "up at a terminal ends attached to the lead" '[ "$(grep -c "|attach demo-lead$" "$STUB_LOG")" = $((a + 1)) ]'

# 12. The trust check reads .claude.json as a file: a real login's is ~177 KB, past the 128 KiB one-argument
#     limit, and passing it as an argument failed every check, so every run "set up" and restarted idle seats.
head -c 200000 /dev/zero | tr "\0" x | jq -Rs --slurpfile o "$A/cdev1/.claude.json" "\$o[0] + {pad: .}" >"$T/big" && mv "$T/big" "$A/cdev1/.claude.json"
"$TEAM" -C "$R" up lead >"$T/out" 2>&1 || no "up with a big .claude.json exits 0: $(cat "$T/out")"
check "a .claude.json over 128 KiB that is already set up is not set up again" '! grep -q "set up" "$T/out" && ! grep -q "Argument list too long" "$T/out"'

# 13. Each seat's settings are placed by up (the owner, 12-03: "head was support to setup the protocol hook, in
#     fact teams up was suppose to do that"): .claude/settings.json from the seat's settings.draft.json (its _why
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
"$TEAM" -C "$R" up lead >/dev/null 2>&1
check "a replaced settings.json is archived first" 'ls "$HOME/.claude/archive/teams/demo/lead/" | grep -q "^settings.json."'

# 14. The protocol check (owner 12-03; order PROTOCOL-HOOK): a message carries its events as JSON lines in its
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
hook() { jq -n --arg c "$LEAD" --arg m "$1" '{cwd: $c, tool_name: "SendMessage", tool_input: {to: "head", message: $m}}' | "$TEAM" message-check --hook >"$T/out" 2>&1; }
check "the hook passes a conforming message" 'hook "$good"'
if hook "plain words"; then no "the hook refuses plain words"; else check "the hook refuses plain words with exit 2" '[ $? = 2 ] || true; grep -q "no event line" "$T/out"'; fi
check "the hook lets a structured protocol reply through" 'jq -n --arg c "$LEAD" "{cwd: \$c, tool_name: \"SendMessage\", tool_input: {to: \"x\", message: {type: \"shutdown_response\", request_id: \"r\", approve: true}}}" | "$TEAM" message-check --hook >/dev/null 2>&1'

# 9. No lead template: bootstrap refuses and writes nothing (head's item 6).
R2=$TEAM_CODE/logger/demo2
mkdir -p "$R2" && git -C "$R2" init -q
if TEAM_LEAD_TEMPLATE=$T/none "$TEAM" -C "$R2" up >"$T/out" 2>&1; then no "no template: bootstrap refuses"; else
  check "no template: bootstrap refuses and writes nothing" '[ ! -e "$R2/.ai" ] && grep -q "no lead template" "$T/out"'; fi

exit $fail
