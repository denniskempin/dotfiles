# Home configuration for devcontainers: CLI dev utilities and CLI configs only.
{ config, ... }:
{
  imports = [
    ./common/cli.nix
    ./common/linux-base.nix
    ./common/links-cli.nix
  ];

  # Link the signing-agnostic base Git config directly in devcontainers.
  xdg.configFile."git/config".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/configs/git/config";
}
