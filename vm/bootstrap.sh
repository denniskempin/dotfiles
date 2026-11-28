#!/usr/bin/env bash
# Idempotent bootstrap for isolated Linux dev VMs (OrbStack and Fly.io Sprites).
# Clones ~/dotfiles over read-only HTTPS, installs single-user Nix if missing,
# applies homeConfigurations#dev-vm-<arch>, and configures SSH access.
set -euo pipefail

USER="${USER:-$(id -un)}"
LOGNAME="${LOGNAME:-${USER}}"
HOME="${HOME:-$(getent passwd "${USER}" | cut -d: -f6)}"
export USER LOGNAME HOME
export PATH="${HOME}/.nix-profile/bin:/nix/var/nix/profiles/default/bin:${PATH}"

DOTFILES_REPO="${DOTFILES_REPO:-https://github.com/denniskempin/dotfiles.git}"
DOTFILES_DIR="${HOME}/dotfiles"
HOST_PUBKEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPKRjgbVIh/BJo6ckS/0k6v9NU7N4AKOxaStypFkuHpK"

# Ensure base primitives exist on minimal Ubuntu/Debian images.
missing_pkgs=()
command -v curl >/dev/null 2>&1 || missing_pkgs+=(curl)
command -v git >/dev/null 2>&1 || missing_pkgs+=(git)
command -v xz >/dev/null 2>&1 || missing_pkgs+=(xz-utils)
[ -d /.sprite ] || [ -x /usr/sbin/sshd ] || missing_pkgs+=(openssh-server)
if [ "${#missing_pkgs[@]}" -gt 0 ] && command -v apt-get >/dev/null 2>&1; then
  sudo apt-get update
  sudo apt-get install -y --no-install-recommends ca-certificates "${missing_pkgs[@]}"
fi

# Authorize the host 1Password SSH key for Remote-SSH / Zed / forwarded SSH agent access.
mkdir -p "${HOME}/.ssh"
chmod 700 "${HOME}/.ssh"
touch "${HOME}/.ssh/authorized_keys"
chmod 600 "${HOME}/.ssh/authorized_keys"
if ! grep -qxF "${HOST_PUBKEY}" "${HOME}/.ssh/authorized_keys"; then
  printf '%s\n' "${HOST_PUBKEY}" >> "${HOME}/.ssh/authorized_keys"
fi

# Remove legacy on-disk VM credentials if present (auth/signing now uses forwarded SSH_AUTH_SOCK).
rm -f "${HOME}/.ssh/id_ed25519_signing" "${HOME}/.ssh/id_ed25519_signing.pub" "${HOME}/.config/gh/hosts.yml"
rm -rf "${HOME}/.config/dev-vm"
if [ -f "${HOME}/.config/git/config.local" ] && grep -qF "id_ed25519_signing" "${HOME}/.config/git/config.local"; then
  rm -f "${HOME}/.config/git/config.local"
fi

# Always keep ~/dotfiles pointed at read-only HTTPS inside dev VMs.
if [ ! -d "${DOTFILES_DIR}/.git" ]; then
  git clone "${DOTFILES_REPO}" "${DOTFILES_DIR}"
else
  git -C "${DOTFILES_DIR}" remote set-url origin "${DOTFILES_REPO}"
  git -C "${DOTFILES_DIR}" fetch --prune origin
  git -C "${DOTFILES_DIR}" checkout -f main
  git -C "${DOTFILES_DIR}" reset --hard origin/main
fi

if ! command -v nix >/dev/null 2>&1; then
  for profile in \
    "${HOME}/.nix-profile/etc/profile.d/nix.sh" \
    "/nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh"; do
    if [ -r "${profile}" ]; then
      # shellcheck disable=SC1090
      . "${profile}"
      break
    fi
  done
fi

if ! command -v nix >/dev/null 2>&1; then
  curl -fsSL https://nixos.org/nix/install | sh -s -- --no-daemon --yes
  if [ -r "${HOME}/.nix-profile/etc/profile.d/nix.sh" ]; then
    # shellcheck disable=SC1091
    . "${HOME}/.nix-profile/etc/profile.d/nix.sh"
  fi
fi

export PATH="${HOME}/.nix-profile/bin:/nix/var/nix/profiles/default/bin:${PATH}"

mkdir -p "${HOME}/.config/nix"
{
  echo "experimental-features = nix-command flakes"
  echo "substituters = https://cache.nixos.org"
  if [ -d /.sprite ]; then
    echo "sandbox = false"
  fi
} > "${HOME}/.config/nix/nix.conf"

case "$(uname -m)" in
  x86_64)
    target="dev-vm-x86_64"
    ;;
  aarch64 | arm64)
    target="dev-vm-aarch64"
    ;;
  *)
    echo "Unsupported architecture: $(uname -m)" >&2
    exit 1
    ;;
esac

nix --extra-experimental-features 'nix-command flakes' \
  run home-manager -- switch --impure -b backup --flake "${DOTFILES_DIR}#${target}"

# Remove image-default ~/.gitconfig (e.g. Fly.io Sprites) so XDG ~/.config/git/config wins.
rm -f "${HOME}/.gitconfig"

export PATH="${HOME}/.nix-profile/bin:${PATH}"

# Prepare unprivileged `sshd -i` over `sprite exec` (user host key + pubkey-unlocked account).
if [ -d /.sprite ]; then
  if [ ! -f "${HOME}/.ssh/host_ed25519_key" ]; then
    ssh-keygen -q -t ed25519 -N "" -f "${HOME}/.ssh/host_ed25519_key"
    chmod 600 "${HOME}/.ssh/host_ed25519_key"
  fi
  sudo usermod -p '*' "${USER}"
fi

if command -v rustup >/dev/null 2>&1; then
  if ! rustup show active-toolchain >/dev/null 2>&1; then
    rustup toolchain install stable --profile default
  fi
fi

echo "Bootstrapped ${target} cleanly."
