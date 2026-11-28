#!/usr/bin/env bash
# Unified stage-0 Linux Nix bootstrapper for dev-vm (OrbStack / Fly.io Sprites)
# and devcontainer. All declarative guest state (authorized_keys, Git config,
# dev-sshd, dev-vm-selfcheck) is managed by Home Manager.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: bootstrap-linux.sh [--profile <dev-vm|devcontainer>] [--dotfiles-dir <path>] [--skip-git-sync]
EOF
}

run_root() {
  if [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1; then
    sudo "$@" </dev/null
  else
    "$@" </dev/null
  fi
}

main() {
  USER="${USER:-$(id -un)}"
  LOGNAME="${LOGNAME:-${USER}}"
  HOME="${HOME:-$(getent passwd "${USER}" | cut -d: -f6)}"
  export USER LOGNAME HOME

  DOTFILES_REPO="${DOTFILES_REPO:-https://github.com/denniskempin/dotfiles.git}"
  local profile="dev-vm"
  local dotfiles_dir=""
  local skip_git_sync=false

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --profile)
        [ "$#" -ge 2 ] || { echo "Missing value for --profile" >&2; exit 1; }
        profile="$2"
        shift 2
        ;;
      --dotfiles-dir)
        [ "$#" -ge 2 ] || { echo "Missing value for --dotfiles-dir" >&2; exit 1; }
        dotfiles_dir="$2"
        shift 2
        ;;
      --skip-git-sync)
        skip_git_sync=true
        shift
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      *)
        echo "Unknown argument: $1" >&2
        usage >&2
        exit 1
        ;;
    esac
  done

  case "${profile}" in
    dev-vm | devcontainer) ;;
    *) echo "Unsupported profile: ${profile}" >&2; exit 1 ;;
  esac

  local missing_pkgs=()
  command -v curl >/dev/null 2>&1 || missing_pkgs+=(curl)
  command -v xz >/dev/null 2>&1 || missing_pkgs+=(xz-utils)
  if [ "${profile}" = "dev-vm" ]; then
    command -v git >/dev/null 2>&1 || missing_pkgs+=(git)
    [ -d /.sprite ] || [ -x /usr/sbin/sshd ] || missing_pkgs+=(openssh-server)
  fi
  if [ "${#missing_pkgs[@]}" -gt 0 ] && command -v apt-get >/dev/null 2>&1; then
    run_root env DEBIAN_FRONTEND=noninteractive apt-get update
    run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends ca-certificates "${missing_pkgs[@]}"
  fi

  if [ -n "${dotfiles_dir}" ]; then
    dotfiles_dir="$(cd "${dotfiles_dir}" && pwd -P)"
    if [ -L "${HOME}/dotfiles" ] && [ ! -e "${HOME}/dotfiles" ]; then
      rm -f "${HOME}/dotfiles"
    fi
    if [ ! -e "${HOME}/dotfiles" ]; then
      ln -s "${dotfiles_dir}" "${HOME}/dotfiles"
    elif [ ! -d "${HOME}/dotfiles" ] || [ "$(cd "${HOME}/dotfiles" && pwd -P)" != "${dotfiles_dir}" ]; then
      echo "Error: ${HOME}/dotfiles already exists and does not point to ${dotfiles_dir}" >&2
      exit 1
    fi
  else
    dotfiles_dir="${HOME}/dotfiles"
    if [ "${skip_git_sync}" = "false" ]; then
      if [ ! -d "${dotfiles_dir}/.git" ]; then
        rm -rf "${dotfiles_dir}"
        git clone "${DOTFILES_REPO}" "${dotfiles_dir}" </dev/null
      else
        git -C "${dotfiles_dir}" remote set-url origin "${DOTFILES_REPO}" </dev/null
        git -C "${dotfiles_dir}" fetch --prune origin </dev/null
        git -C "${dotfiles_dir}" checkout -B main origin/main </dev/null
      fi
    fi
  fi

  local nix_profile
  for nix_profile in \
    "${HOME}/.nix-profile/etc/profile.d/nix.sh" \
    "/nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh"; do
    if [ -r "${nix_profile}" ]; then
      set +u
      # shellcheck disable=SC1090
      . "${nix_profile}"
      set -u
      break
    fi
  done
  export PATH="${HOME}/.nix-profile/bin:/nix/var/nix/profiles/default/bin:${PATH}"

  if ! command -v nix >/dev/null 2>&1; then
    curl -fsSL https://nixos.org/nix/install </dev/null | sh -s -- --no-daemon --yes
    if [ -r "${HOME}/.nix-profile/etc/profile.d/nix.sh" ]; then
      set +u
      # shellcheck disable=SC1091
      . "${HOME}/.nix-profile/etc/profile.d/nix.sh"
      set -u
    fi
    export PATH="${HOME}/.nix-profile/bin:/nix/var/nix/profiles/default/bin:${PATH}"
  fi

  mkdir -p "${HOME}/.config/nix"
  local nix_conf="${HOME}/.config/nix/nix.conf"
  if [ "${profile}" = "dev-vm" ]; then
    {
      echo "experimental-features = nix-command flakes"
      echo "substituters = https://cache.nixos.org"
      if [ -d /.sprite ]; then
        echo "sandbox = false"
      fi
    } > "${nix_conf}"
  else
    if [ ! -f "${nix_conf}" ] || ! grep -Eq '^[[:space:]]*(extra-)?experimental-features[[:space:]]*=.*flakes' "${nix_conf}"; then
      echo "experimental-features = nix-command flakes" >> "${nix_conf}"
    fi
  fi

  local arch
  case "$(uname -m)" in
    x86_64) arch="x86_64" ;;
    aarch64 | arm64) arch="aarch64" ;;
    *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
  esac
  local target="${profile}-${arch}"

  nix --extra-experimental-features 'nix-command flakes' \
    run --inputs-from "${dotfiles_dir}" home-manager -- \
    switch --impure -b backup --flake "${dotfiles_dir}#${target}" </dev/null

  if [ "${profile}" = "dev-vm" ]; then
    export PATH="${HOME}/.nix-profile/bin:${PATH}"
    if [ -d /.sprite ]; then
      mkdir -p "${HOME}/.ssh"
      chmod 700 "${HOME}/.ssh"
      if [ ! -f "${HOME}/.ssh/host_ed25519_key" ]; then
        ssh-keygen -q -t ed25519 -N "" -f "${HOME}/.ssh/host_ed25519_key" </dev/null
      fi
      chmod 600 "${HOME}/.ssh/host_ed25519_key"
      run_root usermod -p '*' "${USER}"
    fi
    rm -f \
      "${HOME}/.ssh/id_ed25519_signing" \
      "${HOME}/.ssh/id_ed25519_signing.pub" \
      "${HOME}/.config/gh/hosts.yml"
    rm -rf "${HOME}/.config/dev-vm"
    if command -v rustup >/dev/null 2>&1 && ! rustup show active-toolchain >/dev/null 2>&1 </dev/null; then
      rustup toolchain install stable --profile default </dev/null
    fi
  fi

  echo "Bootstrapped ${target} cleanly."
}

main "$@"
