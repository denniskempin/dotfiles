# Repository Agent Instructions

For Hammerspoon-specific work, testing, and conventions, also read `configs/hammerspoon/AGENTS.md`.

## Pre-Rebuild Drift Check (macOS)

Run this check before `sudo darwin-rebuild switch` or any other apply of this flake, including a first install. Report findings and wait. Do not rebuild, install Nix, or change the system during the check.

Read `nix/darwin/default.nix`, `nix/darwin/homebrew.nix`, `nix/darwin/defaults.nix`, `nix/home/darwin.nix`, `nix/home/common/cli.nix`, `nix/home/common/links.nix`, and `nix/home/common/links-cli.nix` first. Drift already named in those files is known. Separate known drift from anything new.

1. **Apps.** Collect `CFBundleIdentifier` and short version from `*.app` under `/Applications` and `~/Applications`. Compare with `homebrew.casks` and `homebrew.masApps`. Flag casks with no app, apps with no declaration, and declared casks whose live version differs from `brew info --cask`.
2. **Homebrew.** Diff `brew leaves`, `brew list --cask`, and `brew tap` against `brews`, `casks`, and `nix-homebrew.taps` in the flake. `cleanup = "check"` fails the rebuild on extras.
3. **Session residue & daemons.** Compare login items (`osascript -e 'tell application "System Events" to get the path of every login item'`) and plists in `~/Library/LaunchAgents`, `/Library/LaunchAgents`, and `/Library/LaunchDaemons` with the comments in `nix/darwin/defaults.nix` and `docs/hardening-plan.md`.
4. **Config files & host hygiene.**
   - List text configs in `~/.config` (skip `node_modules`, plugin checkouts, `fish/fish_variables`, and `karabiner/automatic_backups`). A path that neither `nix/home/common/links.nix` nor `nix/home/common/links-cli.nix` links, and that no "left as machine state" comment names, is new drift. Dirty git files that are already linked are spec edits to commit, not machine drift.
   - Do **not** blindly skip `1Password` or `gh`: verify `~/.config/1Password/ssh/agent.toml` matches the symlink in `nix/home/common/links.nix` and verify `~/.config/gh/hosts.yml` is absent on the macOS host.
   - Check `~/.ssh/` (only expected config, public key, and `known_hosts` — no stray private keys or `authorized_keys`), `~/.local/bin/` (flag unmanaged binaries), and `~/.local/share/direnv/allow/` (should be empty or absent on macOS).

For each new finding, ask whether to adopt it into the flake or remove it from the machine. Rebuild only after those choices are made.
