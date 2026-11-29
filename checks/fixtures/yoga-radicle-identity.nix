# yoga's vmVariant ONLY (YR1, architect): a throwaway radicle identity, so the
# guests' prepare units have the files they read on a fresh /persist. A
# build-time age key and a sops secrets.yaml encrypted to it, holding a
# throwaway ["radicle"]["node-key"]. yoga's real secret never enters a VM, and
# the units stay fail-closed: on the real host a missing secret still fails.
{ pkgs, ... }:
let
  identityDirs = [ "/var/lib/radicle-seed-identity" "/var/lib/radicle-identity" ];
  prepareUnits = [ "radicle-yoga-seed-prepare.service" "radicle-yoga-x64-builder-prepare.service" ];
  fixture = pkgs.runCommand "yoga-radicle-identity-fixture" { nativeBuildInputs = [ pkgs.age pkgs.sops pkgs.openssh ]; } ''
    export HOME=$TMPDIR
    mkdir -p $out
    age-keygen -o $out/age.key 2>/dev/null
    pub=$(age-keygen -y $out/age.key)
    ssh-keygen -q -t ed25519 -N "" -C "vm-fixture" -f node-key
    { echo "radicle:"; echo "  node-key: |"; sed 's/^/    /' node-key; } > plain.yaml
    sops --encrypt --age "$pub" --input-type yaml --output-type yaml plain.yaml > $out/secrets.yaml
  '';
in
{
  systemd.services.yoga-radicle-identity-fixture = {
    description = "A throwaway radicle identity for yoga's VM boot test (never on the host)";
    before = prepareUnits;
    requiredBy = prepareUnits;
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    script = pkgs.lib.concatMapStrings
      (d: ''
        [ -d ${d} ] || install -d -m 0711 ${d}
        install -m 0400 ${fixture}/age.key ${d}/age.key
        install -m 0400 ${fixture}/secrets.yaml ${d}/secrets.yaml
      '')
      identityDirs;
  };
}
