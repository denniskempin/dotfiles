#!/usr/bin/env bash
# Guest verification script for isolated Linux dev VMs (OrbStack and Fly.io Sprites).
# Invoked via the Home Manager wrapper `dev-vm-selfcheck`, which exports the
# DEV_VM_* identity variables and prepends Nix tool paths to PATH.
set -euo pipefail

: "${DEV_VM_FULL_NAME:?DEV_VM_FULL_NAME must be set}"
: "${DEV_VM_EMAIL:?DEV_VM_EMAIL must be set}"
: "${DEV_VM_SSH_PUBLIC_KEY:?DEV_VM_SSH_PUBLIC_KEY must be set}"
: "${DEV_VM_SSH_PUBLIC_KEY_BODY:?DEV_VM_SSH_PUBLIC_KEY_BODY must be set}"
: "${DEV_VM_DOTFILES_REPO:?DEV_VM_DOTFILES_REPO must be set}"

run_non_ssh=0
run_ssh=0
run_sign=0
allow_local_dotfiles=0

for arg in "$@"; do
  case "$arg" in
    --non-ssh)
      run_non_ssh=1
      ;;
    --ssh)
      run_ssh=1
      ;;
    --sign)
      run_ssh=1
      run_sign=1
      ;;
    --allow-local-dotfiles)
      allow_local_dotfiles=1
      ;;
    -h|--help)
      echo "Usage: dev-vm-selfcheck [--non-ssh] [--ssh] [--sign] [--allow-local-dotfiles]"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

if [ "$run_non_ssh" -eq 0 ] && [ "$run_ssh" -eq 0 ] && [ "$run_sign" -eq 0 ]; then
  run_non_ssh=1
fi

failures=0
pass() {
  printf '[PASS] %s\n' "$1"
}
fail() {
  printf '[FAIL] %s\n' "$1"
  failures=$((failures + 1))
}

if [ "$run_non_ssh" -eq 1 ]; then
  # 1. Toolchain binaries and rustc execution.
  nix_path="$(command -v nix 2>/dev/null || true)"
  case "$nix_path" in
    "$HOME/.nix-profile/bin/nix"|/nix/var/nix/profiles/default/bin/nix)
      pass "nix resolves in Nix profile ($nix_path)"
      ;;
    *)
      fail "nix expected under Nix profile, got '$nix_path'"
      ;;
  esac

  for bin in hx fish gh delta node npm rustup cargo rustc; do
    bin_path="$(command -v "$bin" 2>/dev/null || true)"
    case "$bin_path" in
      "$HOME/.nix-profile/bin/"*)
        pass "$bin resolves under ~/.nix-profile/bin/ ($bin_path)"
        ;;
      *)
        fail "$bin expected under ~/.nix-profile/bin/, got '$bin_path'"
        ;;
    esac
  done

  if rustc_ver="$(rustc --version 2>&1)"; then
    pass "rustc --version succeeded ($rustc_ver)"
  else
    fail "rustc --version failed: $rustc_ver"
  fi

  # 2. npm ignore-scripts=true.
  npm_ignore="$(npm config get ignore-scripts 2>/dev/null || true)"
  if [ "$npm_ignore" = "true" ]; then
    pass "npm ignore-scripts=true"
  else
    fail "npm ignore-scripts expected 'true', got '$npm_ignore'"
  fi

  # 3. SSH_AUTH_SOCK must be unset in non-SSH sessions.
  if [ -z "${SSH_AUTH_SOCK:-}" ]; then
    pass "SSH_AUTH_SOCK is unset in non-SSH session"
  else
    fail "SSH_AUTH_SOCK is unexpectedly set in non-SSH session: ${SSH_AUTH_SOCK}"
  fi

  # 4. No legacy ~/.gitconfig shadowing ~/.config/git/config.
  if [ ! -e "$HOME/.gitconfig" ] && [ ! -L "$HOME/.gitconfig" ]; then
    pass "No legacy ~/.gitconfig"
  else
    fail "Legacy ~/.gitconfig exists and may shadow ~/.config/git/config"
  fi

  # 5. OrbStack isolation checks.
  if [ ! -d /.sprite ]; then
    if [ ! -e /mnt/mac ]; then
      pass "OrbStack isolation: /mnt/mac does not exist"
    else
      fail "OrbStack isolation: /mnt/mac exists"
    fi
    if curl -s --max-time 2 http://host.orb.internal >/dev/null 2>&1; then
      fail "OrbStack isolation: http://host.orb.internal is reachable"
    else
      pass "OrbStack isolation: http://host.orb.internal is unreachable"
    fi
  fi

  # 6. authorized_keys permissions and key presence.
  auth_keys="$HOME/.ssh/authorized_keys"
  if [ -f "$auth_keys" ] && [ ! -L "$auth_keys" ]; then
    mode="$(stat -c '%a' "$auth_keys" 2>/dev/null || true)"
    if [ "$mode" = "600" ] && grep -Fq "$DEV_VM_SSH_PUBLIC_KEY_BODY" "$auth_keys"; then
      pass "~/.ssh/authorized_keys exists (mode 600) with expected public key"
    else
      fail "~/.ssh/authorized_keys mode='$mode' or missing expected public key"
    fi
  else
    fail "~/.ssh/authorized_keys missing or is a symlink"
  fi

  # 7. Sprite inetd SSH host key permissions.
  if [ -d /.sprite ]; then
    host_key="$HOME/.ssh/host_ed25519_key"
    if [ -f "$host_key" ]; then
      mode="$(stat -c '%a' "$host_key" 2>/dev/null || true)"
      if [ "$mode" = "600" ]; then
        pass "Sprite ~/.ssh/host_ed25519_key exists (mode 600)"
      else
        fail "Sprite ~/.ssh/host_ed25519_key mode expected 600, got '$mode'"
      fi
    else
      fail "Sprite ~/.ssh/host_ed25519_key missing"
    fi
  fi

  # 8. Zero-secrets-on-disk audit.
  unexpected_ssh=()
  if [ -d "$HOME/.ssh" ]; then
    while IFS= read -r entry; do
      case "$entry" in
        authorized_keys|known_hosts|known_hosts.old|host_ed25519_key|host_ed25519_key.pub)
          ;;
        *)
          unexpected_ssh+=("$entry")
          ;;
      esac
    done < <(find "$HOME/.ssh" -mindepth 1 -maxdepth 1 -printf '%f\n')
  fi
  if [ "${#unexpected_ssh[@]}" -eq 0 ]; then
    pass "~/.ssh contains only allowlisted entries"
  else
    fail "Unexpected entries in ~/.ssh: ${unexpected_ssh[*]}"
  fi

  for secret_path in \
    "$HOME/.config/dev-vm" \
    "$HOME/.config/gh/hosts.yml" \
    "$HOME/.netrc" \
    "$HOME/.git-credentials" \
    "$HOME/.aws/credentials"; do
    if [ ! -e "$secret_path" ] && [ ! -L "$secret_path" ]; then
      pass "Absent secret file: $secret_path"
    else
      fail "Secret file exists on disk: $secret_path"
    fi
  done

  # 9. Guest SSH helper exists.
  if [ -x "$HOME/.local/libexec/dev-sshd" ]; then
    pass "Executable helper exists: $HOME/.local/libexec/dev-sshd"
  else
    fail "Missing or non-executable helper: $HOME/.local/libexec/dev-sshd"
  fi

  # 10. VS Code Remote Machine rust-analyzer settings.
  vscode_settings="$HOME/.vscode-server/data/Machine/settings.json"
  if [ -f "$vscode_settings" ] && jq -e '.["rust-analyzer.cargo.buildScripts.enable"] == true and .["rust-analyzer.procMacro.enable"] == true' "$vscode_settings" >/dev/null 2>&1; then
    pass "VS Code Remote Machine settings enable rust-analyzer buildScripts and procMacro"
  else
    fail "VS Code Remote Machine settings missing required rust-analyzer flags in $vscode_settings"
  fi

  # 11. ~/dotfiles remote and clean-tree check.
  if [ "$allow_local_dotfiles" -eq 0 ]; then
    origin_url="$(git -C "$HOME/dotfiles" remote get-url origin 2>/dev/null || true)"
    if [ "$origin_url" = "$DEV_VM_DOTFILES_REPO" ]; then
      pass "~/dotfiles origin is $DEV_VM_DOTFILES_REPO"
    else
      fail "~/dotfiles origin expected '$DEV_VM_DOTFILES_REPO', got '$origin_url'"
    fi

    dirty="$(git -C "$HOME/dotfiles" status --porcelain 2>/dev/null || echo "error")"
    if [ -z "$dirty" ]; then
      pass "~/dotfiles working tree is clean"
    else
      fail "~/dotfiles working tree is dirty"
    fi
  fi

  # 12. Git identity, signing, and credential hygiene.
  git_name="$(cd /tmp && git config --get user.name 2>/dev/null || true)"
  if [ "$git_name" = "$DEV_VM_FULL_NAME" ]; then
    pass "git user.name is $DEV_VM_FULL_NAME"
  else
    fail "git user.name expected '$DEV_VM_FULL_NAME', got '$git_name'"
  fi

  git_email="$(cd /tmp && git config --get user.email 2>/dev/null || true)"
  if [ "$git_email" = "$DEV_VM_EMAIL" ]; then
    pass "git user.email is $DEV_VM_EMAIL"
  else
    fail "git user.email expected '$DEV_VM_EMAIL', got '$git_email'"
  fi

  gpg_format="$(cd /tmp && git config --get gpg.format 2>/dev/null || true)"
  if [ "$gpg_format" = "ssh" ]; then
    pass "git gpg.format is ssh"
  else
    fail "git gpg.format expected 'ssh', got '$gpg_format'"
  fi

  commit_gpgsign="$(cd /tmp && git config --get commit.gpgsign 2>/dev/null || true)"
  if [ "$commit_gpgsign" = "true" ]; then
    pass "git commit.gpgsign is true"
  else
    fail "git commit.gpgsign expected 'true', got '$commit_gpgsign'"
  fi

  signingkey="$(cd /tmp && git config --get user.signingkey 2>/dev/null || true)"
  case "$signingkey" in
    *"$DEV_VM_SSH_PUBLIC_KEY_BODY"*)
      pass "git user.signingkey contains expected public key"
      ;;
    *)
      fail "git user.signingkey missing expected public key: '$signingkey'"
      ;;
  esac

  ssh_program="$(cd /tmp && git config --get gpg.ssh.program 2>/dev/null || true)"
  if [ -z "$ssh_program" ]; then
    pass "git gpg.ssh.program is unset"
  else
    fail "git gpg.ssh.program expected empty, got '$ssh_program'"
  fi

  gh_cred="$(cd /tmp && git config --get-all credential.https://github.com.helper 2>/dev/null || true)"
  if [ -z "$gh_cred" ]; then
    pass "git credential.https://github.com.helper is unset"
  else
    fail "git credential.https://github.com.helper expected empty, got '$gh_cred'"
  fi
fi

if [ "$run_ssh" -eq 1 ]; then
  if [ -n "${SSH_AUTH_SOCK:-}" ] && [ -S "${SSH_AUTH_SOCK}" ]; then
    pass "Forwarded SSH_AUTH_SOCK socket exists: ${SSH_AUTH_SOCK}"
  else
    fail "Forwarded SSH_AUTH_SOCK is missing or not a socket: ${SSH_AUTH_SOCK:-<unset>}"
  fi

  if ssh-add -L 2>/dev/null | grep -Fq "$DEV_VM_SSH_PUBLIC_KEY_BODY"; then
    pass "ssh-add -L lists expected public key"
  else
    fail "ssh-add -L does not list expected public key"
  fi
fi

if [ "$run_sign" -eq 1 ]; then
  tmpdir="$(mktemp -d)"
  trap 'rm -rf "$tmpdir"' EXIT
  if git -C "$tmpdir" init -q \
    && git -C "$tmpdir" commit --allow-empty -S -m "selfcheck signed commit" >/dev/null 2>&1; then
    pass "Created SSH-signed empty commit"

    if git -C "$tmpdir" cat-file commit HEAD | grep -Fq '-----BEGIN SSH SIGNATURE-----'; then
      pass "Commit contains SSH signature block"
    else
      fail "Commit missing -----BEGIN SSH SIGNATURE-----"
    fi

    allowed_signers="$tmpdir/allowed_signers"
    printf '%s %s\n' "$DEV_VM_EMAIL" "$DEV_VM_SSH_PUBLIC_KEY" > "$allowed_signers"
    if git -C "$tmpdir" -c gpg.ssh.allowedSignersFile="$allowed_signers" verify-commit HEAD >/dev/null 2>&1; then
      pass "git verify-commit verified SSH signature against allowed_signers"
    else
      fail "git verify-commit failed"
    fi
  else
    fail "Failed to create SSH-signed empty commit"
  fi
  rm -rf "$tmpdir"
  trap - EXIT
fi

if [ "$failures" -gt 0 ]; then
  printf 'Selfcheck finished with %d failure(s).\n' "$failures" >&2
  exit 1
fi
printf 'All selfcheck checks passed.\n'
