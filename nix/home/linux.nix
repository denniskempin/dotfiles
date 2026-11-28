# Home configuration for standalone Linux workstations.
{ ... }:
{
  imports = [
    ./common/workstation.nix
    ./common/linux-base.nix
  ];
}
