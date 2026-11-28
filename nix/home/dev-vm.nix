# Home configuration for isolated Linux dev VMs (OrbStack and Fly.io Sprites).
{
  config,
  pkgs,
  ...
}:
{
  imports = [
    ./cli.nix
    ./linux.nix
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
    docker-client
    mosh
    nodejs_22
    openssh
    python3
    tmux
  ];

  # Linux-safe git config using forwarded 1Password SSH_AUTH_SOCK via OpenSSH ssh-keygen
  # (rather than macOS op-ssh-sign) and including optional ~/.config/git/config.local.
  xdg.configFile."git/config".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/configs/git/config-vm";

  # Shared tmux config with OSC 52 clipboard passthrough and a stable SSH_AUTH_SOCK symlink.
  xdg.configFile."tmux/tmux.conf".text = ''
    set -g default-shell "${pkgs.fish}/bin/fish"
    set -g default-terminal "tmux-256color"
    set -as terminal-features ",xterm-256color:RGB,xterm-ghostty:RGB"
    set -g mouse on
    set -s set-clipboard on
    set -g history-limit 50000
    set -g escape-time 10
    set -g update-environment "DISPLAY SSH_ASKPASS SSH_AGENT_PID SSH_CONNECTION WINDOWID XAUTHORITY"
    set-environment -g SSH_AUTH_SOCK "$HOME/.ssh/ssh_auth_sock"
  '';

  # Maintain a stable SSH_AUTH_SOCK symlink on SSH logins without clobbering an active socket.
  # Must produce zero stdout/stderr so scp, VS Code Remote-SSH, and Zed SSH never break.
  home.file.".ssh/rc".text = ''
    if [ -S "''${SSH_AUTH_SOCK:-}" ] && [ "''${SSH_AUTH_SOCK}" != "''${HOME}/.ssh/ssh_auth_sock" ]; then
      if [ ! -S "''${HOME}/.ssh/ssh_auth_sock" ]; then
        ln -sf "''${SSH_AUTH_SOCK}" "''${HOME}/.ssh/ssh_auth_sock"
      fi
    fi
  '';

  # Block automatic lifecycle scripts (postinstall) across npm/pnpm inside the VM.
  home.file.".npmrc".text = ''
    ignore-scripts=true
  '';
}
