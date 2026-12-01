# claude-code pinned to 2.1.333, overriding whatever the nixpkgs pin ships.
# Auto-updated by scripts/update-claude-code.sh; edit that, not this file.
#
# Upstream ships one native binary per platform plus a release manifest
# listing their checksums, and the nixpkgs derivation takes that manifest as
# an argument. So a version bump overrides exactly one thing: no hand-rolled
# derivation, no per-platform wrapping to keep in sync with upstream's, and
# one overlay that serves x86_64-linux and aarch64-darwin alike -- all three
# hosts import it, and all three land on the same version.
#
# The derivation reads three things out of a manifest: `version`, which is
# half the download URL, `platforms.<key>.binary`, which is the other half,
# and `platforms.<key>.checksum`. All three are mirrored below; only
# upstream's `size` is dropped. `binary` used to be dropped too, because the
# derivation hardcoded the filename -- until it stopped, and every host that
# imports this overlay failed to evaluate with "attribute 'binary' missing".
# Mirror what upstream sends rather than assuming a filename. <key> comes from
# hostPlatform.node, which encodes OS and CPU but not libc, so only
# darwin-arm64, linux-arm64 and linux-x64 can ever be selected here -- the
# musl and win32 rows are mirrored for fidelity and are unreachable.
#
# The Linux binaries are Bun single-file executables, but not the appended
# kind: the payload is a mapped .bun section, and the section header table
# ends exactly at EOF with nothing following it (measured on the linux-x64
# artifact). So the patchelf upstream runs on every ELF has no end-of-file
# offset to disturb, and this overlay no longer hand-rolls a derivation to
# route around one, as its predecessor did on that theory. What upstream does
# guard against is stripping, which it says leaves Bun running as a plain
# runtime instead of the app: hence dontStrip, plus a `claude --version`
# check against the packaged version at build time, so a binary broken that
# way fails the build rather than reaching a shell.
#
# To wind this down once the nixpkgs pin catches up, delete this file and
# every `(import ../../overlays/claude-code.nix)` line under systems/ --
# yoga, skyspy-dev, ads-dev1 and aether5d-dev today.
_final: prev:
{
  claude-code = prev.claude-code.override {
    manifest = {
      version = "2.1.333";
      platforms = {
        "darwin-arm64" = { binary = "claude.zst"; checksum = "193e8ec63a682b58e829a75a1db02d1df49ae80ec4cca684f8e1ad324d120dd4"; };
        "darwin-x64" = { binary = "claude.zst"; checksum = "1938247fbf7e01038189aecf6ccf049c5f810897fbe3a8b4e5ec95ea77d8910f"; };
        "linux-arm64" = { binary = "claude.zst"; checksum = "1034cd037c9f5450999888e09058e31418b9a4df141a937224b82b69d188f448"; };
        "linux-arm64-musl" = { binary = "claude.zst"; checksum = "101cd4f85122c625a797874cbab2cf1a0fcf08194f34dd1c3cb45540725a4c33"; };
        "linux-x64" = { binary = "claude.zst"; checksum = "016e97d633063573c7b8aea756769227eb4e08ec4c1da8bf77ddcd68f37d8c66"; };
        "linux-x64-musl" = { binary = "claude.zst"; checksum = "3db05a0121b11839c3fb9b89ed4e47cdab2f579a6ffaab815503531ffd576a12"; };
        "win32-arm64" = { binary = "claude.exe.zst"; checksum = "9f13cc97c0248ef29855fb244ae6e0d4fac97222431859c44dddb294287e3b6c"; };
        "win32-x64" = { binary = "claude.exe.zst"; checksum = "6fa833ad9dd75db9d2d85b4e4ebbf6ce56e3041293f8a6ca0b5879a1f6a83b2d"; };
      };
    };
  };
}
