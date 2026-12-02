# A host's Claude accounts come from a private file (decisions 0250; AC8, AC10; security AC7 C4):
# accountsFile is a string beneath the user's home, never a store path, and the public lists
# (accounts, retiredAccounts) are empty, so no address is in this repo or the store. Fails in its
# build, never at evaluation.
{ lib, runCommand }:
{ host, home, file, accounts, retired }:
let
  ok = builtins.isString file && lib.hasPrefix "${home}/" file
    && !(lib.hasPrefix builtins.storeDir file) && accounts == [ ] && retired == [ ];
in
runCommand "claude-accounts-file" { } (if ok then ''
  echo "PASS  claude-accounts-file: ${host} reads a private accounts file beneath ${home}, no public lists" | tee $out
'' else ''
  echo "FAIL  claude-accounts-file: ${host}'s accounts aren't a private file beneath ${home} with empty public lists"
  exit 1
'')
