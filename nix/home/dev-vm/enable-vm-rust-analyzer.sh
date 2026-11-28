#!/usr/bin/env bash
# Enable rust-analyzer build scripts and proc macros inside the isolated VM
# for VS Code Remote-SSH sessions, preserving any existing Machine settings.
set -euo pipefail

machine_dir="$HOME/.vscode-server/data/Machine"
settings="$machine_dir/settings.json"
mkdir -p "$machine_dir"

if [ -f "$settings" ] && [ -s "$settings" ]; then
  if jq -e 'type == "object"' "$settings" >/dev/null 2>&1; then
    tmp="$(mktemp "$machine_dir/settings.json.XXXXXX")"
    trap 'rm -f "$tmp"' EXIT
    jq '. + {"rust-analyzer.cargo.buildScripts.enable": true, "rust-analyzer.procMacro.enable": true}' "$settings" > "$tmp"
    mv "$tmp" "$settings"
  else
    printf 'Warning: skipping %s (not a valid JSON object; e.g. JSONC comments/trailing commas).\n' "$settings" >&2
  fi
else
  tmp="$(mktemp "$machine_dir/settings.json.XXXXXX")"
  trap 'rm -f "$tmp"' EXIT
  jq -n '{"rust-analyzer.cargo.buildScripts.enable": true, "rust-analyzer.procMacro.enable": true}' > "$tmp"
  mv "$tmp" "$settings"
fi
