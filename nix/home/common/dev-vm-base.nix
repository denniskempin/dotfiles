# Shared Home Manager baseline for isolated Linux dev VMs (OrbStack dev-local
# and Fly.io Sprites dev-remote).
{
  lib,
  pkgs,
  ...
}:
let
  devVmSelfcheck = pkgs.writeShellScriptBin "dev-vm-selfcheck" ''
    export PATH="$HOME/.nix-profile/bin:/nix/var/nix/profiles/default/bin:${
      lib.makeBinPath (
        with pkgs;
        [
          coreutils
          gh
          git
          openssh
        ]
      )
    }:$PATH"
    exec ${pkgs.bash}/bin/bash ${../dev-vm/selfcheck.sh} "$@"
  '';
in
{
  imports = [
    ./cli.nix
    ./linux-base.nix
    ./links-cli.nix
  ];

  home.packages = with pkgs; [
    # Rust toolchain and helpers moved off the macOS host.
    cargo-deny
    cargo-nextest
    cargo-vet
    kache
    rustup
    sccache
    trunk

    # Dev VM utilities.
    devVmSelfcheck
    docker-client
    mosh
    nodejs_22
    python3
  ];
}
