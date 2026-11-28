# Home configuration for macOS (nix-darwin).
{ pkgs, ... }:
let
  identity = import ../identity.nix;

  devCli = pkgs.writers.writePython3Bin "dev" { doCheck = false; } (
    builtins.readFile ../../scripts/dev.py
  );
in
{
  imports = [
    ./common/workstation.nix
  ];

  # The 1Password CLI comes from programs._1password in nix/darwin.
  home.packages = [
    devCli
    pkgs.nerd-fonts.monaspace
  ];

  # Public key only (never private) so configs/ssh/config can enforce IdentitiesOnly yes.
  home.file.".ssh/id_ed25519_1password.pub".text = "${identity.sshPublicKey}\n";
}
