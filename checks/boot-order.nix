# No boot ordering cycle through local-fs.target (decisions/0248, the ads-dev1
# gen 49 regression): every service that a unit pulled in by local-fs.target
# is ordered after must have DefaultDependencies=no. With the default
# (After=basic.target, so after sysinit.target, which is after local-fs.target)
# systemd finds a cycle at boot and deletes jobs to break it, local-fs.target
# among them. A live switch never shows it. Fails in its build, never at
# evaluation.
{ lib, runCommand }:
{ host, mounts, services }:
let
  localFs = u: lib.any (t: t == "local-fs.target") ((u.wantedBy or [ ]) ++ (u.requiredBy or [ ]));
  afterOf = u: (u.after or [ ]) ++ lib.toList (u.unitConfig.After or [ ]);
  pulled =
    map (m: { name = "${m.where} (mount)"; after = afterOf m; }) (lib.filter localFs mounts)
    ++ lib.mapAttrsToList (n: s: { name = "${n}.service"; after = afterOf s; }) (lib.filterAttrs (_: localFs) services);
  noDefaults = s: lib.elem (s.unitConfig.DefaultDependencies or true) [ false "no" "false" ];
  problems = lib.concatMap
    (u: map (d: "${u.name} is pulled in by local-fs.target and ordered after ${d}, which keeps default dependencies (a boot ordering cycle)")
      (lib.filter
        (d: lib.hasSuffix ".service" d && services ? ${lib.removeSuffix ".service" d}
          && !noDefaults services.${lib.removeSuffix ".service" d})
        (afterOf u)))
    pulled;
in
runCommand "boot-order-${host}" { } ''
  ${lib.concatMapStrings (p: ''
    echo ${lib.escapeShellArg "FAIL  ${host}: ${p}"}
  '') problems}
  ${lib.optionalString (problems != [ ]) "exit 1"}
  echo "PASS  boot-order: ${host}: ${toString (lib.length pulled)} units pulled in by local-fs.target, none after a service with default dependencies" | tee "$out"
''
