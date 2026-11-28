# Shared Git SSH signing layer for main systems (macOS, Linux workstations)
# and dev VMs. Devcontainers link configs/git/config directly without signing.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  identity = import ../../identity.nix;
  isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
  signingKey = if isDarwin then identity.sshPublicKey else "key::${identity.sshPublicKey}";
  sshProgramLine = lib.optionalString isDarwin "\tprogram = /Applications/1Password.app/Contents/MacOS/op-ssh-sign\n";
in
{
  xdg.configFile."git/allowed_signers".text = "${identity.email} ${identity.sshPublicKey}\n";

  xdg.configFile."git/config".text = ''
    [include]
    	path = ${config.home.homeDirectory}/dotfiles/configs/git/config

    [user]
    	signingkey = ${signingKey}

    [gpg]
    	format = ssh

    [gpg "ssh"]
    ${sshProgramLine}	allowedSignersFile = ${config.home.homeDirectory}/.config/git/allowed_signers

    [commit]
    	gpgsign = true

    # Optional per-machine overrides (e.g. disabling commit.gpgsign).
    [include]
    	path = ~/.config/git/config.local
  '';
}
