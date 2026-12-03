{ callPackage, runCommand, jq, git, shellcheck }:

# team's tests against a stub claude (no real session starts), and shellcheck of the tests.
let team = callPackage ./. { }; in
runCommand "team-check" { nativeBuildInputs = [ jq git shellcheck ]; } ''
  export HOME=$TMPDIR
  shellcheck -s bash ${./test.sh}
  bash ${./test.sh} ${team}/bin/team
  touch $out
''
