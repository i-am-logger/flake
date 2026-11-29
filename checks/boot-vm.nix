# A host's own configuration booted in a VM (its vmVariant, headless): the
# boot proof that a live switch can't give (decisions/0248, BR1g). Red on any
# "ordering cycle" in the boot journal, local-fs.target or home-manager-<user>
# not active, a Claude account's projects bind missing, or ANY failed unit.
# VM-only adaptations, none of them host changes: 8 vCPUs; nix-daemon's
# CPUAffinity dropped (the host pins it to cores an 8-vCPU VM lacks); a
# btrfs disk at /persist/var/lib/incus-pool (the bind's source) for incus's
# preseed; extraModules for a host's VM-only fixtures (yoga's radicle identity).
# Needs KVM; gate.sh builds it last, one at a time, at nice 19.
{ lib, runCommand }:
{ host, nixos, user, accounts, extraModules ? [ ], timeoutSec ? 900 }:
let
  dir = a: "/home/${user}/.claude/accounts/${a}/projects";
  hostFs = nixos.config.fileSystems;
  carried = lib.listToAttrs (lib.concatMap
    (w: map (n: lib.nameValuePair n hostFs.${n})
      (lib.filter (n: (hostFs.${n}.device or "") == "/dev/disk/by-uuid/${w.filesystemUuid}") (lib.attrNames hostFs)))
    (nixos.config.my.performance.writebackLimits or [ ]));
  vm = (nixos.extendModules {
    modules = [
      ({ pkgs, lib, ... }: {
        virtualisation.vmVariant = {
          imports = extraModules;
          virtualisation = {
            memorySize = 16384;
            cores = 8;
            graphics = false;
            diskSize = 8192;
            # qemu-vm gives empty disks no serial: name it, so its by-id link exists.
            emptyDiskImages = [{ size = 2048; driveConfig.deviceExtraOpts.serial = "incus-pool"; }];
            # qemu-vm replaces the host's fileSystems: carry in, unchanged, each
            # mount a writeback limit names (it must exist, or mynixos refuses).
            fileSystems = carried // {
              # At the bind's source: impermanence binds /var/lib/incus-pool from
              # /persist/var/lib/incus-pool, as on the host.
              "/persist/var/lib/incus-pool" = { device = "/dev/disk/by-id/virtio-incus-pool"; fsType = "btrfs"; autoFormat = true; };
            };
          };
          systemd.services.nix-daemon.serviceConfig.CPUAffinity = lib.mkForce [ ];
          systemd.services.boot-report = {
            wantedBy = [ "multi-user.target" ];
            after = [ "home-manager-${user}.service" "local-fs.target" ];
            path = [ pkgs.coreutils pkgs.gnugrep pkgs.util-linux pkgs.systemd ];
            serviceConfig = { Type = "simple"; StandardOutput = "journal+console"; StandardError = "journal+console"; };
            script = ''
              # Wait on the event, not a timer: boot's job queue empty. Type=simple, so
              # this unit's own start job is done and isn't waited on.
              echo "BOOT-REPORT state $(systemctl is-system-running --wait)"
              echo "BOOT-REPORT cycles $(journalctl -b -o cat | grep -c 'ordering cycle')"
              journalctl -b -o cat | grep -E 'ordering cycle|deleted to break' | head -4 | sed 's/^/BOOT-REPORT journal /'
              echo "BOOT-REPORT local-fs $(systemctl is-active local-fs.target)"
              echo "BOOT-REPORT home-manager $(systemctl is-active home-manager-${user}.service)"
              ${lib.concatMapStrings (a: ''
                if findmnt -n --mountpoint ${dir a} >/dev/null; then echo "BOOT-REPORT bind ${a} mounted"; else echo "BOOT-REPORT bind ${a} missing"; fi
              '') accounts}
              echo "BOOT-REPORT incus-pool $(findmnt -n -o FSTYPE,SOURCE --target /var/lib/incus-pool 2>/dev/null | head -1 || echo none)"
              systemctl --failed --no-legend --plain | cut -d' ' -f1 | sed 's/^/BOOT-REPORT failed /'
              for u in $(systemctl --failed --no-legend --plain | cut -d' ' -f1); do
                journalctl -b -u "$u" -o cat --no-pager | tail -4 | sed "s/^/BOOT-REPORT $u: /"
              done
              echo "BOOT-REPORT done"
              systemctl poweroff --no-block
            '';
          };
        };
      })
    ];
  }).config.system.build.vm;
in
runCommand "boot-vm-${host}" { requiredSystemFeatures = [ "kvm" "nixos-test" ]; } ''
  cd "$TMPDIR"
  export NIX_DISK_IMAGE="$TMPDIR/${host}.qcow2"
  timeout ${toString timeoutSec} ${vm}/bin/run-*-vm > console.log 2>&1 || true
  grep -a 'BOOT-REPORT' console.log | tr -d '\r' | sed 's/^.*BOOT-REPORT/BOOT-REPORT/' > report || true
  cat report
  fail=0
  grep -q 'BOOT-REPORT done' report || { echo "FAIL  ${host}: the VM never reported (${toString timeoutSec}s)"; tail -30 console.log; fail=1; }
  if grep -q 'BOOT-REPORT state starting' report; then echo "FAIL  ${host}: boot's job queue never emptied (state starting)"; fail=1; fi
  grep -q 'BOOT-REPORT cycles 0$' report || { echo "FAIL  ${host}: an ordering cycle at boot"; fail=1; }
  grep -q 'BOOT-REPORT local-fs active' report || { echo "FAIL  ${host}: local-fs.target not active"; fail=1; }
  grep -q 'BOOT-REPORT home-manager active' report || { echo "FAIL  ${host}: home-manager-${user} not active"; fail=1; }
  if grep -q 'BOOT-REPORT bind .* missing' report; then echo "FAIL  ${host}: a projects bind is missing"; fail=1; fi
  if grep -q '^BOOT-REPORT failed ' report; then echo "FAIL  ${host}: failed units: $(grep '^BOOT-REPORT failed ' report | cut -d' ' -f3 | tr '\n' ' ')"; fail=1; fi
  [ $fail = 0 ] || exit 1
  echo "PASS  boot-vm: ${host} boots: no ordering cycle, local-fs and home-manager-${user} active, ${toString (lib.length accounts)} binds, no failed unit" | tee "$out"
''
