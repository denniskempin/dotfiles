#!/usr/bin/env bash
# Entry point for devcontainers dotfiles feature; delegates to scripts/bootstrap-linux.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
if [ ! -e "${HOME}/dotfiles" ] || [ "$(cd "${HOME}/dotfiles" && pwd -P)" != "${SCRIPT_DIR}" ]; then
  ln -sfn "${SCRIPT_DIR}" "${HOME}/dotfiles"
fi
exec "${SCRIPT_DIR}/scripts/bootstrap-linux.sh" --profile devcontainer
