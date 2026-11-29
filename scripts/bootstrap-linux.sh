#!/usr/bin/env bash
# Stage-0 Linux single-user Nix bootstrapper for dev-local (OrbStack),
# dev-remote (Fly.io Sprites), and devcontainer. Assumes a clean VM/container.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: bootstrap-linux.sh [--profile <dev-local|dev-remote|devcontainer>]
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
  local profile="dev-local"

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --profile)
        [ "$#" -ge 2 ] || { echo "Missing value for --profile" >&2; exit 1; }
        profile="$2"
        shift 2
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
    dev-local | dev-remote | devcontainer) ;;
    *) echo "Unsupported profile: ${profile}" >&2; exit 1 ;;
  esac

  # Install pre-requisite packages
  if command -v apt-get >/dev/null 2>&1; then
    local pkgs=(
      ca-certificates
      curl
      xz-utils
      git
    )
    run_root env DEBIAN_FRONTEND=noninteractive apt-get update
    run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${pkgs[@]}"
  fi

  local dotfiles_dir="${HOME}/dotfiles"
  if [ ! -e "${dotfiles_dir}" ]; then
    git clone "${DOTFILES_REPO}" "${dotfiles_dir}" </dev/null
  fi

  export PATH="${HOME}/.nix-profile/bin:/nix/var/nix/profiles/default/bin:${PATH}"
  if ! command -v nix >/dev/null 2>&1; then
    curl -fsSL https://nixos.org/nix/install </dev/null | sh -s -- --no-daemon --yes
  fi

  mkdir -p "${HOME}/.config/nix"
  {
    echo "experimental-features = nix-command flakes"
    echo "substituters = https://cache.nixos.org"
    if [ "${profile}" = "dev-remote" ] || [ -d /.sprite ]; then
      echo "sandbox = false"
    fi
  } > "${HOME}/.config/nix/nix.conf"

  local arch
  case "$(uname -m)" in
    x86_64) arch="x86_64" ;;
    aarch64 | arm64) arch="aarch64" ;;
    *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
  esac
  local target="${profile}-${arch}"

  local hm_input="home-manager-dev"
  if [ "${profile}" = "devcontainer" ]; then
    hm_input="home-manager"
  fi

  nix --extra-experimental-features 'nix-command flakes' \
    run --inputs-from "${dotfiles_dir}" "${hm_input}" -- \
    switch --impure -b backup --flake "${dotfiles_dir}#${target}" </dev/null

  echo "Bootstrapped ${target} cleanly."
}

main "$@"
