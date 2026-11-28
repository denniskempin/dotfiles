# Home configuration for isolated Linux dev VMs (OrbStack and Fly.io Sprites).
{
  lib,
  pkgs,
  ...
}:
let
  identity = import ../identity.nix;

  devVmSelfcheck = pkgs.writeShellScriptBin "dev-vm-selfcheck" ''
    export PATH="$HOME/.nix-profile/bin:/nix/var/nix/profiles/default/bin:${
      lib.makeBinPath (
        with pkgs;
        [
          coreutils
          curl
          findutils
          gnugrep
          jq
          openssh
        ]
      )
    }:$PATH"
    export DEV_VM_FULL_NAME=${lib.escapeShellArg identity.fullName}
    export DEV_VM_EMAIL=${lib.escapeShellArg identity.email}
    export DEV_VM_SSH_PUBLIC_KEY=${lib.escapeShellArg identity.sshPublicKey}
    export DEV_VM_SSH_PUBLIC_KEY_BODY=${lib.escapeShellArg identity.sshPublicKeyBody}
    export DEV_VM_DOTFILES_REPO=${lib.escapeShellArg identity.dotfilesHttpsRepo}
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

  # Ensure ~/.ssh/authorized_keys is a regular mode-600 file containing the host's public key.
  home.activation.ensureAuthorizedKeys = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [ ! -v DRY_RUN ]; then
      PATH="${
        lib.makeBinPath (
          with pkgs;
          [
            coreutils
            gnugrep
          ]
        )
      }:$PATH" \
        DEV_VM_SSH_PUBLIC_KEY=${lib.escapeShellArg identity.sshPublicKey} \
        DEV_VM_SSH_PUBLIC_KEY_BODY=${lib.escapeShellArg identity.sshPublicKeyBody} \
        ${pkgs.bash}/bin/bash ${./dev-vm/ensure-authorized-keys.sh}
    fi
  '';

  # Remove image-default ~/.gitconfig (e.g. Fly.io Sprites) and any stale
  # ~/.ssh/ssh_auth_sock symlink left over from earlier setups.
  home.activation.cleanupLegacyState = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [ ! -v DRY_RUN ]; then
      rm -f "$HOME/.gitconfig" "$HOME/.ssh/ssh_auth_sock"
    fi
  '';

  # Enable rust-analyzer build scripts and proc macros inside the isolated VM
  # for VS Code Remote-SSH sessions, preserving any existing Machine settings.
  home.activation.enableVmRustAnalyzer = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [ ! -v DRY_RUN ]; then
      PATH="${
        lib.makeBinPath (
          with pkgs;
          [
            coreutils
            jq
          ]
        )
      }:$PATH" \
        ${pkgs.bash}/bin/bash ${./dev-vm/enable-vm-rust-analyzer.sh}
    fi
  '';

  # Inetd-mode SSH daemon wrapper for Fly.io Sprites (and other proxy-based VMs).
  home.file.".local/libexec/dev-sshd" = {
    executable = true;
    text = ''
      #!/bin/sh
      PATH="${pkgs.openssh}/bin:$PATH" exec ${pkgs.bash}/bin/bash ${./dev-vm/dev-sshd.sh} "$@"
    '';
  };

  # Block automatic lifecycle scripts (postinstall) across npm/pnpm inside the VM.
  home.file.".npmrc".text = ''
    ignore-scripts=true
  '';
}
