# Standalone home-manager on a non-NixOS distro.
{ ... }:
{
  # targets.genericLinux.enable stays off: it pulls a duplicate pkgs.nix
  # closure for unused hm-session-vars.sh wiring.
  programs.home-manager.enable = true;
}
