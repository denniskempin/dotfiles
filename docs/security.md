# System & Supply-Chain Security Architecture

This document describes the high-level security model, architectural boundaries, and key decisions governing how this system protects personal data and host integrity against software supply-chain compromises.

> For the concrete audit findings, migration tasks, and verification commands, see [hardening-plan.md](hardening-plan.md).

---

## 1. Threat Model & Security Goal

* **Primary Threat (In Scope):** Opportunistic, wide-ranging supply-chain compromises in developer tooling and extensions—such as malicious `npm`/`npx` `postinstall` scripts, compromised Rust `build.rs` or proc-macros (triggered on build or IDE file open), trojanized Python/Go/OCI packages, compromised editor/Obsidian/Raycast/shell plugins, prompt-injected AI coding agents, or poisoned third-party binary caches.
* **Security Goal:** **Blast-radius containment.** Even if arbitrary code executes inside a project, package manager, language server, or AI coding agent, it must not be able to:
  * Read personal files (`~/Documents`, iCloud Drive `PKM` vault).
  * Exfiltrate host browser cookies or active personal sessions.
  * Harvest SSH keys, cloud credentials, or personal 1Password vaults.
  * Silently pivot back into `~/dotfiles` to backdoor future macOS rebuilds.
* **Out of Scope:** Targeted nation-state zero-days and physical device theft (mitigated at the platform baseline by FileVault, SIP, Gatekeeper, and Touch ID `sudo`).

---

## 2. Core Architectural Decisions

```mermaid
flowchart LR
    Host["macOS Host (Personal + Thin Clients)<br/>Safari · 1Password · Obsidian · Ghostty · Thin VS Code / Zed<br/>Guarded by: App Firewall + TCC · Planned: LuLu + BlockBlock"]

    subgraph Source["Single Source of Truth: ~/dotfiles"]
        Flake["flake.nix + nix/identity.nix (darwin + dev-vm-aarch64 / dev-vm-x86_64)"]
        Boot["scripts/bootstrap-linux.sh + nix/home/dev-vm.nix"]
        Cli["scripts/dev.py (macOS dev CLI via nix/home/darwin.nix)"]
    end

    subgraph Local["Local Persistent VM: OrbStack (--isolated)"]
        Orb["Ubuntu 24.04 aarch64 (dev-local)<br/>Dynamic RAM reclaim · Containers<br/>NO /mnt/mac · NO host.orb.internal · Zero secrets on disk"]
    end

    subgraph Remote["Remote Workstation & Burners: Fly.io Sprites"]
        Sprite["Firecracker microVMs (x86_64 · ext4 NVMe)<br/>dev-remote (persistent + CoW checkpoints)<br/>sandbox-* (ephemeral burners · ForwardAgent no)"]
    end

    Host -->|"Remote-SSH / Zed SSH (ForwardAgent yes + Touch ID)"| Orb
    Host -->|"sprite exec dev-sshd (ForwardAgent yes + Touch ID)"| Sprite
    Source -->|"HTTPS read-only clone + single-user Nix"| Orb
    Source -->|"HTTPS read-only clone + single-user Nix"| Sprite
    Orb <-->|"Git / jj push-pull ONLY (no live FS sync)"| Sprite
```

### 1. Thin-Client macOS Host (Zero Local Dev State)
The macOS host is reserved for personal workflows and thin remote clients: **no** language toolchains (`rustup`, `node`, `go`, `cargo`), **no** local AI coding daemons, and **no** plaintext dev credentials (`antigravity-cli` in `nix/home/common/cli.nix` is kept as an intentional host thin-client CLI exception). Final evacuation of legacy software repos from host `~/workspace` is **Planned** (see [hardening-plan.md](hardening-plan.md) for the personal/KiCad separation checklist). Editors (`VS Code` and `Zed`) run on macOS purely as UI shells connecting over SSH to language servers, debuggers, and formatters inside isolated VMs.

### 2. Three-Tier Compute & Isolation Model
Workloads are separated by trust and permanence:
* **macOS Host (High Trust, Personal):** Personal apps, 1Password, Safari, Obsidian, and thin-client terminals/editors.
* **Local Persistent VM (`dev-local` via OrbStack `--isolated`):** Primary day-to-day local Linux environment (`Ubuntu 24.04 aarch64`) chosen for Apple Silicon memory efficiency (dynamic RAM reclaim) and container support. Every VM is created with `--isolated` to strictly disable `/mnt/mac` host mounts, SSH agent forwarding, `host.orb.internal` host-loop access, and USB/audio/serial passthrough.
* **Remote Workstation & Ephemeral Burners (Fly.io Sprites):** Hardware-isolated Firecracker microVMs (`x86_64`) with persistent `ext4` NVMe storage, scale-to-zero hibernation, and sub-second copy-on-write checkpoints:
  * `dev-remote` serves as a persistent remote workstation with golden baseline checkpoints (`sprite checkpoint create` / `restore`).
  * `sandbox-*` sprites (launched via `dev sandbox <name>`) serve as disposable burners for auditing unfamiliar repos, running `npx` CLIs, or running autonomous AI agents (`claude`, `opencode`) with wide tool permissions.

### 3. One-Way Dotfiles Trust & Git-Only State Movement
* **Read-only configuration propagation:** Both `dev-local` and `dev-remote` run the exact same unified stage-0 Nix bootstrapper (`scripts/bootstrap-linux.sh`, also shared with `install.sh` for devcontainers) and Home Manager closure (`nix/home/dev-vm.nix`), drawing user identity and SSH public key material from `nix/identity.nix` and cloning `~/dotfiles` over **read-only HTTPS**. VMs never receive write credentials to `~/dotfiles`, preventing a compromised VM from backdooring host configuration.
* **Guest helpers & VM-side editor settings:** `nix/home/dev-vm.nix` installs dedicated guest helpers (`~/.local/libexec/dev-sshd` and `~/.nix-profile/bin/dev-vm-selfcheck`), layers platform-specific Git SSH signing onto the shared `configs/git/config`, and writes VM-side VS Code machine settings that re-enable `rust-analyzer` `buildScripts`/`procMacro` inside the isolated VM while keeping them disabled on the macOS host.
* **No live bidirectional file sync:** Code moves between `dev-local` and `dev-remote` strictly via `git` or `jj` push/pull. Live file-sync tools are avoided so poisoned `.git/hooks`, `build.rs`, or `.envrc` files cannot silently replicate across environments.

### 4. Declarative, Pinned Supply Chain
* **OS & Packages:** macOS configuration, Homebrew taps/casks, and CLI/VM packages are declaratively managed via `nix-darwin`, `home-manager`, and `nix-homebrew` with versions pinned in `flake.lock` (`mutableTaps = false`, `homebrew.onActivation.cleanup = "check"`).
* **Root Cache & Plugin Pinning:** The root `nix-daemon` explicitly sets `substituters = [ "https://cache.nixos.org" ]` and `trusted-substituters = [ ]` in `nix/darwin/default.nix` (no third-party binary caches). Shell plugins (`fishPlugins.*`) are pinned through Nix rather than fetched mutably at runtime.
* **Sprite Nix Sandbox Trade-Off:** Inside Fly.io Sprites (`dev-remote`), single-user Nix runs with `sandbox = false` because the microVM runtime does not allow nested Nix build sandboxes; the Firecracker VM boundary and read-only dotfiles clone remain the primary containment controls.
* **Controlled Updates:** Background auto-updaters are suppressed declaratively: `system.defaults.CustomUserPreferences` in `nix/darwin/defaults.nix` disables Sparkle checks/updates for the 6 Sparkle casks (`Contexts`, `OrbStack`, `Hammerspoon`, `Karabiner-Elements`, `Marta`, `TopNotch`); Ghostty sets `auto-update = off`; Zed sets `"auto_update": false`; VS Code sets `"update.mode": "none"` and `"extensions.autoUpdate": false`; and Obsidian plugin auto-updates are disabled. Community plugins follow a **7–14 day soak period** before manual updates.

---

## 3. Credential, Identity & Browser Isolation

* **No Plaintext Keys on Disk:** SSH private keys live inside 1Password rather than `~/.ssh/id_*`. Host SSH operations use 1Password's SSH agent, constrained by an explicit `~/.config/1Password/ssh/agent.toml` allowlist and **per-request Touch ID** confirmation.
* **Selective, Touch-ID-Gated SSH Agent Forwarding (`ForwardAgent yes` on Trusted Dev VMs Only):**
  * `ForwardAgent no` remains the global default (`Host *`) and applies to all untrusted hosts and ephemeral `sandbox-*` burner Sprites.
  * `dev-local` and `dev-remote` receive the forwarded 1Password `SSH_AUTH_SOCK` (`ForwardAgent yes`, `IdentitiesOnly yes`, and `IdentityFile ~/.ssh/id_ed25519_1password.pub` in `configs/ssh/config`).
  * **1Password Agent Socket Scope Note:** 1Password exposes every vault listed in `~/.config/1Password/ssh/agent.toml` over a single `agent.sock`, and `configs/1password/agent.toml` currently lists both `Personal` and `Dev VM`. `IdentitiesOnly yes` and `IdentityFile ~/.ssh/id_ed25519_1password.pub` in `configs/ssh/config` pin **host login authentication only** and do **not** filter keys visible over `ForwardAgent yes` — a forwarded session still speaks to that same `agent.sock`, with **per-request Touch ID** gating every signing or authentication operation. For strict vault-level SSH key isolation, remove `Personal` from `configs/1password/agent.toml` so only `Dev VM` is exposed to the agent.
  * Both Git SSH authentication and commit signing (`commit.gpgsign = true` layered by Home Manager onto shared `configs/git/config` using `user.signingkey` and `allowed_signers` from `nix/identity.nix` via OpenSSH `ssh-keygen`) use the forwarded agent directly. No PATs, signing private keys, or 1Password Service Account tokens are written to VM disk—so commodity supply-chain malware cannot silently exfiltrate credentials, and any unexpected agent request triggers a macOS Touch ID prompt.
  * `dev remote` attaches via `ssh dev-remote` (running unprivileged `~/.local/libexec/dev-sshd` over `sprite exec --no-port-forward` — no daemon, `sudo`, or listening port) rather than `sprite console` so `SSH_AUTH_SOCK` forwarding works in interactive SSH shells.
* **Vault & Credential Compartmentalization:**
  * Personal and financial logins/secrets stay in the `Personal` 1Password vault and are never written to VMs (no 1Password Service Account tokens or CLI sessions exist inside VMs). Because `configs/1password/agent.toml` currently exposes both `Personal` and `Dev VM` on `agent.sock`, SSH keys in `Personal` remain reachable through the Touch-ID-gated forwarded agent unless `Personal` is removed from `agent.toml`.
  * Cloud/cluster credentials (`kubeconfig`, `npm`, `cargo`, `aws`, `gcloud`) are kept off the macOS host and placed only inside the specific VM that requires them (preferring short-lived OIDC/exec auth).
* **Browser & TCC Compartmenting:**
  * **Safari** is reserved exclusively for high-trust personal sessions (banking, email, iCloud, 1Password, personal Google).
  * **Chrome** (clean profile, minimal extensions) is used for dev previews and documentation.
  * **Least-privilege TCC:** Terminals, editors, Obsidian, and Raycast do not hold Full Disk Access. Hammerspoon's `hs.ipc` bridge is disabled so unprivileged host processes cannot drive UI/keystrokes through its Accessibility/Input Monitoring grants.

---

## 4. Host OS, Network & Application Hardening

* **Platform Baseline:** FileVault, System Integrity Protection (SIP), Gatekeeper, and Touch ID `sudo` remain enabled.
* **Inbound & Outbound Network Controls:**
  * **macOS Application Firewall & Stealth Mode** are enabled declaratively (`nix/darwin/defaults.nix`), and local AI HTTP servers/URL handlers (`opencode serve`, `crit _serve`, Claude URL Handler) are disabled. AirPlay Receiver / AirDrop (`ControlCenter`) is kept enabled intentionally (matching [hardening-plan.md](hardening-plan.md)), protected by the Application Firewall.
  * **Outbound Firewall (`LuLu`) *(Planned)*:** Will block outbound internet entirely for local-only apps (`Obsidian`, `Hammerspoon`, `OmniWM`, `Karabiner-Elements`) and prompt on unexpected outbound connections from host CLI tools (`curl`, `python3`, `node`, shells).
  * **Persistence Monitoring (`BlockBlock`) *(Planned)*:** Will alert on any new `LaunchAgents`, `LaunchDaemons`, or Login Items.
* **Safe Host Execution Defaults:**
  * System and Nix paths take precedence over user-writable `PATH` directories in both Fish (`configs/fish/conf.d/00-paths.fish`, `configs/fish/config.fish`) and Bash (`configs/bash/bashrc`) so mutable binaries cannot shadow `git`, `ssh`, or `op`.
  * Host `direnv` shell hook is disabled on macOS (`configs/fish/config.fish` skips `direnv hook fish` on `Darwin`, keeping `direnv` active only inside Linux VMs) rather than using `direnv.toml` (whose `[whitelist]` auto-executes matching `.envrc` files).
  * Inside bootstrapped `dev-local` and `dev-remote` VMs (`nix/home/dev-vm.nix`), `~/.npmrc` sets `ignore-scripts=true` to block automatic `postinstall` execution (this does not apply automatically to bare `sandbox-*` burner Sprites).
* **Minimalist Host Apps:**
  * **Editors:** Cursor is excluded; VS Code enforces Workspace Trust, disables automatic tasks, disables app and extension auto-updates (`"update.mode": "none"`, `"extensions.autoUpdate": false`), disables automatic port forwarding (`"remote.autoForwardPorts": false`, `"remote.restoreForwardedPorts": false`), disables local `rust-analyzer` build scripts/proc-macros (re-enabled inside VMs by `nix/home/dev-vm.nix` machine settings), and auto-installs extensions only inside remote SSH targets (`remote.SSH.defaultExtensions`). Zed operates strictly as a remote SSH client and keeps `rust-analyzer` build scripts and proc-macros disabled globally unless overridden per-project (`.zed/settings.json`).
  * **Obsidian & Raycast:** Plugins/extensions are audited and minimized; `obsidian-git` is retired so Obsidian's Electron process never invokes host `git` or network operations (iCloud Drive handles sync via macOS's `bird` daemon).

---

## 5. Lifecycle & Recovery ("Cattle, Not Pets")

Developer VMs are treated as disposable, reproducible environments rather than irreplaceable pets, managed from macOS through the `dev` CLI (`scripts/dev.py`, installed via `nix/home/darwin.nix`):
* **Attach & Work:** `dev [local|remote]` connects directly to `dev-local` or `dev-remote` over SSH (`ForwardAgent yes`).
* **Ephemeral Burners:** `dev sandbox <name> [--keep]` launches a disposable Fly.io Sprite burner without agent forwarding, verifies private URL authentication (`Auth: sprite`), and auto-destroys the sprite on exit unless `--keep` is passed.
* **Fast Rollback:** Before risky dependency installs or agent runs on `dev-remote`, a checkpoint is taken (`sprite checkpoint create`) for sub-second rollback (`sprite restore`).
* **Clean Recreation & Verification:** Both `dev-local` and `dev-remote` can be destroyed, rebuilt, and verified with a single command (`dev setup <local|remote> [--recreate] [--sync-local]`, or `dev verify <local|remote> [--sign]`, which invokes `~/.nix-profile/bin/dev-vm-selfcheck` on the guest), and are refreshed on a regular quarterly cadence to clear accumulated state.
