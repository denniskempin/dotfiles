# macOS Supply-Chain Hardening Plan

Comprehensive, layered plan to isolate development workflows from personal host data against wide-ranging supply-chain compromises.

---

## 1. Threat Model, Hardware Baseline & Target Architecture

### Threat Model
* **In scope (primary threat):** Opportunistic, wide-ranging software supply-chain compromises in development dependencies and extensions—malicious `npm`/`npx` `postinstall` scripts, compromised Rust `build.rs` or proc-macros triggered on build or file open (`rust-analyzer`), trojanized Python/Go/OCI packages, compromised Obsidian/Raycast/Cursor/VS Code/Fisher plugins, prompt-injected AI coding agents, or poisoned third-party Nix binary caches.
* **Goal:** Even if arbitrary code executes inside a project, package manager, build tool, or AI coding agent, it **cannot** read personal files (`~/Documents`, iCloud Drive `PKM` vault), exfiltrate host browser cookies/sessions, steal SSH/signing keys or personal 1Password vaults, or silently pivot back into `~/dotfiles` to backdoor future macOS rebuilds.
* **Out of scope:** Targeted nation-state zero-days and physical device theft (FileVault, SIP, Gatekeeper, and Touch ID `sudo` are already enabled).

### Hardware & OS Baseline
* **Machine:** MacBook Pro (`Denniss-MacBook-Pro`, Apple Silicon `arm64`, 10 cores, **16 GB unified memory**)
* **OS:** macOS 27.0.1 (`26A434`), declaratively managed via `nix-darwin` + `home-manager` + `nix-homebrew` in `~/dotfiles`

### Target Architecture

```mermaid
flowchart LR
    Host["macOS Host (Personal Data + Thin Clients Only)<br/>Safari · 1Password · Obsidian · Ghostty · Thin VS Code / Zed<br/>Guarded by: App Firewall + LuLu + BlockBlock + TCC"]

    subgraph Source["Single Source of Truth: ~/dotfiles"]
        Flake["flake.nix + nix/identity.nix (dev-vm-aarch64 / dev-vm-x86_64)"]
        Boot["scripts/bootstrap-linux.sh + nix/home/dev-vm.nix"]
        Cli["scripts/dev.py (macOS dev CLI via nix/home/darwin.nix)"]
    end

    subgraph Local["Local Persistent VM: OrbStack (--isolated)"]
        Orb["Ubuntu 24.04 aarch64 (dev-local)<br/>Dynamic RAM reclaim · Docker/Podman<br/>NO /mnt/mac · NO host.orb.internal · Zero secrets on disk"]
    end

    subgraph Remote["Remote Workstation & Burners: Fly.io Sprites"]
        Sprite["Firecracker microVMs (x86_64 · ext4 NVMe)<br/>dev-remote (persistent + checkpoints)<br/>sandbox-* (ephemeral burners · ForwardAgent no)"]
    end

    Host -->|"Remote-SSH / Zed SSH (ForwardAgent yes + Touch ID)"| Orb
    Host -->|"sprite exec dev-sshd (ForwardAgent yes + Touch ID)"| Sprite
    Source -->|"HTTPS read-only clone + single-user Nix"| Orb
    Source -->|"HTTPS read-only clone + single-user Nix"| Sprite
    Orb <-->|"Git / jj push-pull ONLY (no live FS sync)"| Sprite
```

### Core Architectural Principles
1. **macOS Host = Personal Data + Thin Clients Only:** Zero `~/workspace`, zero Rust/Node/Go/Python toolchains, zero plaintext SSH keys or dev tokens, and host editors limited to thin **VS Code** (`Remote-SSH` / `Flyio.sprites-for-vscode`) and **Zed** (native SSH remote development) connecting to remote VMs.
2. **Local Persistent VM = OrbStack (`--isolated`, Ubuntu 24.04 `aarch64`):** Gives the best 16 GB RAM ergonomics via dynamic memory reclaim and replaces `docker-desktop`, while `--isolated` disables host `/mnt/mac` mounts, host SSH agent forwarding, `host.orb.internal`, and USB/audio/serial passthrough.
3. **Remote Persistent Workstation + Burners = Fly.io Sprites (`x86_64`):** Hardware-isolated Firecracker microVMs with persistent `ext4` NVMe storage, scale-to-zero hibernation, and instant copy-on-write checkpoints (`sprite checkpoint create` / `sprite restore`) for safe experimentation and autonomous AI agents (`claude`, `opencode`).
4. **Identical Environments via `~/dotfiles`:** Both `dev-local` (`dev-vm-aarch64`) and `dev-remote` (`dev-vm-x86_64`) run the exact same `scripts/bootstrap-linux.sh` + `nix/home/dev-vm.nix` Home Manager closure (sharing identity/SSH public key from `nix/identity.nix`), while VS Code auto-installs `remote.SSH.defaultExtensions` (with VM-side machine settings re-enabling `rust-analyzer` `buildScripts`/`procMacro`) and Zed runs its remote server/LSPs directly inside each VM over SSH.
5. **One-Way Dotfiles Trust & Git-Only Sync:** Both VMs clone `~/dotfiles` over **read-only HTTPS** (never given write credentials to `~/dotfiles`), and state moves between `dev-local` and `dev-remote` strictly via `git`/`jj` push/pull—never live bidirectional file sync (which would replicate poisoned `.git/hooks`, `build.rs`, or `.envrc` files).

---

## 2. System Audit Summary (Observed Baseline)

### Already Strong
* **Declarative OS & Pinned Homebrew:** `flake.nix` and `nix/darwin/default.nix` pin `homebrew-core` and `homebrew-cask` in `flake.lock` with `mutableTaps = false`.
* **Platform Protections:** FileVault (`On`), SIP (`enabled`), Gatekeeper (`assessments enabled`), and Touch ID `sudo` (`security.pam.services.sudo_local.touchIdAuth = true`) are active.
* **Auto-Update Hygiene:** `nix/home/darwin.nix` disables Sparkle background auto-updates for `Contexts`, `Hammerspoon`, `Karabiner-Elements`, `Marta`, and `TopNotch`; `Ghostty` sets `auto-update = off`.
* **Partial Credential Hygiene:** `configs/git/config` + Home Manager uses 1Password's `op-ssh-sign` on macOS; `~/.ssh/config` defaults `Host *` to 1Password's `agent.sock`; `gh` uses Keychain (`plaintext_oauth=False`); Docker uses `credsStore=osxkeychain`.
* **VS Code Host Footprint:** Only 4 extensions installed (`remote-ssh`, `remote-ssh-edit`, `remote-explorer`, `ayu`).

### Exposures to Remediate

| Severity | Surface | Current State Observed | Risk |
| :--- | :--- | :--- | :--- |
| **Critical** | **Host Dev Toolchains & `PATH`** | `~/workspace` on host; `nix/home/default.nix` installs `rustup`, `trunk`, `sccache`, `kache`, `cargo-*`; `~/.cargo/bin` has **29 binaries**; `~/.local/bin` has **12 binaries** (`fig`, `lvim`, `node`, `claude`, `cursor-agent`, etc.); `~/.npm/_npx` cache present; `configs/fish/config.fish` **prepends** (`-P`) `~/go/bin`, `~/.cargo/bin`, `~/.local/bin` ahead of Nix/system paths; `direnv` has **5** allowed `.envrc` entries. | Compromised crates (`build.rs` / proc-macros), `npx` scripts, or `.envrc` execute as `denniskempin` on host and can shadow `git`/`ssh`/`op` via `PATH` precedence. |
| **Critical** | **Local AI Daemons & URL Handlers** | `opencode serve --service` listening on `127.0.0.1:49374`; `crit _serve` on `127.0.0.1:62660`; `~/Applications/Claude Code URL Handler.app` present; `~/.claude.json` and `~/.claude/settings.json` are `0644`. | Localhost listeners and URL handlers run with full host user access; browser/SSRF or prompt injection pivots straight into host files. |
| **High** | **Hammerspoon IPC Bridge** | `configs/hammerspoon/init.lua` loads `require("hs.ipc")`. | Hammerspoon holds Accessibility & Input Monitoring TCC permissions; `hs.ipc` lets any unprivileged host process drive UI/keystrokes via `hs -c`. |
| **High** | **Plaintext Keys & `ForwardAgent`** | `~/.ssh/id_rsa`, `~/.ssh/id_rsa_devc`, `~/.ssh/authorized_keys`, and `~/.kube/config` on disk; `~/.ssh/config` sets `ForwardAgent yes` (`Host sres.devpod`) and `Include ~/.orbstack/ssh/config` + `Include "gitpod/config"`. | Infostealers immediately harvest on-disk keys/`kubeconfig`; `ForwardAgent yes` exposes host SSH signing to remote/VM environments. |
| **High** | **Obsidian Vault (`PKM` in iCloud)** | Restricted Mode **OFF**; **8** enabled plugins (`obsidian-git`, `cm-editor-syntax-highlight-obsidian`, `obsidian-kanban`, `battery-indicator`, `obsidian-style-settings`, `periodic-notes`, `key-promoter`, `helix-motions`); **14** plugin dirs on disk (**7** disabled leftovers: `advanced-random-note`, `calendar`, `helix`, `obsidian-minimal-settings`, `obsidian-outliner`, `obsidian-tasks-plugin`, `readwise-official`). | Unsandboxed Electron/Node.js execution inside iCloud Drive; `obsidian-git` runs host `git` + network operations from plugin JS. |
| **High** | **Raycast Extensions** | **26** community extensions + `node_modules` in `~/.config/raycast/extensions` (including third-party `1password by khasbilegt`, `apple-notes`, `cursor-agents`, `raycast-gemini`, `perplexity`, `browser-tabs`, `safari`, `google-chrome`, `firefox-tabs`, `zen-browser`, `aerospace`, `bunch`). | Third-party JS/Node bundles running unsandboxed on host; community `1password` and browser/notes integrations are high-value targets. |
| **Medium** | **Cursor Extensions & IDE Settings** | Cursor is installed on host with **28** extensions in `~/.cursor/extensions` (`rust-analyzer`, `vscode-lldb`, `prettier`, `shell-format`, `shellcheck`, `retroassembler`, etc.) plus `cursor`/`cursor-agent` in `~/.local/bin`; `configs/vscode/settings.json` enables `go.toolsManagement.autoUpdate`, `chat.mcp.gallery.enabled`, and `geminicodeassist.updateChannel: dogfood`. | Cursor adds unnecessary host-side extension/agent surface (to be **removed completely**); VS Code auto-update/MCP settings allow unreviewed background updates and local proc-macro execution. |
| **Medium** | **Nix / Homebrew / LaunchDaemon Drift** | `nix/darwin/default.nix` trusts `https://devenv.cachix.org` in root `nix-daemon`; `nix/darwin/homebrew.nix` has `cleanup = "none"`; duplicate `~/Applications/Visual Studio Code.app`; orphaned root `LaunchDaemons` (`dev.orbstack.OrbStack.privhelper.plist`, `com.microsoft.*`, `com.adobe.acc.installer.v2.plist`, `us.zoom.*`) and `ninja.kunobi.kache.plist`; unpinned `fisher` plugins + `thefuck`. | Compromised third-party Nix cache runs as `root`; `cleanup = "none"` allows un-declared daemons (`opencode`, `crit`) to persist. |
| **Medium** | **Host Network Exposure** | macOS Application Firewall is **disabled** (`State = 0`), Stealth Mode is **off**, and `ControlCenter` (AirPlay Receiver) listens on `*:5000` and `*:7000`. | Unfiltered inbound local listeners and no outbound exfiltration visibility. |

---

## 3. Hardening Tasks by Layer

### Layer 1: Host OS & `~/dotfiles` Quick Hardening
- [x] **Disable Hammerspoon IPC in `configs/hammerspoon/init.lua`:** Commented out `require("hs.ipc")` and reloaded Hammerspoon (`hs -c` disabled).
- [x] **Remove third-party root Nix cache in `nix/darwin/default.nix`:** Removed `https://devenv.cachix.org` and `trusted-public-keys` from `nix.settings` so `nix-daemon` trusts only `cache.nixos.org`.
- [x] **Enable macOS Application Firewall & Stealth Mode in `nix/darwin/defaults.nix`:**
  ```nix
  networking.applicationFirewall = {
    enable = true;
    enableStealthMode = true;
    blockAllIncoming = false;
  };
  ```
- [x] **Close unnecessary network listeners:** Kept AirDrop / AirPlay Receiver enabled by choice; protected by macOS Application Firewall.
- [x] **Stop host AI daemons & clean unmanaged apps/daemons:**
  - Stopped `opencode serve --service` and `crit _serve` (verified no longer listening).
  - Deleted `~/Applications/Claude Code URL Handler.app` and the duplicate unmanaged `~/Applications/Visual Studio Code.app`.
  - Locked down permissions on leftover Claude configs (`chmod 600 ~/.claude.json ~/.claude/settings.json`).
  - Unloaded and removed orphaned `/Library/LaunchDaemons/com.microsoft.*` plists (keeping `us.zoom.*`, `com.adobe.acc.installer.v2.plist`, and `dev.orbstack.OrbStack.privhelper.plist` for installed/planned apps).
- [x] **Restore Homebrew cleanup enforcement:** Ran pre-rebuild drift check, uninstalled `thefuck` and `docker-desktop`, set `homebrew.onActivation.cleanup = "check"` in `nix/darwin/homebrew.nix`, and applied `darwin-rebuild switch --flake ~/dotfiles`.
- [x] **Fix `$PATH` precedence & stale integrations in `configs/fish/config.fish` & `configs/bash/bashrc`:**
  - Switched `fish_add_path` to `-P -a -m` in `configs/fish/config.fish` and fixed `configs/bash/bashrc` so Nix comes first, then Homebrew, then existing system `$PATH`, and mutable user paths (`$HOME/local/depot_tools`, `$HOME/.local/bin`, `$HOME/.cargo/bin`) are only appended at the end.
  - Removed stale Docker Desktop, Windsurf, LM Studio, and OrbStack shell-init blocks from `configs/fish/config.fish`.
- [x] **Disable `direnv` hook on host:** Cleared `~/.local/share/direnv/allow/*`, removed `configs/direnv/direnv.toml` (since `[whitelist]` auto-executes matching `.envrc` files rather than restricting paths), and disabled `direnv hook fish` on macOS (`Darwin`) in `configs/fish/config.fish` while keeping `direnv` active inside Linux VMs.
- [x] **Pin Fish plugins via Nix:** Replaced `configs/fish/fish_plugins` (and `thefuck`) with Nix-pinned `pkgs.fishPlugins.{fzf-fish,colored-man-pages,grc,plugin-git,fish-you-should-use}` loaded via `fish/conf.d/10-nix-plugins.fish`.

---

### Layer 2: Credentials, SSH Keys, Tokens & Browser/TCC Isolation
- [x] **Eliminate plaintext SSH private keys on host:**
  - Verified `~/.ssh/id_rsa*` are absent and imported key is stored in 1Password (`Personal` + `Dev` vaults); deleted `~/.ssh/authorized_keys` from disk.
- [x] **Enforce `ForwardAgent no` globally with selective Touch-ID-gated forwarding for dev VMs:**
  - `configs/ssh/config` (`nix/home/links.nix`) removes legacy `ForwardAgent yes` (`Host sres.devpod`), removes `Include "gitpod/config"` and `Include ~/.orbstack/ssh/config`, enforces `ForwardAgent no` on `Host *` and LAN hosts, and enables `ForwardAgent yes`, `IdentitiesOnly yes`, and `IdentityFile ~/.ssh/id_ed25519_1password.pub` strictly on `Host dev-local` and `Host dev-remote` (backed by 1Password per-request Touch ID so VMs hold zero static credentials on disk).
- [x] **Harden 1Password SSH Agent:**
  - Created `configs/1password/agent.toml` (linked to `~/.config/1Password/ssh/agent.toml` via Home Manager) listing `Personal` and `Dev VM` vaults; `Personal SSH Key (ED25519)` is active via `agent.sock` and per-request Touch ID is enabled.
  - *(Note: 1Password exposes all vaults listed in `agent.toml`—currently `Personal` and `Dev VM`—on one `agent.sock`. `IdentitiesOnly yes` + `IdentityFile ~/.ssh/id_ed25519_1password.pub` in `configs/ssh/config` pins **host login authentication only** and does **not** filter keys visible over `ForwardAgent yes`; per-request Touch ID gates every operation. If strict vault-level SSH key separation is desired later, remove `Personal` from `configs/1password/agent.toml` so only `Dev VM` is exposed.)*
- [x] **Separate `Dev VM` 1Password Vault (no persistent VM tokens):**
  - Created the separate `Dev VM` vault in 1Password (kept personal/financial credentials strictly in `Personal`). Persistent GitHub PATs, on-disk signing keys, and 1Password Service Account tokens were retired in favor of Touch-ID-gated `SSH_AUTH_SOCK` forwarding (`ForwardAgent yes` on `dev-local` / `dev-remote` only).
- [x] **Eliminate static cloud & package tokens from host:**
  - Deleted `~/.kube` and logged out `gh` CLI on host; verified `~/.aws`, `~/.config/gcloud`, `~/.npmrc`, `~/.pypirc`, `~/.cargo/credentials*`, `~/.netrc`, and `~/.git-credentials` are absent on host.
- [x] **Browser & TCC compartmenting:**
  - Reserve **Safari** (`1Password for Safari` + `Wipr 2`) exclusively for personal high-trust sessions (banking, email, iCloud, 1Password web, personal Google).
  - Use **Chrome** (clean profile, minimal/zero extensions) only for dev previews and documentation.
  - Audited macOS Full Disk Access (`Ghostty`, `Visual Studio Code`, `Zed`, `Obsidian`, `Raycast` without FDA; confirmed external access to `~/Library/Mobile Documents/.../PKM` returns `Operation not permitted`).

---

### Layer 3: Host Application Hardening (Obsidian, Raycast, Editors)

#### Obsidian (`~/Library/Mobile Documents/com~apple~CloudDocs/Files/PKM`)
- [x] **Delete disabled plugin remnants:** Removed the 7 unused plugin directories under `PKM/.obsidian/plugins/` (`advanced-random-note`, `calendar`, `helix`, `obsidian-minimal-settings`, `obsidian-outliner`, `obsidian-tasks-plugin`, `readwise-official`).
- [x] **Retire `obsidian-git`:** Uninstalled `obsidian-git`; relying on iCloud Drive for sync (never syncing `.obsidian/plugins/` from an external Git remote).
- [x] **Minimize & freeze remaining plugins:** Audited remaining plugins, turned off auto-updates, and adopted a **7–14 day** wait before manual updates.
- [ ] **Block `Obsidian.app` network access (in Layer 5):** Deny outbound connections for `Obsidian.app` in LuLu—iCloud sync happens via macOS's `bird` daemon, so Obsidian itself needs zero direct internet access.

#### Raycast (`~/.config/raycast/extensions`)
- [x] **Remove community 1Password extension:** Removed all community extensions from `~/.config/raycast/extensions` (use official `1Password.app` Quick Access shortcut instead).
- [x] **Prune high-privilege & unused extensions:** Verified `~/.config/raycast/extensions` has zero third-party extensions remaining (only the `node_modules` symlink to `Raycast.app`).

#### Cursor Removal & Thin-Client Editors (VS Code + Zed)
- [x] **Remove Cursor completely:**
  - Removed `"cursor"` from `homebrew.casks` in `nix/darwin/homebrew.nix` and uninstalled Cursor via `brew uninstall --cask --force cursor`.
  - Removed the Cursor config symlink from `nix/home/links.nix` and deleted `configs/cursor/`.
  - Deleted host state and binaries: `~/.cursor`, `~/Library/Application Support/Cursor`, Cursor caches/preferences/saved state, `~/.local/share/cursor-agent`, and `~/.local/bin/{cursor,cursor-agent,agent,node}`.
- [x] **Keep VS Code as a hardened thin client (`configs/vscode/settings.json`):**
  - Verified host extensions remain minimal (`ms-vscode-remote.remote-ssh`, `ms-vscode-remote.remote-ssh-edit`, `ms-vscode.remote-explorer`, `teabyii.ayu`).
  - Removed legacy ChromiumIDE, Gemini Code Assist dogfood, and Tabnine settings, and enforced strict security & remote defaults in `configs/vscode/settings.json`:
    ```jsonc
    "security.workspace.trust.enabled": true,
    "security.workspace.trust.startupPrompt": "always",
    "task.allowAutomaticTasks": "off",
    "update.mode": "none",
    "extensions.autoUpdate": false,
    "go.toolsManagement.autoUpdate": false,
    "chat.mcp.gallery.enabled": false,
    "rust-analyzer.cargo.buildScripts.enable": false,
    "rust-analyzer.procMacro.enable": false,
    "remote.autoForwardPorts": false,
    "remote.restoreForwardedPorts": false,
    "remote.autoForwardPortsSource": "output",
    "remote.SSH.defaultExtensions": [
      "rust-lang.rust-analyzer",
      "vadimcn.vscode-lldb",
      "tamasfe.even-better-toml",
      "esbenp.prettier-vscode",
      "timonwong.shellcheck",
      "yzhang.markdown-all-in-one"
    ]
    ```
    *(Note: `rust-analyzer` disabled-buildScripts/procMacro defaults protect you if a local folder is ever opened on host; `nix/home/dev-vm.nix` writes VM-side VS Code machine settings that re-enable `buildScripts` and `procMacro` inside `dev-local` and `dev-remote`.)*
- [x] **Add and harden Zed as a thin SSH client (`nix/darwin/homebrew.nix` + `configs/zed/settings.json`):**
  - Added `"zed"` to `homebrew.casks` in `nix/darwin/homebrew.nix`, created `configs/zed/settings.json` (`"auto_update": false`, telemetry off, `rust-analyzer` `buildScripts`/`procMacro` off on host), wired it into `nix/home/links.nix`, and activated via `sudo darwin-rebuild switch --flake ~/dotfiles` (`/Applications/Zed.app` installed and `~/.config/zed/settings.json` linked). Use Zed strictly via native SSH remote development against `dev-local` and `dev-remote`.

---

### Layer 4: Unified Dev VM Infrastructure (`~/dotfiles` + OrbStack + Fly.io Sprites)

#### A. Shared `~/dotfiles` VM Configuration
- [x] **Centralize identity in `nix/identity.nix`:**
  - Single source of truth for user identity and SSH public key shared across macOS (`links.nix`), dev VMs (`dev-vm.nix`), and host SSH (`~/.ssh/id_ed25519_1password.pub`).
- [x] **Create `nix/home/dev-vm.nix`:**
  - Imports `./cli.nix`, `./linux.nix`, `./links-cli.nix`.
  - Moved Rust and dev packages (`rustup`, `cargo-deny`, `cargo-nextest`, `cargo-vet`, `kache`, `sccache`, `trunk`) out of host `nix/home/default.nix` into `dev-vm.nix`, plus `docker-client`, `mosh`, `nodejs_22`, `openssh`, and `python3`.
  - Generates `~/.config/git/config` including shared `configs/git/config` and layering VM-safe SSH signing (`user.signingkey` from `nix/identity.nix` over forwarded `SSH_AUTH_SOCK` via OpenSSH `ssh-keygen`, without macOS `op-ssh-sign`, plus optional `~/.config/git/config.local` override).
  - Installs guest helpers (`~/.local/libexec/dev-sshd`, `~/.nix-profile/bin/dev-vm-selfcheck`), `~/.npmrc` (`ignore-scripts=true`), and VM-side VS Code machine settings re-enabling `rust-analyzer` `buildScripts`/`procMacro`.
- [x] **Add dual-architecture VM targets in `flake.nix`:**
  - Added `mkDevVm` (`dev-vm-aarch64` for OrbStack and `dev-vm-x86_64` for Fly.io Sprites) using `--impure` `$USER`/`$HOME` resolution.
- [x] **Create `scripts/bootstrap-linux.sh` (unified stage-0 Linux Nix bootstrapper shared with `install.sh`):**
  - Installs base apt packages (`curl`, `git`, `xz-utils`), clones `~/dotfiles` over **read-only HTTPS**, purges any legacy on-disk VM credentials, installs single-user Nix (`--no-daemon`) trusting only `cache.nixos.org`, applies the requested Home Manager target (`dev-vm-${arch}` or `devcontainer-${arch}`), and installs the `stable` Rust toolchain for dev VMs.
- [x] **Retire persistent VM secret seeding in favor of Touch-ID-gated `SSH_AUTH_SOCK` forwarding:**
  - Removed persistent PAT, Service Account token, and on-disk signing key seeding so commodity supply-chain compromises inside a VM have zero static secrets to exfiltrate.
- [x] **Install unified macOS `dev` CLI (`scripts/dev.py` via `nix/home/darwin.nix`):**
  - `dev [local|remote]` connects directly to `dev-local` (`ssh dev-local`) or `dev-remote` (`ssh dev-remote` running unprivileged `~/.local/libexec/dev-sshd` over `sprite exec --no-port-forward`).
  - `dev setup <local|remote> [--recreate] [--sync-local]`: single-command create/start -> `scripts/bootstrap-linux.sh` -> verify pipeline (plus baseline checkpoint on newly created Sprites, with `--sync-local` for testing local uncommitted dotfiles).
  - `dev verify <local|remote> [--sign]`: runs host-side SSH/agent checks and invokes `~/.nix-profile/bin/dev-vm-selfcheck` on the guest (checking login bash, Nix toolchain, isolation, zero persistent secrets on disk, Git SSH signing config, and forwarded `SSH_AUTH_SOCK`; `--sign` tests live Touch-ID-gated commit signing).
  - `dev sandbox <name> [--keep]`: creates/opens a disposable Fly.io Sprite burner (`ForwardAgent no`, verifies private `sprite` URL auth, and auto-destroys on exit unless `--keep` is passed).

#### B. Local Persistent VM — OrbStack (`--isolated`)
- [x] **Swap `docker-desktop` for `orbstack` in `nix/darwin/homebrew.nix`** (`orbstack` installed via Homebrew and declared in `homebrew.nix` with Sparkle auto-update disabled via `system.defaults.CustomUserPreferences` in `nix/darwin/defaults.nix`).
- [x] **Create an explicitly isolated Ubuntu 24.04 ARM64 VM:**
  ```bash
  orb create --isolated -u denniskempin ubuntu:noble dev-local
  ```
  - `--isolated` enforces: **no `/mnt/mac` host filesystem mount**, **no SSH agent forwarding**, **no `host.orb.internal` host-loop access**, and **no USB/audio/serial passthrough**.
  - **Rule:** Never create a non-isolated OrbStack machine (`--isolated` on every VM).
- [x] **Bootstrap `dev-local` (`dev setup local` -> `scripts/bootstrap-linux.sh`):**
  - Bootstrapped `dev-local` cleanly with single-user Nix, `dev-vm-aarch64`, `openssh-server`, and `rustc 1.100.1`.
  - [x] Switched `dev-local` from seeded on-disk secrets to forwarded Touch-ID-gated `SSH_AUTH_SOCK` (`ForwardAgent yes`).
- [x] **Configure selective SSH entry in `~/.ssh/config`:**
  *(Added `Host dev-local` -> `dev-local.orb.local` and `Host dev-remote` -> `sprite exec --no-port-forward` + unprivileged `~/.local/libexec/dev-sshd` with `ForwardAgent yes`, `IdentitiesOnly yes`, and `IdentityFile ~/.ssh/id_ed25519_1password.pub` in `configs/ssh/config`, keeping `ForwardAgent no` on `Host *`.)*
  *(Use `dev-local` in VS Code `Remote-SSH` or Zed's SSH remote dialog—VS Code's `remote.SSH.defaultExtensions` installs extensions automatically inside `dev-local`, VM-side machine settings re-enable `rust-analyzer` `buildScripts`/`procMacro`, and Zed downloads its remote server inside `dev-local`.)*
- [ ] **Evacuate host dev state into `dev-local`:**
  - **CAUTION:** `~/workspace` currently holds personal/non-code directories (**`Wedding Photos`**, **`archive`**, **`pkm`**) and hardware **`keyboards`** KiCad libraries used by host KiCad. Move `Wedding Photos`, `archive`, `pkm`, and KiCad libraries out to `~/Pictures` / `~/Documents` first—**never blindly `rm -rf ~/workspace`!**
  - [x] Removed host toolchains & background daemons (`~/.cargo`, `~/.rustup`, `~/.npm`, `~/.codeium`, `~/.local/share/uv`, `~/.local/bin/{claude,fig,lvim,zmk}`, and `ninja.kunobi.kache.plist`).
  - [ ] Review/archive dirty & unpushed repos in `~/workspace` (`emu/Mesen2` ahead 1 + dirty, `emu/SNES`, `emu/snes-test-roms`, `emu/ProcessorTests`, `keyboards/*`), then delete only the evacuated software repos.

#### C. Remote Workstation & Ephemeral Burners — Fly.io Sprites (`sprites.dev`)
- [x] **Install & authenticate the `sprite` CLI on macOS:**
  - [x] Declared `pkgs.sprite` (`v0.0.1-rc48`, `UPGRADE_CHECK=false`) in `nix/home/default.nix` and removed the local `~/.local/bin/sprite` binary.
  - [x] Authenticated via `sprite login`.
- [x] **Provision the persistent remote workstation (`dev-remote`):**
  ```bash
  dev setup remote
  ```
  - Confirmed Sprite HTTP URL visibility stays **private / authenticated** (`Auth: sprite`).
  - Bootstrapped identically via `scripts/bootstrap-linux.sh` (`x86_64` -> `dev-vm-x86_64`, `rustc 1.100.1`).
  - Uses forwarded Touch-ID-gated `SSH_AUTH_SOCK` over `ssh dev-remote` (unprivileged `~/.local/libexec/dev-sshd` via `sprite exec --no-port-forward`, with zero persistent secrets on disk and no background `sshd` daemon).
- [x] **Take an immediate golden checkpoint:**
  ```bash
  sprite checkpoint create -s dev-remote
  ```
  - Checkpoint `v3` (`Post-bootstrap dev-vm-x86_64 baseline`) created; restoring a clean baseline takes <1 second via `sprite restore -s dev-remote v3`.
- [ ] **Connect editors & terminals identically to `dev-local`:**
  - **Terminal:** `dev remote` (`ssh dev-remote` via `sprite exec --no-port-forward` + unprivileged `~/.local/libexec/dev-sshd`) opens an interactive shell with `ForwardAgent yes` (`sprite console` / `sprite exec` remain available for non-agent admin access).
  - **VS Code & Zed:** `configs/ssh/config` tunnels unprivileged `~/.local/libexec/dev-sshd` via `sprite exec --no-port-forward` (`ForwardAgent yes`) so **both** VS Code (`Remote-SSH`, auto-installing `remote.SSH.defaultExtensions`) and **Zed** (native SSH remote development) connect identically to `dev-local` and `dev-remote`. Verify live editor connections in both apps (optionally install `Flyio.sprites-for-vscode` in VS Code as well).
- [ ] **Use ephemeral burner Sprites for high-risk tasks:**
  - Whenever auditing an unfamiliar repo, running `npx` CLIs, or letting `claude` / `opencode` run autonomously with wide tool approval (`ForwardAgent no` on burners; private `sprite` URL auth is verified automatically, and the sprite is destroyed automatically on exit unless `--keep` is passed):
    ```bash
    dev sandbox task1
    # work / run agent / push branch — auto-destroys sandbox-task1 on exit
    # pass --keep to retain the sprite, then clean up with: sprite destroy sandbox-task1
    ```

#### D. Recreation & Hygiene Playbook
- [x] **Recreate `dev-local` cleanly (~3–5 min):**
  ```bash
  dev setup local --recreate
  ```
- [x] **Recreate `dev-remote` cleanly (~3–5 min):**
  - Restore your clean baseline via `sprite restore -s dev-remote v3`, or run `dev setup remote --recreate`.

---

### Layer 5: Host Outbound Firewall & Persistence Monitoring
- [ ] **Install `LuLu` (or `Little Snitch`) & `BlockBlock` via `nix/darwin/homebrew.nix`:**
  - Add `"lulu"` (open-source application-level outbound firewall) and `"blockblock"` (real-time persistence monitor for new `LaunchAgents`/`LaunchDaemons`/Login Items) to `homebrew.casks`.
- [ ] **Apply baseline LuLu outbound block rules:**
  - **Block outbound internet completely:** `Obsidian.app`, `Hammerspoon.app`, `OmniWM.app`, `Karabiner-Elements`.
  - **Default prompt mode:** Require explicit approval for unexpected outbound connections from `curl`, `python3`, `node`, or shells on the macOS host.

---

## 4. Recommended Implementation Order

Execute in this sequence to get the biggest risk reduction immediately without disrupting your daily workflow:

1. **Phase 1 — Host Quick Wins & `~/dotfiles` Hygiene (~30 min)**
   - Comment out `require("hs.ipc")` in `configs/hammerspoon/init.lua`.
   - Remove `devenv.cachix.org` in `nix/darwin/default.nix`; enable `networking.applicationFirewall` in `nix/darwin/defaults.nix` (AirPlay Receiver / AirDrop kept enabled by choice, protected by the Application Firewall).
   - Stop `opencode serve` and `crit _serve`, uninstall undeclared formulae, delete `~/Applications/Claude Code URL Handler.app` and duplicate `~/Applications/Visual Studio Code.app`, `chmod 600 ~/.claude*`, clean orphaned `/Library/LaunchDaemons`.
   - Fix `$PATH` append order and stale lines in `configs/fish/config.fish` and `configs/bash/bashrc`, disable host `direnv` hook on macOS, migrate Fisher plugins to Nix, run the drift check, restore `cleanup = "check"` in `nix/darwin/homebrew.nix`, and run `sudo darwin-rebuild switch --flake ~/dotfiles`.
2. **Phase 2 — Credential & Secret Lockdown (~30–45 min)**
   - Import and delete `~/.ssh/id_rsa` and `~/.ssh/id_rsa_devc`; delete `~/.ssh/authorized_keys`.
   - Remove `ForwardAgent yes` and `gitpod`/`orbstack` auto-includes from `~/.ssh/config`.
   - Configure `~/.config/1Password/ssh/agent.toml` + per-request Touch ID; enforce `ForwardAgent no` on `Host *` with selective `ForwardAgent yes`, `IdentitiesOnly yes`, and `IdentityFile ~/.ssh/id_ed25519_1password.pub` on `dev-local` / `dev-remote`; audit Safari vs. Chrome separation and TCC Full Disk Access.
3. **Phase 3 — Host App Hardening & Editor Cleanup (~30 min)**
   - Delete the 7 unused Obsidian plugin dirs and retire `obsidian-git`.
   - Remove Raycast's `1password by khasbilegt`, `cursor-agents`, and other unused/high-privilege Raycast extensions.
   - Remove Cursor completely (`homebrew.nix`, `nix/home/links.nix`, `configs/cursor/`, `~/.cursor`, `~/Library/Application Support/Cursor`, `~/.local/bin/cursor*`).
   - Add `"zed"` to `nix/darwin/homebrew.nix` + `configs/zed/settings.json` (`"auto_update": false`), and harden `configs/vscode/settings.json` (`"extensions.autoUpdate": false`, `remote.SSH.defaultExtensions`, stale legacy settings removed).
4. **Phase 4 — Build Shared VM Flake & Unified Tooling (~1 hour)**
   - Add `nix/identity.nix`, `nix/home/dev-vm.nix` (guest helpers, layered Git signing, VM-side VS Code machine settings), `dev-vm-aarch64` + `dev-vm-x86_64` in `flake.nix`, `scripts/bootstrap-linux.sh` (shared with `install.sh`), and `scripts/dev.py` (macOS-only `dev` CLI via `nix/home/darwin.nix`).
5. **Phase 5 — Stand Up OrbStack (`--isolated`) + Fly.io Sprites & Evacuate Host (~1–2 hours)**
   - Replace `docker-desktop` with `orbstack`; create, bootstrap, and verify `dev-local` (`dev setup local`).
   - Install `sprite` CLI; create, bootstrap, verify, and checkpoint `dev-remote` (`dev setup remote`, plus `~/.local/libexec/dev-sshd` SSH config for VS Code & Zed).
   - Move personal/non-code dirs (`Wedding Photos`, `archive`, `pkm`) and KiCad libraries out of `~/workspace`, review/archive dirty repos, re-clone software repos into VMs, and remove only the evacuated software repos (host `~/.kube`, `~/.cargo`, `~/.rustup`, `~/.npm`, `~/.codeium`, unmanaged `~/.local/bin`, and `ninja.kunobi.kache.plist` are already removed).
6. **Phase 6 — Outbound Firewall & Ongoing Cadence (~30 min + ongoing)**
   - Install and configure `LuLu` + `BlockBlock` via `nix/darwin/homebrew.nix`.
   - **Ongoing habits:** Wait 7–14 days before updating Obsidian/Raycast/editor plugins; run risky repos or autonomous agents only in ephemeral Sprites (`dev sandbox <name>`); refresh `dev-local` and `dev-remote` cleanly once a quarter.

---

## 5. Verification Checklist

Run these checks after completing the rollout to confirm every boundary holds:

### macOS Host Checks
- [x] **Firewall & Listeners:**
  ```bash
  /usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate   # Verified: Firewall is enabled. (State = 1)
  /usr/libexec/ApplicationFirewall/socketfilterfw --getstealthmode   # Verified: Firewall stealth mode is on
  /usr/sbin/lsof -iTCP -sTCP:LISTEN -n -P                            # Verified: no opencode/crit (AirDrop/ControlCenter kept enabled by choice)
  ```
- [x] **SSH & Credential Hygiene:**
  ```bash
  # Verified: no id_rsa* or authorized_keys in ~/.ssh; ForwardAgent no on Host * (yes only on dev-local/dev-remote with IdentitiesOnly yes); ~/.kube, ~/.npmrc, ~/.pypirc, ~/.cargo absent on host
  ```
- [x] **Homebrew & Nix Hygiene:**
  ```bash
  # Verified: darwin-rebuild switch with cleanup = "check" passed and devenv cache removed from /etc/nix/nix.conf
  ```
- [ ] **Editors & Obsidian:**
  - [x] Cursor completely removed (`ls /Applications/Cursor.app ~/.cursor ~/.local/bin/cursor* 2>&1` all absent) and Obsidian plugins cleaned by user.
  - [ ] Verify VS Code and Zed both connect cleanly to `dev-local` and `dev-remote` over SSH (`Remote-SSH` / native Zed SSH) with `rust-analyzer` running inside the VMs, not on macOS.

### OrbStack (`dev-local`) Isolation Checks (Run *Inside* `dev-local`)
- [x] **Zero host mounts:** `ls /mnt/mac` fails (`No such file or directory`).
- [x] **Zero OrbStack auto-forwarding:** `env | grep SSH_AUTH_SOCK` returns nothing in `orb -m dev-local` non-SSH sessions, while `ssh dev-local` forwards Touch-ID-gated 1Password `SSH_AUTH_SOCK`.
- [x] **Host loop blocked:** `curl -s --max-time 2 http://host.orb.internal` fails / does not resolve.
- [x] **Zero persistent secrets & Nix parity:** `npm config get ignore-scripts` prints `true`; `which cargo rustc hx` resolves inside Nix/VM paths; `git config --get gpg.ssh.program` is unset; `~/dotfiles` uses `https://`; no static PATs, signing keys, or service-account tokens exist on disk (`dev verify local --sign`, which executes `~/.nix-profile/bin/dev-vm-selfcheck`).

### Fly.io Sprites (`dev-remote`) Checks
- [x] **Checkpoint exists:** `sprite checkpoint list -s dev-remote` shows clean post-bootstrap baseline checkpoint `v3` (`Post-bootstrap dev-vm-x86_64 baseline`).
- [x] **Dotfiles read-only:** `git -C ~/dotfiles remote -v` uses `https://`.
- [x] **SSH agent forwarding & zero disk secrets:** `dev verify remote --sign` passes with Touch-ID-gated commit signing and zero static tokens on disk.
