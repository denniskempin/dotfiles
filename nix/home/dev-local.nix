# Home configuration for the local isolated Linux dev VM (OrbStack dev-local).
# Uses Touch-ID-gated 1Password SSH agent forwarding and SSH commit signing.
{ pkgs, ... }:
{
  imports = [
    ./common/dev-vm-base.nix
    ./common/git-signing.nix
  ];

  home.packages = with pkgs; [
    openssh
  ];
}
