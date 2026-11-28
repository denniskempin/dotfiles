# Home configuration for the remote Fly.io Sprite workstation (dev-remote).
# No SSH server, no SSH agent forwarding, and no Git SSH commit signing.
# GitHub access uses the runtime Fly.io Sprites Connector environment, scoped
# to non-main branch pushes and Pull Request creation/editing (no PR merging).
{
  config,
  ...
}:
{
  imports = [
    ./common/dev-vm-base.nix
  ];

  # Git config without SSH signing, with an optional local include for connector overrides.
  xdg.configFile."git/config".text = ''
    [include]
    	path = ${config.home.homeDirectory}/dotfiles/configs/git/config

    [commit]
    	gpgsign = false

    # Optional per-sprite overrides (e.g. custom Sprites Connector gateway URLs).
    [include]
    	path = ~/.config/git/config.local
  '';
}
