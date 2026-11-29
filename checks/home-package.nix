# A host's user profile carries a named package (CG2f: cargo-gc on ads-dev1
# and yoga). Fails in its build, never at evaluation.
{ lib, runCommand }:
{ host, name, packages }:
let found = lib.any (p: (p.pname or (lib.getName p)) == name) packages; in
runCommand "home-package-${name}-${host}" { } ''
  ${lib.optionalString (!found) ''
    echo ${lib.escapeShellArg "FAIL  ${host}: the user's profile has no ${name}"}; exit 1
  ''}
  echo "PASS  home-package: ${host} has ${name}" | tee "$out"
''
