# LD3 (the P0 generation, decisions 0276/0279): the host's desktop runs on its own
# CPUs at top weight (my.performance.desktop), the data disk's dirty data has a
# limit of its own, builds write only under the declared build paths, and vogix's
# default theme is aware. Fails in its build, never at evaluation.
{ lib, runCommand }:
{ host, perf, theme, expect }:
let
  d = perf.desktop or { };
  wl = lib.findFirst (w: w.filesystemUuid == expect.dataUuid) null (perf.writebackLimits or [ ]);
  problems =
    lib.optional (!(d.enable or false)) "my.performance.desktop is off"
    ++ lib.optional ((d.allowedCPUs or null) != expect.allowedCPUs) "desktop allowedCPUs is ${toString (d.allowedCPUs or "null")}, not ${expect.allowedCPUs}"
    ++ lib.optional (wl == null) "no writebackLimits entry for ${expect.dataUuid}"
    ++ lib.optional (wl != null && wl.maxMebibytes != expect.maxMebibytes) "the data disk's writeback limit is ${toString wl.maxMebibytes} MiB, not ${toString expect.maxMebibytes}"
    ++ lib.optional ((perf.buildPaths or [ ]) != expect.buildPaths) "buildPaths is ${builtins.toJSON (perf.buildPaths or [ ])}, not ${builtins.toJSON expect.buildPaths}"
    ++ lib.optional (theme != expect.theme) "vogix's default theme is ${toString theme}, not ${expect.theme}";
in
runCommand "desktop-p0-${host}" { } ''
  ${lib.concatMapStrings (p: ''
    echo ${lib.escapeShellArg "FAIL  ${host}: ${p}"}
  '') problems}
  ${lib.optionalString (problems != [ ]) "exit 1"}
  echo "PASS  desktop-p0: ${host}: desktop on ${expect.allowedCPUs}, data writeback ${toString expect.maxMebibytes} MiB, buildPaths set, theme ${expect.theme}" | tee "$out"
''
