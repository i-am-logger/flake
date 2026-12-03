{ lib, writeShellApplication, jq, ripgrep, coreutils, findutils, gnused, gawk }:

# prompt-terms: a UserPromptSubmit hook that looks up a message's uncommon words where the team keeps
# its knowledge (HOOK1, decisions/0296 Changes 12-03). writeShellApplication runs shellcheck at build.
writeShellApplication {
  name = "prompt-terms";
  runtimeInputs = [ jq ripgrep coreutils findutils gnused gawk ];
  text = builtins.readFile ./prompt-terms.sh;
  meta = {
    description = "UserPromptSubmit hook: where the team's docs, decisions and memory name a prompt's uncommon terms";
    platforms = lib.platforms.unix;
    mainProgram = "prompt-terms";
  };
}
