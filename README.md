# Personal dotfiles

Configuration for macOS and Linux machines.

## Layout

- `configs/` has one directory per app, holding its config files under the
  names the app expects. Configs are mostly standalone and do not require Nix
  (except `configs/ssh/config`, which references the Nix-installed `sprite`
  path on macOS). [configs/README.md](configs/README.md) lists where each one
  goes.
- `nix/` installs packages and links `configs/` into place:
  - `nix/identity.nix` is the Nix source of truth for user identity and the
    SSH public key used across macOS and dev VMs (static files under `configs/`
    still hold matching defaults for non-Nix use).
  - `nix/home/` is home-manager config, with one top-level entry point per
    deployment type:
    - `darwin.nix` (macOS, including the `dev` CLI), `linux.nix` (Linux
      workstations), `dev-vm.nix` (isolated Linux dev VMs), and
      `devcontainer.nix` (devcontainers).
    - `common/` holds shared modules (`cli.nix`, `links-cli.nix`, `links.nix`,
      `git-signing.nix`, `linux-base.nix`, `workstation.nix`).
    - `dev-vm/` holds the standalone guest bash/sh scripts wrapped by
      `dev-vm.nix` (`selfcheck.sh`, `dev-sshd.sh`, `ensure-authorized-keys.sh`,
      `enable-vm-rust-analyzer.sh`).
  - `nix/darwin/` is nix-darwin config shared by every Mac: Homebrew, system
    defaults, and the user account.
  - `nix/hosts/` has one file per Mac with its hostname and state version.
- `scripts/` holds operational tooling:
  - `scripts/bootstrap-linux.sh` is the unified stage-0 Linux single-user Nix
    bootstrapper for `dev-vm-*` and `devcontainer-*` profiles (also invoked by
    `install.sh`).
  - `scripts/dev.py` implements the macOS `dev` CLI (installed via
    `nix/home/darwin.nix`) for attaching, provisioning, verifying, and launching
    ephemeral sandboxes (`dev [local|remote]`, `dev setup`, `dev verify`,
    `dev sandbox`).
  - `scripts/test_dev.py` holds the unit tests for `scripts/dev.py` (also run
    by `nix flake check`).
  - `scripts/upgrade-apps.sh` updates the pinned Homebrew taps in `flake.lock`,
    relinks them with `sudo darwin-rebuild switch`, and upgrades Homebrew
    formulae/casks and Mac App Store apps.
- `docs/` has the security architecture ([docs/security.md](docs/security.md))
  and the keybinding spec ([docs/keybindings.md](docs/keybindings.md)) covering
  Karabiner, Hammerspoon, OmniWM, and app shortcuts.

Every machine keeps this checkout at `~/dotfiles`. Run `git add` on new `.nix`
files first, because flakes only see files git tracks.

## Setup

macOS: add `nix/hosts/<hostname>.nix` and a matching line in `flake.nix`,
then run `sudo darwin-rebuild switch --flake ~/dotfiles`.

Linux workstations: install Nix with flakes enabled, then run
`nix run home-manager -- switch --flake ~/dotfiles`. Later switches can use
`home-manager switch --flake ~/dotfiles`. For a different user, home directory,
or architecture, add a `mkHome` entry in `flake.nix`. Fish plugins are pinned
and installed automatically via Nix (`pkgs.fishPlugins.*`).

Linux `dev-vm-*` and `devcontainer-*` profiles: `scripts/bootstrap-linux.sh`
bootstraps single-user Nix and applies `dev-vm-{aarch64,x86_64}` or
`devcontainer-{aarch64,x86_64}` with `--impure` (so `$USER` and `$HOME` resolve
from the guest environment; generic Linux workstations do not use this script).

Dev VMs (from macOS): use the `dev` CLI (`dev setup local`, `dev setup remote`,
`dev verify local --sign`, `dev local`, `dev remote`, `dev sandbox <name>`).
See [docs/security.md](docs/security.md) for the isolation architecture.

Without Nix: symlink the directories as listed in
[configs/README.md](configs/README.md) and install the apps yourself.

Devcontainers: point the devcontainers `dotfiles` feature at this repo. It
will automatically run [`install.sh`](install.sh), which delegates to
`scripts/bootstrap-linux.sh` to bootstrap single-user Nix and apply
`devcontainer-x86_64` or `devcontainer-aarch64` (`--impure`).

## Documentation

- Security architecture: [docs/security.md](docs/security.md)
- Key bindings: [docs/keybindings.md](docs/keybindings.md)
