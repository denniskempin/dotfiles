# Links each directory under configs/ to where its app reads it. Keep
# configs/README.md in step: it lists the same destinations for installing
# without Nix. CLI links live in links-cli.nix; macOS-only links live in darwin.nix.
{
  config,
  pkgs,
  ...
}:
let
  configs = "${config.home.homeDirectory}/dotfiles/configs";
  link = rel: config.lib.file.mkOutOfStoreSymlink "${configs}/${rel}";

  # Where Electron apps like VS Code keep per-user settings.
  appConfig =
    if pkgs.stdenv.hostPlatform.isDarwin then "Library/Application Support" else ".config";
in
{
  imports = [
    ./links-cli.nix
    ./git-signing.nix
  ];

  home.file = {
    "${appConfig}/Code/User/settings.json".source = link "vscode/settings.json";
    "${appConfig}/Code/User/keybindings.json".source = link "vscode/keybindings.json";
  };

  # Apps that write state next to their config (gh) get file links; the
  # rest get the whole directory.
  xdg.configFile = {
    "gh/config.yml".source = link "gh/config.yml";
    "zed/settings.json".source = link "zed/settings.json";
  };

  # Left as machine state in ~/.config: raycast, jj, and the unlinked
  # git/ignore.
}
