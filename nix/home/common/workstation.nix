# Home configuration for main systems (thin-client macOS host and workstations).
# Language toolchains and build helpers live in dev-local.nix / dev-remote.nix.
{ pkgs, ... }:
{
  imports = [
    ./cli.nix
    ./links.nix
  ];

  home.packages = [
    pkgs.sprite
  ];
}
