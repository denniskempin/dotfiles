#!/usr/bin/env bash
# Entry point for devcontainers dotfiles feature; delegates to scripts/bootstrap-linux.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "${SCRIPT_DIR}/scripts/bootstrap-linux.sh" --profile devcontainer --dotfiles-dir "${SCRIPT_DIR}"
