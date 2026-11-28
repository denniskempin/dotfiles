#!/usr/bin/env bash
# Verify that an isolated dev VM (dev-local or dev-remote) is properly
# bootstrapped, isolated, seeded with scoped credentials, and able to sign commits.
#
# Usage:
#   ./scripts/vm-verify.sh <local|dev-local|remote|dev-remote>
set -euo pipefail

export PATH="/etc/profiles/per-user/${USER:-$(id -un)}/bin:${HOME}/.nix-profile/bin:/opt/homebrew/bin:/usr/local/bin:${PATH}"

ORB_VM_NAME="${ORB_VM_NAME:-dev-local}"
SPRITE_VM_NAME="${SPRITE_NAME:-dev-remote}"
HOST_PUBKEY_MARKER="IPKRjgbVIh/BJo6ckS/0k6v9NU7N4AKOxaStypFkuHpK"

usage() {
  cat <<'EOF'
Usage: scripts/vm-verify.sh <local|dev-local|remote|dev-remote>
EOF
}

if [ "$#" -ne 1 ]; then
  usage >&2
  exit 1
fi

case "$1" in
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
  -h | --help)
    usage
    exit 0
    ;;
  *)
    usage >&2
    exit 1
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
for bin in nix hx tmux fish gh op delta node npm rustup cargo rustc; do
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

# 2. Isolation & NPM hardening
if [ "$(npm config get ignore-scripts 2>/dev/null || true)" = "true" ]; then
  pass "npm ignore-scripts=true"
else
  fail "npm ignore-scripts is not true"
fi

if [ -z "${SSH_AUTH_SOCK:-}" ]; then
  pass "SSH_AUTH_SOCK unset"
else
  fail "SSH_AUTH_SOCK unexpectedly set: ${SSH_AUTH_SOCK}"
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

# 3. SSH keys & file modes
auth_keys="${HOME}/.ssh/authorized_keys"
if [ -f "${auth_keys}" ] && [ "$(stat -c "%a" "${auth_keys}")" = "600" ] && grep -qF "'"${HOST_PUBKEY_MARKER}"'" "${auth_keys}"; then
  pass "authorized_keys (0600) contains host Personal SSH Key"
else
  fail "authorized_keys missing, bad mode, or missing host key"
fi

sign_key="${HOME}/.ssh/id_ed25519_signing"
sign_pub="${sign_key}.pub"
if [ -f "${sign_key}" ] && [ -f "${sign_pub}" ] && [ "$(stat -c "%a" "${sign_key}")" = "600" ]; then
  derived_pub="$(ssh-keygen -y -f "${sign_key}" 2>/dev/null | awk "{print \$1 \" \" \$2}" || true)"
  expected_pub="$(awk "{print \$1 \" \" \$2}" "${sign_pub}" 2>/dev/null || true)"
  if [ -n "${derived_pub}" ] && [ "${derived_pub}" = "${expected_pub}" ]; then
    pass "signing SSH keypair (0600) valid and matched"
  else
    fail "signing private/public key mismatch or unreadable"
  fi
else
  fail "signing keypair missing or wrong permissions"
fi

# 4. Read-only ~/dotfiles & scoped GitHub PAT
dotfiles_origin="$(git -C "${HOME}/dotfiles" remote get-url origin 2>/dev/null || true)"
dotfiles_dirty="$(git -C "${HOME}/dotfiles" status --porcelain 2>/dev/null || true)"
if [ "${dotfiles_origin}" = "https://github.com/denniskempin/dotfiles.git" ] && [ -z "${dotfiles_dirty}" ]; then
  pass "~/dotfiles uses read-only HTTPS origin and working tree is clean"
else
  fail "~/dotfiles check failed (origin=${dotfiles_origin}, dirty=${dotfiles_dirty})"
fi

if gh auth status >/dev/null 2>&1; then
  pass "gh authenticated"
else
  fail "gh auth status failed"
fi

cred_out="$(printf "protocol=https\nhost=github.com\n\n" | git credential fill 2>/dev/null || true)"
if printf "%s\n" "${cred_out}" | grep -q "^username=." && printf "%s\n" "${cred_out}" | grep -q "^password=."; then
  pass "git credential fill returns GitHub HTTPS credentials"
else
  fail "git credential fill missing username/password"
fi

write_probe="$(gh api --method DELETE /repos/denniskempin/dotfiles/git/refs/heads/__vm_verify_readonly_probe 2>&1 || true)"
if printf "%s" "${write_probe}" | grep -qE "403|Resource not accessible by personal access token"; then
  pass "GitHub PAT cannot write to ~/dotfiles (HTTP 403)"
else
  fail "unexpected result from ~/dotfiles write probe: ${write_probe}"
fi

# 5. Git identity & SSH commit signing
git_name="$(git config user.name 2>/dev/null || true)"
git_email="$(git config user.email 2>/dev/null || true)"
if [ "${git_name}" = "Dennis Kempin" ] && [ "${git_email}" = "dennis.kempin@gmail.com" ]; then
  pass "git identity (${git_name} <${git_email}>)"
else
  fail "unexpected git identity (${git_name} <${git_email}>)"
fi

tmp="$(mktemp -d)"
if git -C "${tmp}" init -q \
  && git -C "${tmp}" commit --allow-empty -q -m "vm-verify" \
  && git -C "${tmp}" cat-file commit HEAD | grep -qF -- "-----BEGIN SSH SIGNATURE-----"; then
  allowed="${tmp}/allowed_signers"
  printf "%s %s\n" "${git_email}" "$(cat "${sign_pub}")" > "${allowed}"
  if git -C "${tmp}" -c "gpg.ssh.allowedSignersFile=${allowed}" verify-commit HEAD >/dev/null 2>&1; then
    pass "git SSH commit signing verified"
  else
    fail "git verify-commit failed on signed test commit"
  fi
else
  fail "git failed to create SSH-signed test commit"
fi
rm -rf "${tmp}"

# 6. Optional 1Password Service Account env in fish
if [ -r "${HOME}/.config/dev-vm/env.fish" ]; then
  if "${HOME}/.nix-profile/bin/fish" -c '\''test -n "$OP_SERVICE_ACCOUNT_TOKEN"'\'' >/dev/null 2>&1; then
    pass "OP_SERVICE_ACCOUNT_TOKEN loaded in fish"
  else
    fail "OP_SERVICE_ACCOUNT_TOKEN empty in fish despite ~/.config/dev-vm/env.fish"
  fi
fi

if [ "${failures}" -ne 0 ]; then
  exit 1
fi
'

TERM=dumb NO_COLOR=1 "${exec_cmd[@]}" "${guest_script}" </dev/null
echo "Verified ${vm_name} cleanly."
