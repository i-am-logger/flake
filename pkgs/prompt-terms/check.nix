{ callPackage, runCommand, jq, shellcheck }:

# prompt-terms' tests on a fake tree in the sandbox, and shellcheck of the tests.
let prompt-terms = callPackage ./. { }; in
runCommand "prompt-terms-check" { nativeBuildInputs = [ jq shellcheck ]; } ''
  export HOME=$TMPDIR
  shellcheck -s bash ${./test.sh}
  bash ${./test.sh} ${prompt-terms}/bin/prompt-terms $TMPDIR/tree
  touch $out
''
