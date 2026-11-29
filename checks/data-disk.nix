# The owner's 32 TB data disk (DATA1): mounted at the user's ~/data by its
# btrfs UUID, with noatime and nofail and no compress option (the owner: "i
# don't think zstd is good for llm models"). nofail, so a boot without the
# disk still succeeds. Nothing here formats, writes or reads the disk. Fails
# in its build, never at evaluation.
{ lib, runCommand }:
{ host, fileSystems, where, uuid }:
let
  fs = fileSystems.${where} or null;
  opts = if fs == null then [ ] else fs.options or [ ];
  problems =
    if fs == null then [ "no mount at ${where}" ]
    else
      lib.optional (fs.device or null != "/dev/disk/by-uuid/${uuid}") "${where} is not /dev/disk/by-uuid/${uuid} (is ${toString (fs.device or "unset")})"
      ++ lib.optional (fs.fsType or null != "btrfs") "${where} is not btrfs"
      ++ lib.optional (!lib.elem "noatime" opts) "${where} lacks noatime"
      ++ lib.optional (!lib.elem "nofail" opts) "${where} lacks nofail (a boot without the disk would fail)"
      ++ map (o: "${where} has a compress option (${o})") (lib.filter (o: lib.hasPrefix "compress" o) opts);
in
runCommand "data-disk-${host}" { } ''
  ${lib.concatMapStrings (p: ''
    echo ${lib.escapeShellArg "FAIL  ${host}: ${p}"}
  '') problems}
  ${lib.optionalString (problems != [ ]) "exit 1"}
  echo "PASS  data-disk: ${host} mounts ${uuid} at ${where} (btrfs, ${lib.concatStringsSep "," opts})" | tee "$out"
''
