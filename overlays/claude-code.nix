# claude-code pinned to 2.1.334, overriding whatever the nixpkgs pin ships.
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
      version = "2.1.334";
      platforms = {
        "darwin-arm64" = { binary = "claude.zst"; checksum = "b1b0a7005a87bc0f46fa6d7f2a80d6b827463e8eaae341fc07163586f5d6ddf9"; };
        "darwin-x64" = { binary = "claude.zst"; checksum = "83c5f6b3c41d2bfc2e10808918ffd39d3b765c19964f595c0d85f50f71a120cb"; };
        "linux-arm64" = { binary = "claude.zst"; checksum = "35f12a8209b1e961e9517f080ac2bb2b182c9f22c73c4e558fb9c63a1df4a44c"; };
        "linux-arm64-musl" = { binary = "claude.zst"; checksum = "ff054dc3eefc0342cba48c0f7cd464538bac9881ae4053f6128cb98e80d9769e"; };
        "linux-x64" = { binary = "claude.zst"; checksum = "6e9a33ea03db155d11eeb65ce30ae18067247dc47115499cbc1c3fd769759b35"; };
        "linux-x64-musl" = { binary = "claude.zst"; checksum = "20b014773e493230226e0b4f542c5710e30897f077c432872d0edea68a3241c3"; };
        "win32-arm64" = { binary = "claude.exe.zst"; checksum = "20cea3e38a6c0a47fb18030dfc8d33eec5d939b54d6fc0d82304b97f8e3aa241"; };
        "win32-x64" = { binary = "claude.exe.zst"; checksum = "1e0f0968ccce1f176eb083546454e3d9259ad0c8f24d218982a211851a0c8a21"; };
      };
    };
  };
}
