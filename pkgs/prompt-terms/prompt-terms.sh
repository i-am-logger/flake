# prompt-terms: a UserPromptSubmit hook. It reads the prompt (stdin JSON .prompt), keeps at most 8
# uncommon terms and prints one line per term: how many files name it, its top 3 places (docs and
# .ai/teams first, then decisions/, then the session's memory folder; within a tier the file with
# the most hits first), one short line of context at the first place, and its hits per team in the
# conversations (counts only). A term named in more than PROMPT_TERMS_MAXFILES files carries no
# meaning and is left out. Nothing on no hits or past 2 s. Never searches ~/Code/github, secrets
# folders, credential-named files, drafts or decision-check copies.
# --terms prints the terms only. Env: PROMPT_TERMS_CODE, _MEMORY, _PROJECTS, _RG, _TIMEOUT,
# _MAXFILES, _IGNORE (extra words to ignore, one a line), _LOG (append one line per run).
CODE=${PROMPT_TERMS_CODE:-$HOME/Code}
PROJECTS=${PROMPT_TERMS_PROJECTS:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects}
RG=${PROMPT_TERMS_RG:-rg}
MAXFILES=${PROMPT_TERMS_MAXFILES:-100}
IGNORE=${PROMPT_TERMS_IGNORE:-${XDG_CONFIG_HOME:-$HOME/.config}/prompt-terms/ignore}
LOG=${PROMPT_TERMS_LOG:-}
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
  -g '!*token*' -g '!*credential*' -g '!id_*' -g '!*.age' -g '!.decision-check/' -g '!*.draft.*'
  -g '!**/research/sources/**' -g '!**/assets/**' -g '!*.svg' -g '!*.png' -g '!*.jpg' -g '!*.pdf' -g '!**/archive/**')

terms() { # stdin: the hook JSON; stdout: at most 8 terms, one per line, in prompt order
  local extra=""
  if [[ -r $IGNORE ]]; then extra=$(tr '[:upper:]' '[:lower:]' <"$IGNORE" | tr -s '[:space:]' ' '); fi
  jq -r '.prompt // empty' | tr -s '[:space:]' '\n' | sed -E 's/^[^[:alnum:]_~./-]+//; s/[^[:alnum:]_/-]+$//' |
    awk -v stop="$STOP $extra" '
      BEGIN { n = split(stop, s, /[[:space:]]+/); for (i = 1; i <= n; i++) S[s[i]] = 1 }
      $0 == "" || $0 ~ /^[0-9.,:%x-]+$/ || seen[$0]++ { next }
      (tolower($0) in S) { next }                                # common, or on the ignore list
      /[\/._]/ && /[[:alpha:]]/ { print; next }                 # path or code token
      /^[A-Z][A-Z0-9]+$/ { print; next }                        # acronym: RCA, HOOK1
      length($0) < 4 { next }                                   # short
      { print }' | sed -n '1,8p'
}

tilde() { local p=$1 home="~"; [[ $p == "$HOME"/* ]] && p="$home/${p#"$HOME"/}"; printf "%s" "$p"; }

# One tier's files naming the term, most hits first: "<count>\t<path>" lines.
ranked() { # term dir...
  local t=$1; shift
  local W=(); [[ $t =~ ^[[:alnum:]_]+$ ]] && W=(-w) # a plain word matches whole; a path or code token as written
  [[ $# -gt 0 ]] || return 0
  { "$RG" -F -S -c "${W[@]}" "${NOSEARCH[@]}" -e "$t" -- "$@" 2>/dev/null || true; } |
    awk '{ i = match($0, /:[0-9]+$/); if (i) printf "%s\t%s\n", substr($0, i + 1), substr($0, 1, i - 1) }' |
    sort -t "$(printf '\t')" -k1,1nr
}

search() { # stdin: terms; stdout: one line per term
  local t d memory=$1 sources=() files places n first line ctx conv tierfiles
  mapfile -t T
  for d in "$CODE"/logger/research "$CODE"/logger/articles "$CODE"/logger/*/docs "$CODE"/logger/*/.ai/teams "$CODE"/aether-defense-systems/*/docs "$CODE"/aether-defense-systems/*/.ai/teams "$CODE"/logger/*/*/docs "$CODE"/aether-defense-systems/*/*/docs; do
    [[ -d $d ]] && sources+=("$d")
  done
  for t in "${T[@]}"; do
    W=(); [[ $t =~ ^[[:alnum:]_]+$ ]] && W=(-w)
    files=()
    for tier in docs decisions memory; do
      tierfiles=""
      case $tier in
        docs) tierfiles=$(ranked "$t" "${sources[@]}") ;;
        decisions) if [[ -d $CODE/logger/decisions ]]; then tierfiles=$(ranked "$t" "$CODE/logger/decisions"); fi ;;
        memory) if [[ -d $memory ]]; then tierfiles=$(ranked "$t" "$memory"); fi ;;
      esac
      [[ -z $tierfiles ]] || mapfile -t -O "${#files[@]}" files < <(cut -f2 <<<"$tierfiles")
    done
    n=${#files[@]}
    ((n <= MAXFILES)) || continue
    # The sessions that discussed the term most, by their own session name: they hold the knowledge.
    conv=""
    while IFS=$'\t' read -r c p; do
      name=$("$RG" -o -N --no-messages '"customTitle":"[^"]*"' -- "$p" 2>/dev/null | sed -n '$p' | sed -E 's/.*:"(.*)"/\1/' || true)
      if [[ -z $name ]]; then name=${p#"$PROJECTS"/}; name=${name%%/*}; name=${name#-home-*-Code-}; fi
      conv+="${conv:+, }$name ($c)"
    done < <({ "$RG" -F -S -c "${W[@]}" --no-messages --no-ignore-parent -g '*.jsonl' -g '!**/subagents/**' -e "$t" -- "$PROJECTS" 2>/dev/null || true; } |
      awk -v self="${PROMPT_TERMS_SELF:-}" '{ i = match($0, /:[0-9]+$/); if (!i) next; p = substr($0, 1, i - 1)
        if (p != self) printf "%s\t%s\n", substr($0, i + 1), p }' |
      sort -t $'\t' -k1,1nr | sed -n '1,3p')
    ((n > 0)) || [[ -n $conv ]] || continue
    places=""
    if ((n > 0)); then
      first=${files[0]}
      line=$("$RG" -F -S -n -m 1 "${W[@]}" --no-heading -e "$t" -- "$first" 2>/dev/null | sed -n '1p' || true)
      ctx=$(printf '%s' "${line#*:}" | tr -s '[:space:]' ' ' | awk -v t="$t" '
        { i = index(tolower($0), tolower(t)); s = (i > 30 ? i - 30 : 1); print substr($0, s, 70) }')
      places="$(tilde "$first"):${line%%:*} \"${ctx}\""
      for d in "${files[@]:1:2}"; do
        line=$("$RG" -F -S -n -m 1 "${W[@]}" --no-heading -e "$t" -- "$d" 2>/dev/null | sed -n '1p' || true)
        places+=" · $(tilde "$d"):${line%%:*}"
      done
    fi
    printf '%s (%d files)' "$t" "$n"
    [[ -z $places ]] || printf ' → %s' "$places"
    [[ -z $conv ]] || printf ' · sessions: %s' "$conv"
    printf '\n'
  done
}

if [[ ${1:-} == --terms ]]; then terms; exit 0; fi
if [[ ${1:-} == --search ]]; then search "$2"; exit 0; fi
input=$(cat)
# A message from another session, or a background task's notice, is not the owner's: no lookup.
case $(jq -r '.prompt // empty' <<<"$input" | sed -n '1p') in "<cross-session-message"* | "<task-notification"*) exit 0 ;; esac
mem=${PROMPT_TERMS_MEMORY:-$(jq -r '.transcript_path // empty' <<<"$input" | xargs -r dirname)/memory}
# The asking session's own conversation is not someone to ask.
PROMPT_TERMS_SELF=$(jq -r '.transcript_path // empty' <<<"$input")
export PROMPT_TERMS_SELF
mapfile -t found < <(terms <<<"$input")
((${#found[@]})) || exit 0
start=$(date +%s%N)
# The whole search finishes or is dropped; nothing reads it early, so no SIGPIPE cuts it short.
rc=0
out=$(printf '%s\n' "${found[@]}" | timeout "${PROMPT_TERMS_TIMEOUT:-2}" "$0" --search "$mem") || rc=$?
if [[ -n $LOG ]]; then
  mkdir -p "$(dirname "$LOG")"
  printf '%s\t%s ms\trc=%s\tkept: %s\tshown: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$((($(date +%s%N) - start) / 1000000))" \
    "$rc" "$(printf '%s ' "${found[@]}")" "$(printf '%s\n' "$out" | sed -E 's/ \(([0-9]+) files\).*/:\1/' | tr '\n' ' ')" >>"$LOG"
fi
((rc == 0)) || exit 0
out=$(printf '%s\n' "$out" | sed -n '1,15p')
[[ -n $out ]] || exit 0
out=$(printf "%s\n%s" "These results show the knowledge we have, from all the teams and sessions we have or had, on words in this message (prompt-terms). It may be worth reaching out to the sessions named, or reading into these files, before answering or acting." "$out")
jq -n --arg c "$out" '{hookSpecificOutput: {hookEventName: "UserPromptSubmit", additionalContext: $c}}'
