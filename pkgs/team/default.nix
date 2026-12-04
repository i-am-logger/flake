{ lib, writeShellApplication, jq, git, coreutils, findutils, gnused, gawk, cue, util-linux }:

# team: a repo's .ai/teams seats as named background Claude sessions.
# claude comes from the caller's PATH; util-linux brings flock, cue the protocol check.
# writeShellApplication runs shellcheck at build.
writeShellApplication {
  name = "team";
  runtimeInputs = [ jq git coreutils findutils gnused gawk cue util-linux ];
  text = builtins.readFile ./team.sh;
  meta = {
    description = "Bring a repo's .ai/teams seats up and down as background Claude sessions";
    platforms = lib.platforms.linux;
    mainProgram = "team";
  };
}
