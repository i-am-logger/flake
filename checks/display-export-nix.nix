# vogix's `display export-nix` output is a valid mynixos display config: a
# minimal mynixos host imports the fixture output as a module and resolves it
# back to the fixture's layout and monitors, and the same host refuses a
# planted bad key and an out-of-range value. Fails in its build, never at
# evaluation (checks/fail-in-build.nix). fixture is null when vogix has none.
{ lib, runCommand }:
{ fixture, evalHost }:
let
  fx = if fixture == null then null else import fixture;
  display = m: (evalHost m).my.hardware.display;
  # the resolved value, cut down to the keys the fixture states
  restrict = ref: v: if builtins.isAttrs ref then lib.mapAttrs (k: r: restrict r (v.${k} or null)) ref else v;
  resolved = m:
    let d = display m; in {
      layout = restrict fx.my.hardware.display.layout d.layout;
      monitors = restrict fx.my.hardware.display.monitors.generic d.monitors.generic;
      outputs = lib.attrNames d.layout;
    };
  tryResolve = m: builtins.tryEval (builtins.deepSeq (resolved m) (resolved m));
  planted = {
    "a planted bad key (dp-1.positon)" = lib.recursiveUpdate fx { my.hardware.display.layout.dp-1.positon = { x = 0; y = 0; }; };
    "an out-of-range value (dp-1.scale = 20)" = lib.recursiveUpdate fx { my.hardware.display.layout.dp-1.scale = 20; };
  };
  problems =
    if fx == null then [ "vogix exposes no packages.x86_64-linux.vogix-export-nix-fixture" ]
    else
      let good = tryResolve fx; in
      (if !good.success then [ "the fixture does not evaluate as a mynixos display config" ]
      else lib.optional (good.value.layout != fx.my.hardware.display.layout) "layout does not resolve back to the fixture's"
      ++ lib.optional (good.value.monitors != fx.my.hardware.display.monitors.generic) "monitors.generic does not resolve back to the fixture's"
      ++ lib.optional (good.value.outputs != lib.attrNames fx.my.hardware.display.layout) "the resolved layout has outputs the fixture doesn't")
      ++ lib.concatLists (lib.mapAttrsToList (what: m: lib.optional (tryResolve m).success "mynixos accepts ${what}") planted);
in
runCommand "display-export-nix" { } ''
  ${lib.concatMapStrings (p: ''
    echo ${lib.escapeShellArg "FAIL  ${p}"}
  '') problems}
  ${lib.optionalString (problems != [ ]) "exit 1"}
  echo "PASS  display-export-nix: vogix's fixture resolves back to its layout and monitors; a bad key and an out-of-range value are refused" | tee "$out"
''
