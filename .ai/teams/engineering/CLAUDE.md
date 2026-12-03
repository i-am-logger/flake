# The engineering team, flake

This team owns building rows: failing test, fix, checks, a commit by path.
- `fleet/` answers for the fleet area.
- `nix/` answers for the nix area.

## How this repo is built
- Hosts are `systems/<host>/`, personal data `users/`, the flake's packages `pkgs/`; mynixos holds every module.
- Checks: `nix fmt`, `scripts/gate.sh <label>` (every check, the host evals, the workstation's system build, the closure diff).
