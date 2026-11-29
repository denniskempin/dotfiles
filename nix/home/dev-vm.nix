# Home configuration for the local isolated Linux dev VM (OrbStack dev-vm).
# Uses Touch-ID-gated 1Password SSH agent forwarding and SSH commit signing.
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
    exec ${pkgs.bash}/bin/bash ${./dev-vm/selfcheck.sh} "$@"
  '';
in
{
  imports = [
    ./common/cli.nix
    ./common/linux-base.nix
    ./common/links-cli.nix
    ./common/git-signing.nix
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
    openssh
    python3
  ];

  # Pin GitHub's official SSH host keys so non-interactive `git clone git@github.com:...`
  # verifies github.com without TOFU prompts while keeping ~/.ssh/known_hosts writable.
  home.file.".ssh/known_hosts_github".text = ''
    github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
    github.com ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBEmKSENjQEezOmxkZMy7opKgwFB9nkt5YRrYMjNuG5N87uRgg6CLrbo5wAdT/y6v0mKV0U2w0WZ2YB/++Tpockg=
  '';

  home.file.".ssh/config".text = ''
    Host github.com
      UserKnownHostsFile ~/.ssh/known_hosts_github ~/.ssh/known_hosts
  '';
}
