# The boot-vm verdict on fixture reports (BR1m): a clean report passes, and a
# report whose system state isn't "running" fails, whatever else it says
# (maintenance, starting, stopping, offline, unknown, degraded). Needs no VM.
{ runCommand }:
runCommand "boot-vm-verdict" { } ''
  base='BOOT-REPORT cycles 0
  BOOT-REPORT local-fs active
  BOOT-REPORT home-manager active
  BOOT-REPORT done'
  mk() { printf '%s\n' "$base" | sed 's/^ *//' > "$1"; shift; printf '%s\n' "$@" >> "$1" 2>/dev/null || true; }
  fail=0
  printf '%s\nBOOT-REPORT state running\n' "$base" | sed 's/^ *//' > good
  bash ${./boot-vm-verdict.sh} good fixture u >/dev/null || { echo "FAIL  a clean report (state running) is refused"; fail=1; }
  for st in maintenance starting stopping offline unknown degraded; do
    printf '%s\nBOOT-REPORT state %s\n' "$base" "$st" | sed 's/^ *//' > bad-$st
    if bash ${./boot-vm-verdict.sh} bad-$st fixture u >/dev/null; then echo "FAIL  a report with state $st passes"; fail=1; fi
  done
  printf '%s\n' "$base" | sed 's/^ *//' > no-state
  if bash ${./boot-vm-verdict.sh} no-state fixture u >/dev/null; then echo "FAIL  a report with no state line passes"; fail=1; fi
  [ $fail = 0 ] || exit 1
  echo "PASS  boot-vm-verdict: state running passes; maintenance, starting, stopping, offline, unknown, degraded and a missing state are red" | tee $out
''
