#!/usr/bin/env bash
# Ensure ~/.ssh/authorized_keys is a regular mode-600 file (not a read-only
# Nix store symlink) containing the host's public key.
set -euo pipefail

: "${DEV_VM_SSH_PUBLIC_KEY:?DEV_VM_SSH_PUBLIC_KEY must be set}"
: "${DEV_VM_SSH_PUBLIC_KEY_BODY:?DEV_VM_SSH_PUBLIC_KEY_BODY must be set}"

ssh_dir="$HOME/.ssh"
auth_keys="$ssh_dir/authorized_keys"

mkdir -p "$ssh_dir"
chmod 700 "$ssh_dir"
if [ -L "$auth_keys" ]; then
  rm -f "$auth_keys"
fi
touch "$auth_keys"
chmod 600 "$auth_keys"
if ! grep -Fq "$DEV_VM_SSH_PUBLIC_KEY_BODY" "$auth_keys"; then
  if [ -s "$auth_keys" ] && [ -n "$(tail -c 1 "$auth_keys")" ]; then
    printf '\n' >> "$auth_keys"
  fi
  printf '%s\n' "$DEV_VM_SSH_PUBLIC_KEY" >> "$auth_keys"
fi
