# BR1b (decisions/0248): mynixos 3922439's bind-mount prep service keeps
# systemd's default dependencies (After=basic.target, so after sysinit.target,
# which is after local-fs.target), while its binds are pulled in by
# local-fs.target and ordered after it: a boot ordering cycle, which systemd
# breaks by deleting local-fs.target's job (ads-dev1 gen 49). This runs the
# prep in early boot, like a mount helper. It needs only coreutils and the
# already-mounted ~/.claude* (its RequiresMountsFor stays).
#
# TEMPORARY: mynixos fixes the same unit (row BR1c). Once flake's lock carries
# that fix, evaluating this host fails until this module is deleted.
{ mynixos, user }:
{ lib, ... }:
let
  unit = "claude-projects-mountpoints-${user}";
  mynixosFixed = lib.hasInfix "DefaultDependencies"
    (builtins.readFile "${mynixos}/my/users/apps/ai/claude-code/linux.nix");
in
{
  assertions = [{
    assertion = !mynixosFixed;
    message = "mynixos's ${unit} now sets DefaultDependencies itself (BR1c): drop the BR1b override, systems/bind-prep-order.nix.";
  }];
  systemd.services.${unit} = {
    unitConfig.DefaultDependencies = false;
    after = [ "local-fs-pre.target" ];
    before = [ "local-fs.target" "umount.target" ];
    conflicts = [ "umount.target" ];
  };
}
