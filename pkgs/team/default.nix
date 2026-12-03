{ lib, writeShellApplication, jq, git, coreutils, findutils, gnused, gawk, cue }:

# team: a repo's seats as named background Claude sessions (decisions/0296 Changes 12-03).
# claude itself comes from the caller's PATH. writeShellApplication runs shellcheck at build.
writeShellApplication {
  name = "team";
  runtimeInputs = [ jq git coreutils findutils gnused gawk cue ];
  text = builtins.readFile ./team.sh;
  meta = {
    description = "Bring a repo's .ai/teams seats up and down as background Claude sessions";
    platforms = lib.platforms.linux;
    mainProgram = "team";
  };
}
