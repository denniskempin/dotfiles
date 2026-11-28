# Home configuration for the remote Fly.io Sprite workstation (dev-remote).
# No SSH server, no SSH agent forwarding, and no Git SSH commit signing.
# GitHub access uses the Fly.io Sprites `github-git` custom_api connector
# (Git smart-HTTP only: Contents R/W, no PRs/Workflows/Admin, dotfiles blocked).
{
  config,
  lib,
  ...
}:
let
  identity = import ../identity.nix;
  dotfilesPrefix = lib.removeSuffix ".git" identity.dotfilesHttpsRepo;
  gitGatewayUrl = "https://api.sprites.dev/v1/gateway/custom_api/3-QfdHdehfCKypWRNrG6bg/";
in
{
  imports = [
    ./common/dev-vm-base.nix
  ];

  # Git config without SSH signing; routes GitHub remotes through the Sprites
  # `github-git` gateway while keeping ~/dotfiles on direct read-only HTTPS
  # (longest-prefix insteadOf wins).
  xdg.configFile."git/config".text = ''
    [include]
    	path = ${config.home.homeDirectory}/dotfiles/configs/git/config

    [commit]
    	gpgsign = false

    [url "${gitGatewayUrl}"]
    	insteadOf = https://github.com/
    	insteadOf = git@github.com:

    [url "${dotfilesPrefix}"]
    	insteadOf = ${dotfilesPrefix}

    # Optional per-sprite overrides.
    [include]
    	path = ~/.config/git/config.local
  '';
}
