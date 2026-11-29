# App configs

Each directory holds one app's config, named as the app expects. To install
one by hand, symlink it to the destination below. Home Manager makes the same
links across `nix/home/common/links.nix`, `nix/home/common/links-cli.nix`,
`nix/home/darwin.nix`, `nix/home/dev-local.nix`, `nix/home/dev-remote.nix`, and `nix/home/devcontainer.nix`; keep them in step.

Where an app writes its own state next to the config, only the files are
linked, not the directory.

| Directory | Destination | Platforms |
| --- | --- | --- |
| `1password/agent.toml` | `~/.config/1Password/ssh/agent.toml`, file only | macOS |
| `bash/bashrc` | `~/.bashrc`. Starts fish for interactive shells | all |
| `fish/config.fish`, `fish/conf.d/00-paths.fish` | `~/.config/fish/`, files only (`00-paths.fish` linked directly; Home Manager's `programs.fish` sources `config.fish`) | all |
| `gh/config.yml` | `~/.config/gh/config.yml`, file only (`git_protocol: ssh`). `hosts.yml` stays local; dev VMs and devcontainers use `gh`'s built-in defaults (`https`) | macOS, Linux (main) |
| `ghostty/` | `~/.config/ghostty` | macOS |
| `git/config` | Shared base Git config (linked directly in devcontainers and without Nix); Home Manager on macOS, Linux workstations (`common/links.nix`), and `dev-local` (`dev-local.nix`) imports `nix/home/common/git-signing.nix` to generate `~/.config/git/config` including it and layering SSH signing (`[gpg]`/`[commit]`, `user.signingkey` and `allowed_signers` from `nix/identity.nix`, macOS `op-ssh-sign`, and optional `config.local`); `dev-remote` (`dev-remote.nix`) includes it without signing. Remove any `~/.gitconfig` | all |
| `hammerspoon/` | `~/.hammerspoon`. See `hammerspoon/AGENTS.md` for tests | macOS |
| `helix/` | `~/.config/helix` | all |
| `karabiner/karabiner.json` | `~/.config/karabiner/karabiner.json`, file only | macOS |
| `nvim/` | `~/.config/nvim` | all |
| `omniwm/settings.toml` | `~/.config/omniwm/settings.toml`, file only | macOS |
| `ssh/config` | `~/.ssh/config`, file only. Expects `~/.ssh/id_ed25519_1password.pub` (written by `nix/home/darwin.nix`) | macOS |
| `starship/starship.toml` | `~/.config/starship.toml` | all |
| `vscode/settings.json`, `vscode/keybindings.json` | `~/Library/Application Support/Code/User/` (macOS) or `~/.config/Code/User/` (Linux) | macOS, Linux (main) |
| `zed/settings.json` | `~/.config/zed/settings.json`, file only | macOS, Linux (main) |
| `zsh/zshrc` | `~/.zshrc`. Starts fish for interactive macOS shells | macOS |
