#!/usr/bin/env bash
# Verify that an isolated dev VM (dev-local or dev-remote) is properly
# bootstrapped, isolated, free of persistent credentials, and receives the
# forwarded 1Password SSH agent over SSH.
#
# Usage:
#   ./scripts/vm-verify.sh <local|dev-local|remote|dev-remote> [--sign]
set -euo pipefail

export PATH="/etc/profiles/per-user/${USER:-$(id -un)}/bin:${HOME}/.nix-profile/bin:/opt/homebrew/bin:/usr/local/bin:${PATH}"

ORB_VM_NAME="${ORB_VM_NAME:-dev-local}"
SPRITE_VM_NAME="${SPRITE_NAME:-dev-remote}"
HOST_PUBKEY_MARKER="IPKRjgbVIh/BJo6ckS/0k6v9NU7N4AKOxaStypFkuHpK"

usage() {
  cat <<'EOF'
Usage: scripts/vm-verify.sh <local|dev-local|remote|dev-remote> [--sign]

Options:
  --sign    Run a live Git SSH commit-signing check over forwarded SSH_AUTH_SOCK
            (triggers a 1Password Touch ID prompt on macOS).
EOF
}

target_arg=""
run_sign_test=false

while [ "$#" -gt 0 ]; do
  case "$1" in
    local | dev-local | remote | dev-remote)
      if [ -n "${target_arg}" ]; then
        echo "Unexpected extra target argument: $1" >&2
        usage >&2
        exit 1
      fi
      target_arg="$1"
      ;;
    --sign)
      run_sign_test=true
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      exit 1
      ;;
  esac
  shift
done

if [ -z "${target_arg}" ]; then
  usage >&2
  exit 1
fi

case "${target_arg}" in
  local | dev-local)
    target="dev-local"
    vm_name="${ORB_VM_NAME}"
    exec_cmd=(orb -m "${vm_name}" bash -c)
    ;;
  remote | dev-remote)
    target="dev-remote"
    vm_name="${SPRITE_VM_NAME}"
    exec_cmd=(sprite exec -s "${vm_name}" -- bash -c)
    ;;
esac

echo "Verifying ${vm_name}..."

if [ "${target}" = "dev-remote" ]; then
  sprite_info="$(sprite info -s "${vm_name}" 2>&1 || sprite url -s "${vm_name}" 2>&1 || true)"
  if printf '%s' "${sprite_info}" | grep -qE 'Auth:[[:space:]]*sprite'; then
    echo "[PASS] sprite URL auth is private (sprite)"
  else
    echo "[FAIL] sprite URL auth is not private (sprite): ${sprite_info}" >&2
    exit 1
  fi
fi

login_err_file="$(mktemp)"
login_out="$(TERM=dumb NO_COLOR=1 "${exec_cmd[@]}" 'bash -lc "printf OK"' </dev/null 2>"${login_err_file}" || true)"
login_err="$(cat "${login_err_file}")"
rm -f "${login_err_file}"
if [ "${login_out}" = "OK" ] && [ -z "${login_err}" ]; then
  echo "[PASS] clean login bash (no stderr warnings)"
else
  echo "[FAIL] login bash check failed (out='${login_out}', err='${login_err}')" >&2
  exit 1
fi

# shellcheck disable=SC2016
guest_script='
set -euo pipefail
export PATH="${HOME}/.nix-profile/bin:/nix/var/nix/profiles/default/bin:${PATH}"

failures=0
pass() { echo "[PASS] $*"; }
fail() { echo "[FAIL] $*" >&2; failures=$((failures + 1)); }

# 1. Nix & Toolchain under ~/.nix-profile/bin
missing_bins=()
for bin in nix hx tmux fish gh delta node npm rustup cargo rustc; do
  resolved="$(command -v "${bin}" 2>/dev/null || true)"
  case "${resolved}" in
    "${HOME}/.nix-profile/bin/"*) ;;
    *) missing_bins+=("${bin}(${resolved:-missing})") ;;
  esac
done
if [ "${#missing_bins[@]}" -eq 0 ] && rustc_ver="$(rustc --version 2>/dev/null)"; then
  pass "nix toolchain in ~/.nix-profile/bin (${rustc_ver})"
else
  fail "toolchain mismatch or missing under ~/.nix-profile/bin: ${missing_bins[*]:-rustc failed}"
fi

# 2. Isolation & NPM hardening (non-SSH sessions must not inherit SSH_AUTH_SOCK)
if [ "$(npm config get ignore-scripts 2>/dev/null || true)" = "true" ]; then
  pass "npm ignore-scripts=true"
else
  fail "npm ignore-scripts is not true"
fi

if [ -z "${SSH_AUTH_SOCK:-}" ]; then
  pass "SSH_AUTH_SOCK unset in non-SSH session"
else
  fail "SSH_AUTH_SOCK unexpectedly set in non-SSH session: ${SSH_AUTH_SOCK}"
fi

if [ ! -e "${HOME}/.gitconfig" ]; then
  pass "no legacy ~/.gitconfig shadowing XDG git config"
else
  fail "${HOME}/.gitconfig still exists"
fi

if [ ! -d /.sprite ]; then
  if [ ! -e /mnt/mac ] && ! curl -s --max-time 2 http://host.orb.internal >/dev/null 2>&1; then
    pass "orbstack --isolated (/mnt/mac absent, host.orb.internal unreachable)"
  else
    fail "orbstack isolation broken (/mnt/mac or host.orb.internal reachable)"
  fi
fi

# 3. SSH authorized_keys, stable tmux/rc config, and zero persistent secrets on disk
auth_keys="${HOME}/.ssh/authorized_keys"
if [ -f "${auth_keys}" ] && [ "$(stat -c "%a" "${auth_keys}")" = "600" ] && grep -qF "'"${HOST_PUBKEY_MARKER}"'" "${auth_keys}"; then
  pass "authorized_keys (0600) contains host Personal SSH Key"
else
  fail "authorized_keys missing, bad mode, or missing host key"
fi

if [ -d /.sprite ]; then
  host_key="${HOME}/.ssh/host_ed25519_key"
  if [ -f "${host_key}" ] && [ "$(stat -c "%a" "${host_key}")" = "600" ]; then
    pass "sprite user host key (${host_key}, 0600) present for sshd -i"
  else
    fail "sprite user host key missing or wrong permissions: ${host_key}"
  fi
fi

stale_secrets=()
for secret_path in \
  "${HOME}/.ssh/id_ed25519_signing" \
  "${HOME}/.ssh/id_ed25519_signing.pub" \
  "${HOME}/.config/gh/hosts.yml" \
  "${HOME}/.config/dev-vm/op-service-account-token" \
  "${HOME}/.config/dev-vm/env.fish"; do
  if [ -e "${secret_path}" ]; then
    stale_secrets+=("${secret_path}")
  fi
done
if [ "${#stale_secrets[@]}" -eq 0 ]; then
  pass "no persistent secrets on VM disk"
else
  fail "persistent secret(s) still present on VM disk: ${stale_secrets[*]}"
fi

if [ -e "${HOME}/.ssh/rc" ] && grep -qF "SSH_AUTH_SOCK" "${HOME}/.config/tmux/tmux.conf" 2>/dev/null; then
  pass "stable SSH_AUTH_SOCK configured in ~/.ssh/rc and tmux.conf"
else
  fail "missing ~/.ssh/rc or SSH_AUTH_SOCK configuration in ~/.config/tmux/tmux.conf"
fi

# 4. Read-only ~/dotfiles
dotfiles_origin="$(git -C "${HOME}/dotfiles" remote get-url origin 2>/dev/null || true)"
dotfiles_dirty="$(git -C "${HOME}/dotfiles" status --porcelain 2>/dev/null || true)"
if [ "${dotfiles_origin}" = "https://github.com/denniskempin/dotfiles.git" ] && [ -z "${dotfiles_dirty}" ]; then
  pass "~/dotfiles uses read-only HTTPS origin and working tree is clean"
else
  fail "~/dotfiles check failed (origin=${dotfiles_origin}, dirty=${dotfiles_dirty})"
fi

# 5. Git identity & SSH-agent commit signing configuration
git_name="$(git config user.name 2>/dev/null || true)"
git_email="$(git config user.email 2>/dev/null || true)"
if [ "${git_name}" = "Dennis Kempin" ] && [ "${git_email}" = "dennis.kempin@gmail.com" ]; then
  pass "git identity (${git_name} <${git_email}>)"
else
  fail "unexpected git identity (${git_name} <${git_email}>)"
fi

gpg_format="$(git config --get gpg.format 2>/dev/null || true)"
commit_gpgsign="$(git config --get commit.gpgsign 2>/dev/null || true)"
user_signingkey="$(git config --get user.signingkey 2>/dev/null || true)"
gpg_ssh_program="$(git config --get gpg.ssh.program 2>/dev/null || true)"
gh_cred_helper="$(git config --get credential.https://github.com.helper 2>/dev/null || true)"

if [ "${gpg_format}" = "ssh" ] \
  && [ "${commit_gpgsign}" = "true" ] \
  && printf "%s" "${user_signingkey}" | grep -qF "'"${HOST_PUBKEY_MARKER}"'" \
  && [ -z "${gpg_ssh_program}" ] \
  && [ -z "${gh_cred_helper}" ]; then
  pass "git configured for SSH-agent commit signing (no gpg.ssh.program or gh credential helper)"
else
  fail "git SSH signing config mismatch (format=${gpg_format}, gpgsign=${commit_gpgsign}, key=${user_signingkey}, program=${gpg_ssh_program}, cred=${gh_cred_helper})"
fi

if [ "${failures}" -ne 0 ]; then
  exit 1
fi
'

TERM=dumb NO_COLOR=1 "${exec_cmd[@]}" "${guest_script}" </dev/null

# 6. Host-side SSH agent forwarding check (ssh-add -L does not trigger Touch ID)
# shellcheck disable=SC2016
ssh_agent_script='
set -euo pipefail
export PATH="${HOME}/.nix-profile/bin:/nix/var/nix/profiles/default/bin:${PATH}"
test -S "${SSH_AUTH_SOCK:-}" || { echo "SSH_AUTH_SOCK missing or not a socket"; exit 1; }
test -S "${HOME}/.ssh/ssh_auth_sock" || { echo "~/.ssh/ssh_auth_sock symlink missing or stale"; exit 1; }
ssh-add -L | grep -qF "'"${HOST_PUBKEY_MARKER}"'" || { echo "host key not listed by ssh-add -L"; exit 1; }
'

if TERM=dumb NO_COLOR=1 ssh -o BatchMode=yes -o ConnectTimeout=10 "${target}" bash -c "${ssh_agent_script}" </dev/null; then
  echo "[PASS] SSH agent forwarding active (${target} -> ~/.ssh/ssh_auth_sock)"
else
  echo "[FAIL] SSH agent forwarding check failed for ${target}" >&2
  exit 1
fi

# 7. Optional live commit-signing test over forwarded SSH_AUTH_SOCK (prompts Touch ID)
if [ "${run_sign_test}" = "true" ]; then
  echo "Running live SSH commit-signing check on ${target} (approve 1Password Touch ID prompt)..."
  # shellcheck disable=SC2016
  sign_script='
set -euo pipefail
export PATH="${HOME}/.nix-profile/bin:/nix/var/nix/profiles/default/bin:${PATH}"
git_email="$(git config user.email)"
pub_line="$(ssh-add -L | grep -F "'"${HOST_PUBKEY_MARKER}"'" | head -n 1)"
test -n "${pub_line}"
tmp="$(mktemp -d)"
trap "rm -rf \"${tmp}\"" EXIT
git -C "${tmp}" init -q
git -C "${tmp}" commit --allow-empty -q -m "vm-verify"
git -C "${tmp}" cat-file commit HEAD | grep -qF -- "-----BEGIN SSH SIGNATURE-----"
allowed="${tmp}/allowed_signers"
printf "%s %s\n" "${git_email}" "${pub_line}" > "${allowed}"
git -C "${tmp}" -c "gpg.ssh.allowedSignersFile=${allowed}" verify-commit HEAD >/dev/null 2>&1
'
  if TERM=dumb NO_COLOR=1 ssh -o BatchMode=yes -o ConnectTimeout=10 "${target}" bash -c "${sign_script}" </dev/null; then
    echo "[PASS] live git SSH commit signing verified via forwarded 1Password agent"
  else
    echo "[FAIL] live git SSH commit signing failed on ${target}" >&2
    exit 1
  fi
fi

echo "Verified ${vm_name} cleanly."
