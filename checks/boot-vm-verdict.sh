# boot-vm's verdict on a VM's boot report (decisions/0248): exit 0 only when
# the boot is clean. Used by checks/boot-vm.nix on every host's report, and by
# checks/boot-vm-verdict.nix on fixture reports.
#   boot-vm-verdict.sh <report> <host> <user>
r=$1 host=$2 user=$3 fail=0
grep -q 'BOOT-REPORT done' "$r" || { echo "FAIL  $host: the VM never reported"; fail=1; }
grep -q '^BOOT-REPORT state running$' "$r" || { echo "FAIL  $host: system state is $(grep '^BOOT-REPORT state ' "$r" | cut -d' ' -f3- | head -1 | grep . || echo missing), not running"; fail=1; }
grep -q 'BOOT-REPORT cycles 0$' "$r" || { echo "FAIL  $host: an ordering cycle at boot"; fail=1; }
grep -q 'BOOT-REPORT local-fs active' "$r" || { echo "FAIL  $host: local-fs.target not active"; fail=1; }
grep -q 'BOOT-REPORT home-manager active' "$r" || { echo "FAIL  $host: home-manager-$user not active"; fail=1; }
if grep -q 'BOOT-REPORT bind .* missing' "$r"; then echo "FAIL  $host: a projects bind is missing"; fail=1; fi
if grep -q '^BOOT-REPORT failed ' "$r"; then echo "FAIL  $host: failed units: $(grep '^BOOT-REPORT failed ' "$r" | cut -d' ' -f3 | tr '\n' ' ')"; fail=1; fi
exit $fail
