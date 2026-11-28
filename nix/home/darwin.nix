# Home configuration for macOS (nix-darwin).
{ config, pkgs, ... }:
let
  identity = import ../identity.nix;
  configs = "${config.home.homeDirectory}/dotfiles/configs";
  link = rel: config.lib.file.mkOutOfStoreSymlink "${configs}/${rel}";

  devCli = pkgs.writers.writePython3Bin "dev" { doCheck = false; } (
    builtins.readFile ../../scripts/dev.py
  );
in
{
  imports = [
    ./common/workstation.nix
  ];

  # The 1Password CLI comes from programs._1password in nix/darwin.
  home.packages = [
    devCli
    pkgs.nerd-fonts.monaspace
  ];

  home.file = {
    ".hammerspoon".source = link "hammerspoon";
    ".ssh/config".source = link "ssh/config";
    # Public key only (never private) so SSH configs can reference it if needed.
    ".ssh/id_ed25519_1password.pub".text = "${identity.sshPublicKey}\n";
    ".zshrc".source = link "zsh/zshrc";
  };

  # Apps that write state next to their config (Karabiner, OmniWM) get file
  # links; the rest get the whole directory.
  xdg.configFile = {
    "1Password/ssh/agent.toml".source = link "1password/agent.toml";
    "ghostty".source = link "ghostty";
    "karabiner/karabiner.json".source = link "karabiner/karabiner.json";
    "omniwm/settings.toml".source = link "omniwm/settings.toml";
  };
}
