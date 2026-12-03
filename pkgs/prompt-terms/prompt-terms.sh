# prompt-terms: a UserPromptSubmit hook. It reads the prompt (stdin JSON .prompt), keeps at most 8
# uncommon terms and lists where the team's knowledge names them, most trusted first: the repos'
# docs/ and .ai/teams under ~/Code, decisions/, the session's memory folder; then counts per
# conversation folder. Only locations and counts are printed, never matched text; nothing on no
# hits or past 2 s. Never searches ~/Code/github, secrets folders or credential-named files.
# --terms prints the terms only. Env (tests): PROMPT_TERMS_CODE, _MEMORY, _PROJECTS, _RG, _TIMEOUT.
CODE=${PROMPT_TERMS_CODE:-$HOME/Code}
PROJECTS=${PROMPT_TERMS_PROJECTS:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects}
RG=${PROMPT_TERMS_RG:-rg}
STOP=" about above after again against also among another because been before being below between
both cannot could does doing down during each either else even every from further have having here
hers herself himself into itself just least less like make many more most much must myself never
none nothing now only other ought ours ourselves over own please same shall should since some still
such than that their theirs them themselves then there these they thing things think this those
though through thus under until upon very want were what when where whether which while whom whose
will with within without would your yours yourself yourselves also just okay yeah right well good
need know thanks there's that's it's don't can't won't isn't aren't didn't doesn't i'm you're we're
let's going made said says tell told used using uses look looks seem seems work works done really "
NOSEARCH=(--hidden --no-messages --no-ignore-parent -g '!secrets/' -g '!*secret*' -g '!.env*' -g '!*.keystore'
  -g '!*.jks' -g '!google-services.json' -g '!local.properties' -g '!*.key' -g '!*.pem'
  -g '!*token*' -g '!*credential*' -g '!id_*' -g '!*.age')

terms() { # stdin: the hook JSON; stdout: at most 8 terms, one per line, in prompt order
  jq -r '.prompt // empty' | tr -s '[:space:]' '\n' | sed -E 's/^[^[:alnum:]_~./-]+//; s/[^[:alnum:]_/-]+$//' |
    awk -v stop="$STOP" '
      BEGIN { n = split(stop, s, /[[:space:]]+/); for (i = 1; i <= n; i++) S[s[i]] = 1 }
      $0 == "" || $0 ~ /^[0-9.,:%x-]+$/ || seen[$0]++ { next }
      /[\/._]/ && /[[:alpha:]]/ { print; next }                 # path or code token
      /^[A-Z][A-Z0-9]+$/ { print; next }                        # acronym: RCA, HOOK1
      length($0) < 4 || (tolower($0) in S) { next }             # short or common
      { print }' | head -n 8
}

search() { # stdin: terms; stdout: lines, most trusted first
  local t f d n sources=() memory=$1 tier
  mapfile -t T
  for d in "$CODE"/*/*/docs "$CODE"/*/*/.ai/teams; do
    [[ -d $d && $d != "$CODE"/github/* ]] && sources+=("$d")
  done
  for tier in docs decisions memory; do
    case $tier in
      docs) set -- "${sources[@]}" ;; decisions) set -- "$CODE"/logger/decisions ;; memory) set -- "$memory" ;;
    esac
    for t in "${T[@]}"; do
      [[ -n $* ]] || continue
      "$RG" -F -S -n -m 1 --no-heading --with-filename "${NOSEARCH[@]}" -e "$t" -- "$@" 2>/dev/null |
        cut -d: -f1,2 | sort | head -n 3 | awk -v t="$t" -v h="$HOME/" '{ if (index($0, h) == 1) $0 = "~/" substr($0, length(h) + 1); print t " → " $0 }' || true
    done
  done
  for t in "${T[@]}"; do
    f=""
    for d in "$PROJECTS"/*/; do
      n=$( { "$RG" -F -S -c --no-messages --no-ignore-parent -g '*.jsonl' -e "$t" -- "$d" 2>/dev/null || true; } | awk -F: '{s += $NF} END {print s + 0}')
      d=${d%/}; d=${d##*/}
      ((n > 0)) && f+="${f:+, }$n uses in ${d##*-Code-}'s conversations"
    done
    [[ -z $f ]] || echo "$t · $f"
  done
}

if [[ ${1:-} == --terms ]]; then terms; exit 0; fi
if [[ ${1:-} == --search ]]; then search "$2"; exit 0; fi
input=$(cat)
mem=${PROMPT_TERMS_MEMORY:-$(jq -r '.transcript_path // empty' <<<"$input" | xargs -r dirname)/memory}
mapfile -t found < <(terms <<<"$input")
((${#found[@]})) || exit 0
out=$(printf '%s\n' "${found[@]}" | timeout "${PROMPT_TERMS_TIMEOUT:-2}" "$0" --search "$mem" | head -n 15) || exit 0
[[ -n $out ]] || exit 0
jq -n --arg c "$out" '{hookSpecificOutput: {hookEventName: "UserPromptSubmit", additionalContext: $c}}'
