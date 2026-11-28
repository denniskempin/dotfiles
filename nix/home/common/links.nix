# Links each directory under configs/ to where its app reads it. Keep
# configs/README.md in step: it lists the same destinations for installing
# without Nix. CLI links live in links-cli.nix so devcontainers can reuse them.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
  configs = "${config.home.homeDirectory}/dotfiles/configs";
  link = rel: config.lib.file.mkOutOfStoreSymlink "${configs}/${rel}";

  # Where Electron apps like VS Code keep per-user settings.
  appConfig = if isDarwin then "Library/Application Support" else ".config";
in
{
  imports = [
    ./links-cli.nix
    ./git-signing.nix
  ];

  home.file = {
    "${appConfig}/Code/User/settings.json".source = link "vscode/settings.json";
    "${appConfig}/Code/User/keybindings.json".source = link "vscode/keybindings.json";
  }
  // lib.optionalAttrs isDarwin {
    ".hammerspoon".source = link "hammerspoon";
    ".ssh/config".source = link "ssh/config";
    ".zshrc".source = link "zsh/zshrc";
  };

  # Apps that write state next to their config (Karabiner, OmniWM) get file
  # links; the rest get the whole directory.
  xdg.configFile = {
    "zed/settings.json".source = link "zed/settings.json";
  }
  // lib.optionalAttrs isDarwin {
    "1Password/ssh/agent.toml".source = link "1password/agent.toml";
    "ghostty".source = link "ghostty";
    "karabiner/karabiner.json".source = link "karabiner/karabiner.json";
    "omniwm/settings.toml".source = link "omniwm/settings.toml";
  };

  # Left as machine state in ~/.config: raycast, jj, and the unlinked
  # git/ignore.
}
