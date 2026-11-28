#!/usr/bin/env bash
# Single-command setup for isolated dev VMs: create/start -> seed -> bootstrap -> verify.
#
# Usage:
#   ./scripts/vm-setup.sh <local|dev-local|remote|dev-remote> [--recreate]
set -euo pipefail

export PATH="/etc/profiles/per-user/${USER:-$(id -un)}/bin:${HOME}/.nix-profile/bin:/opt/homebrew/bin:/usr/local/bin:${PATH}"

ORB_VM_NAME="${ORB_VM_NAME:-dev-local}"
ORB_VM_USER="${ORB_VM_USER:-denniskempin}"
ORB_IMAGE="${ORB_IMAGE:-ubuntu:noble}"
SPRITE_VM_NAME="${SPRITE_NAME:-dev-remote}"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${script_dir}/.." && pwd)"

usage() {
  cat <<'EOF'
Usage: scripts/vm-setup.sh <local|dev-local|remote|dev-remote> [--recreate]

Runs the full setup pipeline end-to-end:
  1. Ensure VM exists and is running (--recreate destroys and recreates it first)
  2. Run scripts/vm-seed.sh (prompts 1Password Touch ID once upfront)
  3. Run vm/bootstrap.sh inside the VM (Nix + Home Manager + rustup)
  4. Run scripts/vm-verify.sh (plus initial checkpoint on newly created Sprites)
EOF
}

target_arg=""
recreate=false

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
    --recreate)
      recreate=true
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
    ;;
  remote | dev-remote)
    target="dev-remote"
    vm_name="${SPRITE_VM_NAME}"
    ;;
esac

if [ -n "$(git -C "${repo_root}" status --porcelain 2>/dev/null || true)" ]; then
  echo "Note: ~/dotfiles has uncommitted host changes; VM bootstrap pulls committed origin/main from GitHub."
fi

created_vm=false

if [ "${target}" = "dev-local" ]; then
  if [ "${recreate}" = "true" ]; then
    existing_vms="$(orb list -q)"
    if printf '%s\n' "${existing_vms}" | grep -qxF "${vm_name}"; then
      echo "Deleting existing OrbStack VM ${vm_name}..."
      orb delete -f "${vm_name}"
    fi
  fi

  existing_vms="$(orb list -q)"
  if ! printf '%s\n' "${existing_vms}" | grep -qxF "${vm_name}"; then
    echo "Creating isolated OrbStack VM ${vm_name} (${ORB_IMAGE}, user ${ORB_VM_USER})..."
    orb create --isolated -u "${ORB_VM_USER}" "${ORB_IMAGE}" "${vm_name}"
    created_vm=true
  fi

  orb start "${vm_name}" >/dev/null
else
  if [ "${recreate}" = "true" ]; then
    sprite_list_out="$(sprite list --prefix "${vm_name}" 2>/dev/null || true)"
    if printf '%s\n' "${sprite_list_out}" | grep -qE "(^|[[:space:]]|│)${vm_name}([[:space:]]|│|$)"; then
      echo "Destroying existing Sprite ${vm_name}..."
      sprite destroy --force "${vm_name}"
    fi
  fi

  sprite_list_out="$(sprite list --prefix "${vm_name}" 2>/dev/null || true)"
  if ! printf '%s\n' "${sprite_list_out}" | grep -qE "(^|[[:space:]]|│)${vm_name}([[:space:]]|│|$)"; then
    echo "Creating Sprite ${vm_name}..."
    sprite create --skip-console "${vm_name}"
    created_vm=true
  fi
fi

echo "==> Step 1/3: Seeding secrets into ${vm_name}..."
"${script_dir}/vm-seed.sh" "${target}"

echo "==> Step 2/3: Bootstrapping ${vm_name} via vm/bootstrap.sh..."
if [ "${target}" = "dev-local" ]; then
  TERM=dumb NO_COLOR=1 orb -m "${vm_name}" bash -s < "${repo_root}/vm/bootstrap.sh"
else
  TERM=dumb NO_COLOR=1 sprite exec -s "${vm_name}" -- bash -s < "${repo_root}/vm/bootstrap.sh"
fi

echo "==> Step 3/3: Verifying ${vm_name}..."
"${script_dir}/vm-verify.sh" "${target}"

if [ "${target}" = "dev-remote" ] && [ "${created_vm}" = "true" ]; then
  echo "Creating baseline checkpoint on ${vm_name}..."
  sprite checkpoint create -s "${vm_name}" --comment "vm-setup baseline"
fi

echo "Completed setup for ${vm_name} cleanly."
