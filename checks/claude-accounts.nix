# Each expected Claude account lives at ~/.claude/accounts/<name> (decision
# 0251), inside the persisted ~/.claude, so none is persisted as its own
# ~/.claude-<name>; the host's retired list is exactly the expected one; and
# mynixos's own claudeAccounts step, run in a scratch home, links each
# account's four shared entries to ~/.claude. Fails in its build, never at
# evaluation.
{ lib, runCommand }:
{ expected, retired, hostRetired, dirs, step }:
let
  problems =
    lib.optional (!(lib.elem ".claude" dirs)) "~/.claude is not persisted"
    ++ map (a: "~/.claude-${a} is still persisted on its own (0251: accounts live under ~/.claude/accounts)")
      (lib.filter (a: lib.elem ".claude-${a}" dirs) (expected ++ retired))
    ++ lib.optional (hostRetired == null) "the host has no retiredAccounts (mynixos before 0251)"
    ++ lib.optional (hostRetired != null && lib.sort lib.lessThan hostRetired != lib.sort lib.lessThan retired)
      "the host's retiredAccounts is not ${lib.concatStringsSep " " retired}";
in
runCommand "claude-accounts" { } ''
  fail=0
  ${lib.concatMapStrings (p: ''
    echo ${lib.escapeShellArg "FAIL  ${p}"}; fail=1
  '') problems}
  export HOME="$TMPDIR/home"
  mkdir -p "$HOME/.claude"
  run() { "$@"; }
  ${step}
  for a in ${lib.escapeShellArgs expected}; do
    for n in projects sessions CLAUDE.md settings.json; do
      [ "$(readlink "$HOME/.claude/accounts/$a/$n")" = "$HOME/.claude/$n" ] \
        || { echo "FAIL  ~/.claude/accounts/$a/$n is not a link to ~/.claude/$n"; fail=1; }
    done
  done
  [ "$fail" = 0 ] || exit 1
  echo "PASS  claude-accounts: ${toString (lib.length expected)} accounts under ~/.claude/accounts with their 4 links, ${toString (lib.length retired)} retired" | tee "$out"
''
