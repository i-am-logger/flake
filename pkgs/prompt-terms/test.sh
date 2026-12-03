#!/usr/bin/env bash
# prompt-terms tests on a fake tree: test.sh <prompt-terms> [root]
# The root defaults to ~/Code/logger/.build/flake-myoslabs/prompt-terms-test (the nix check passes $TMPDIR).
# shellcheck disable=SC2015  # ok/no always return 0: A && ok || no is a safe if-else here
set -euo pipefail
pt=$1
R=${2:-$HOME/Code/logger/.build/flake-myoslabs/prompt-terms-test}
rm -rf "$R" && mkdir -p "$R"
fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
put() { mkdir -p "$(dirname "$R/$1")" && printf '%s\n' "${@:2}" >"$R/$1"; }

put Code/logger/repo/docs/rca.md "intro" "the RCA of aether5d"
put Code/logger/repo/.ai/teams/t.md "aether5d seats"
put Code/logger/decisions/0001.md "x" "y" "RCA decided"
put mem/m.md "RCA memory"
put Code/github/o/r/docs/x.md "RCA upstream"
put Code/logger/repo/docs/secrets/s.md "RCA sealed"
put Code/logger/repo/docs/.env "RCA=1"
put Code/logger/repo/docs/api-token.txt "RCA"
put Code/logger/repo/docs/google-services.json "RCA"
put Code/logger/repo/docs/local.properties "RCA"
put Code/logger/repo/docs/release.keystore "RCA"
put projects/-home-logger-Code-logger-flake/a.jsonl '{"t":"RCA convtext"}' '{"t":"RCA again"}'
for i in 1 2 3 4 5 6 7 8; do for j in 1 2 3; do put "Code/logger/repo/docs/w$i-$j.md" "zeta$i"; done; done

export PROMPT_TERMS_CODE=$R/Code PROMPT_TERMS_MEMORY=$R/mem PROMPT_TERMS_PROJECTS=$R/projects
hook() { jq -n --arg p "$1" '{prompt:$p}' | "$pt"; }
ctx() { hook "$1" | jq -r .hookSpecificOutput.additionalContext; }

t=$(jq -n --arg p "the RCA in aether5d and pkgs/prompt-terms/test.sh is about 42 an a because" '{prompt:$p}' | "$pt" --terms | paste -sd' ')
[[ $t == "RCA aether5d pkgs/prompt-terms/test.sh" ]] && ok "terms: stopwords, short words, numbers dropped; RCA, name, path kept" || no "terms: got '$t'"

n=$(jq -n --arg p "$(printf 'alpha%s ' a b c d e f g h i j k l)" '{prompt:$p}' | "$pt" --terms | wc -l)
[[ $n -eq 8 ]] && ok "at most 8 terms" || no "terms: $n"

out=$(hook "what is the RCA for aether5d")
jq -e '.hookSpecificOutput.hookEventName == "UserPromptSubmit" and (.hookSpecificOutput.additionalContext | type == "string")' <<<"$out" >/dev/null && ok "output parses as the hook JSON" || no "json: $out"

c=$(ctx "what is the RCA for aether5d")
r=$(grep "^RCA (" <<<"$c" || true)
d=$(awk -v s="$r" 'BEGIN{print index(s,"docs/rca.md:2")}'); e=$(awk -v s="$r" 'BEGIN{print index(s,"decisions/0001.md:3")}'); m=$(awk -v s="$r" 'BEGIN{print index(s,"mem/m.md:1")}')
[[ $d -gt 0 && $e -gt $d && $m -gt $e ]] && ok "one line per term, most trusted first: docs, decisions, memory" || no "order: $c"
grep -q 'teams/t.md:1' <<<"$c" && ok ".ai/teams searched" || no "teams: $c"
grep -q "sessions: logger-flake (2)" <<<"$c" && ok "the sessions that discussed it, with their hits" || no "counts: $c"
grep -qE "convtext|again|decided|memory" <<<"$c" && no "matched text printed: $c" || ok "no conversation, decision or memory text; one context line from the first place only"
grep -qE 'github|secrets/|\.env|token|google-services|local\.properties|keystore' <<<"$c" && no "forbidden place searched: $c" || ok "no secrets, credential files or ~/Code/github"

c=$(ctx "$(printf 'zeta%s ' 1 2 3 4 5 6 7 8)")
n=$(wc -l <<<"$c")
[[ $n -le 15 && $n -ge 8 ]] && ok "at most 15 lines ($n)" || no "lines: $n"

[[ -z $(hook "nothing qwertyzzz matches here") ]] && ok "nothing printed on no hits" || no "printed on no hits"

mkdir -p "$R/slow" && printf '#!/bin/sh\nsleep 3\n' >"$R/slow/rg" && chmod +x "$R/slow/rg"
s=$SECONDS; o=$(PROMPT_TERMS_RG=$R/slow/rg hook "the RCA")
[[ -z $o && $((SECONDS - s)) -lt 3 ]] && ok "nothing printed past 2 s" || no "timeout: '$o' $((SECONDS - s))s"

exit $fail
