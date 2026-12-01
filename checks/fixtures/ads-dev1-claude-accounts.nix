# ads-dev1's vmVariant only (AC10): an empty private accounts file, so the boot finds a valid,
# empty list (the real file holds his addresses and never enters a VM or the store).
{ config, ... }:
{
  systemd.tmpfiles.rules = [
    "d /home/logger/Code/secrets 0700 logger ${config.users.users.logger.group} -"
    "f /home/logger/Code/secrets/claude-accounts 0600 logger ${config.users.users.logger.group} -"
  ];
}
