#!/usr/bin/env bash
# Seed an isolated dev VM with scoped credentials from the 1Password `Dev VM`
# vault (never exposing personal vaults or write access to ~/dotfiles).
#
# Usage:
#   ./scripts/vm-seed.sh <local|dev-local|remote|dev-remote>
set -euo pipefail

# --- Configuration ------------------------------------------------------------
OP_VAULT="${OP_DEV_VAULT:-Dev VM}"
GH_PAT_ITEM="${OP_GH_PAT_ITEM:-Dev VM GitHub Personal Access Token}"
OP_SA_ITEM="${OP_SA_ITEM:-Dev VM 1Password Service Account}"
GIT_SIGNING_KEY_ITEM="${OP_GIT_SIGNING_ITEM:-Dev VM Git Signing Key}"
PREFERRED_FIELD_NAMES="${OP_PREFERRED_FIELDS:-credential,token,password,dev-vm}"

# Optional full op:// overrides (skip item/field auto-detection when set).
OP_GH_PAT_REF="${OP_GH_PAT_REF:-}"
OP_SERVICE_ACCT_REF="${OP_SERVICE_ACCT_REF:-}"
OP_GIT_SIGNING_PRIVATE_REF="${OP_GIT_SIGNING_PRIVATE_REF:-}"
OP_GIT_SIGNING_PUBLIC_REF="${OP_GIT_SIGNING_PUBLIC_REF:-}"

ORB_VM_NAME="${ORB_VM_NAME:-dev-local}"
SPRITE_VM_NAME="${SPRITE_NAME:-dev-remote}"
GH_USERNAME="${OP_GH_USERNAME:-denniskempin}"

VM_SIGNING_KEY_REL=".ssh/id_ed25519_signing"
VM_GH_CONFIG_DIR_REL=".config/gh"
VM_DEV_CONFIG_DIR_REL=".config/dev-vm"
VM_SA_TOKEN_FILENAME="op-service-account-token"
VM_SA_ENV_FILENAME="env.fish"
VM_GIT_LOCAL_CONFIG_REL=".config/git/config.local"
# ------------------------------------------------------------------------------

usage() {
  cat <<EOF
Usage: scripts/vm-seed.sh <local|dev-local|remote|dev-remote>

Expected items in your 1Password "${OP_VAULT}" vault (preferred field names:
${PREFERRED_FIELD_NAMES}, any concealed/custom field, or Secure Note):
  GitHub PAT (fine-grained, repo-scoped, excluding dotfiles):
    "${GH_PAT_ITEM}"           (override: OP_GH_PAT_REF)
  Git commit-signing SSH Key (Ed25519 SSH Key item):
    "${GIT_SIGNING_KEY_ITEM}"  (overrides: OP_GIT_SIGNING_PRIVATE_REF + OP_GIT_SIGNING_PUBLIC_REF)
  Optional read-only 1Password Service Account for \`op run\` inside VMs:
    "${OP_SA_ITEM}"            (override: OP_SERVICE_ACCT_REF)
EOF
}

if [ "$#" -ne 1 ]; then
  usage >&2
  exit 1
fi

target_arg="$1"

case "${target_arg}" in
  local | dev-local)
    vm_name="${ORB_VM_NAME}"
    exec_cmd=(orb -m "${vm_name}" bash -c)
    ;;
  remote | dev-remote)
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

op_bin="$(command -v op || echo /usr/local/bin/op)"
if [ ! -x "${op_bin}" ]; then
  echo "1Password CLI (op) not found." >&2
  exit 1
fi

if ! "${op_bin}" account list >/dev/null 2>&1; then
  cat >&2 <<'EOF'
1Password CLI integration is not active on this host.
Enable "Integrate with 1Password CLI" in 1Password -> Settings -> Developer,
then re-run this script.
EOF
  exit 1
fi

extract_op_secret() {
  /usr/bin/python3 -c '
import json, sys

preferred = [x.strip().lower() for x in sys.argv[1].split(",") if x.strip()]
data = json.load(sys.stdin)
fields = data.get("fields") or []

def pick(pred):
    for f in fields:
        val = f.get("value")
        if isinstance(val, str) and val.strip() and pred(f):
            return val.strip()
    return None

def match_preferred(f):
    label = (f.get("label") or "").strip().lower()
    fid = (f.get("id") or "").strip().lower()
    return label in preferred or fid in preferred

secret = (
    pick(match_preferred)
    or pick(lambda f: f.get("type") == "CONCEALED" or f.get("purpose") == "PASSWORD")
    or pick(lambda f: f.get("id") != "notesPlain" and f.get("purpose") != "USERNAME")
    or pick(lambda f: f.get("id") == "notesPlain")
)
if not secret:
    sys.exit(1)
sys.stdout.write(secret)
' "${PREFERRED_FIELD_NAMES}"
}

read_op_item() {
  local vault="$1"
  local item="$2"
  local quiet="${3:-false}"
  local err_file item_json val rc=0

  err_file="$(mktemp)"
  if item_json="$("${op_bin}" item get "${item}" --vault "${vault}" --reveal --format json 2>"${err_file}")"; then
    rm -f "${err_file}"
  else
    rc=$?
    if [ "${quiet}" != "true" ] && [ -s "${err_file}" ]; then
      cat "${err_file}" >&2
    fi
    rm -f "${err_file}"
    return "${rc}"
  fi

  if val="$(printf '%s' "${item_json}" | extract_op_secret)"; then
    printf '%s' "${val}"
    return 0
  fi

  if [ "${quiet}" != "true" ]; then
    echo "No non-empty secret field found in \"${item}\" (vault \"${vault}\")." >&2
  fi
  return 1
}

echo "Reading scoped GitHub PAT for ${vm_name} from 1Password..."
if [ -n "${OP_GH_PAT_REF}" ]; then
  if ! gh_pat="$("${op_bin}" read "${OP_GH_PAT_REF}")"; then
    echo "Failed to read ${OP_GH_PAT_REF}." >&2
    exit 1
  fi
elif ! gh_pat="$(read_op_item "${OP_VAULT}" "${GH_PAT_ITEM}" false)"; then
  echo "Failed to read \"${GH_PAT_ITEM}\" from vault \"${OP_VAULT}\"." >&2
  echo "Create a fine-grained GitHub PAT (excluding dotfiles) in your \"${OP_VAULT}\" vault first." >&2
  exit 1
fi

sa_token=""
if [ -n "${OP_SERVICE_ACCT_REF}" ]; then
  if sa_token="$("${op_bin}" read "${OP_SERVICE_ACCT_REF}" 2>/dev/null)"; then
    echo "Read optional 1Password Service Account token (${OP_SERVICE_ACCT_REF})."
  else
    sa_token=""
    echo "Note: ${OP_SERVICE_ACCT_REF} not found; skipping OP_SERVICE_ACCOUNT_TOKEN."
  fi
elif sa_token="$(read_op_item "${OP_VAULT}" "${OP_SA_ITEM}" true)"; then
  echo "Read optional 1Password Service Account token (\"${OP_SA_ITEM}\" in \"${OP_VAULT}\")."
else
  sa_token=""
  echo "Note: \"${OP_SA_ITEM}\" not found in \"${OP_VAULT}\"; skipping OP_SERVICE_ACCOUNT_TOKEN."
fi

echo "Reading Git commit-signing key for ${vm_name} from 1Password..."
if [ -n "${OP_GIT_SIGNING_PRIVATE_REF}" ] && [ -n "${OP_GIT_SIGNING_PUBLIC_REF}" ]; then
  if ! signing_priv="$("${op_bin}" read "${OP_GIT_SIGNING_PRIVATE_REF}")"; then
    echo "Failed to read ${OP_GIT_SIGNING_PRIVATE_REF}." >&2
    exit 1
  fi
  if ! signing_pub="$("${op_bin}" read "${OP_GIT_SIGNING_PUBLIC_REF}")"; then
    echo "Failed to read ${OP_GIT_SIGNING_PUBLIC_REF}." >&2
    exit 1
  fi
else
  if ! signing_meta_json="$("${op_bin}" item get "${GIT_SIGNING_KEY_ITEM}" --vault "${OP_VAULT}" --format json)"; then
    echo "Failed to read \"${GIT_SIGNING_KEY_ITEM}\" from vault \"${OP_VAULT}\"." >&2
    echo "Create an Ed25519 SSH Key item titled \"${GIT_SIGNING_KEY_ITEM}\" in your \"${OP_VAULT}\" vault first." >&2
    exit 1
  fi

  vault_id=""
  item_id=""
  signing_pub=""
  IFS=$'\t' read -r vault_id item_id signing_pub < <(printf '%s' "${signing_meta_json}" | /usr/bin/python3 -c '
import json, sys

data = json.load(sys.stdin)
vault_id = (data.get("vault") or {}).get("id") or ""
item_id = data.get("id") or ""
pub = ""
for f in data.get("fields") or []:
    fid = (f.get("id") or "").strip().lower()
    label = (f.get("label") or "").strip().lower()
    if fid in ("public_key", "public key") or label == "public key":
        val = f.get("value")
        if isinstance(val, str) and val.strip():
            pub = val.strip()
            break
if not vault_id or not item_id:
    sys.exit(1)
sys.stdout.write(vault_id + "\t" + item_id + "\t" + pub + "\n")
')
  if [ -z "${vault_id}" ] || [ -z "${item_id}" ]; then
    echo "Failed to parse vault/item ID for \"${GIT_SIGNING_KEY_ITEM}\" in vault \"${OP_VAULT}\"." >&2
    exit 1
  fi
  if [ -z "${signing_pub}" ]; then
    if ! signing_pub="$("${op_bin}" read "op://${vault_id}/${item_id}/public key")"; then
      echo "Failed to read public key from \"${GIT_SIGNING_KEY_ITEM}\" in vault \"${OP_VAULT}\"." >&2
      exit 1
    fi
  fi
  if ! signing_priv="$("${op_bin}" read "op://${vault_id}/${item_id}/private key?ssh-format=openssh")"; then
    echo "Failed to read OpenSSH private key from \"${GIT_SIGNING_KEY_ITEM}\" in vault \"${OP_VAULT}\"." >&2
    exit 1
  fi
fi

case "${signing_priv}" in
  "-----BEGIN OPENSSH PRIVATE KEY-----"*) ;;
  *)
    echo "Signing private key for \"${GIT_SIGNING_KEY_ITEM}\" is not in OpenSSH format." >&2
    exit 1
    ;;
esac
case "${signing_pub}" in
  ssh-* | ecdsa-* | sk-*) ;;
  *)
    echo "Signing public key for \"${GIT_SIGNING_KEY_ITEM}\" does not look like an SSH public key." >&2
    exit 1
    ;;
esac

# Write gh hosts.yml directly over stdin (works pre-bootstrap and avoids touching ~/dotfiles).
printf '%s' "${gh_pat}" | TERM=dumb NO_COLOR=1 "${exec_cmd[@]}" "
  set -euo pipefail
  gh_dir=\"\${HOME}/${VM_GH_CONFIG_DIR_REL}\"
  mkdir -p \"\${gh_dir}\"
  chmod 700 \"\${gh_dir}\"
  token=\"\$(cat)\"
  install -m 600 /dev/null \"\${gh_dir}/hosts.yml\"
  (
    umask 077
    cat > \"\${gh_dir}/hosts.yml\" <<EOF
github.com:
    users:
        ${GH_USERNAME}:
            oauth_token: \${token}
    git_protocol: https
    user: ${GH_USERNAME}
    oauth_token: \${token}
EOF
  )
  chmod 600 \"\${gh_dir}/hosts.yml\"
"

if [ -n "${sa_token}" ]; then
  printf '%s' "${sa_token}" | TERM=dumb NO_COLOR=1 "${exec_cmd[@]}" "
    set -euo pipefail
    dev_dir=\"\${HOME}/${VM_DEV_CONFIG_DIR_REL}\"
    mkdir -p \"\${dev_dir}\"
    chmod 700 \"\${dev_dir}\"
    install -m 600 /dev/null \"\${dev_dir}/${VM_SA_TOKEN_FILENAME}\"
    (umask 077 && cat > \"\${dev_dir}/${VM_SA_TOKEN_FILENAME}\")
    chmod 600 \"\${dev_dir}/${VM_SA_TOKEN_FILENAME}\"
    cat > \"\${dev_dir}/${VM_SA_ENV_FILENAME}\" <<'EOF'
if test -r ~/${VM_DEV_CONFIG_DIR_REL}/${VM_SA_TOKEN_FILENAME}
    set -gx OP_SERVICE_ACCOUNT_TOKEN (string trim < ~/${VM_DEV_CONFIG_DIR_REL}/${VM_SA_TOKEN_FILENAME})
end
EOF
    chmod 600 \"\${dev_dir}/${VM_SA_ENV_FILENAME}\"
  "
fi

# Install VM commit signing keypair from 1Password, configure git local overrides, and print .pub.
printf '%s\n' "${signing_priv}" | TERM=dumb NO_COLOR=1 "${exec_cmd[@]}" "
  set -euo pipefail
  key=\"\${HOME}/${VM_SIGNING_KEY_REL}\"
  mkdir -p \"\$(dirname \"\${key}\")\"
  chmod 700 \"\${HOME}/.ssh\"
  install -m 600 /dev/null \"\${key}\"
  (umask 077 && cat > \"\${key}\")
  chmod 600 \"\${key}\"
  if command -v ssh-keygen >/dev/null 2>&1; then
    ssh-keygen -y -f \"\${key}\" >/dev/null
  fi
"

printf '%s\n' "${signing_pub}" | TERM=dumb NO_COLOR=1 "${exec_cmd[@]}" "
  set -euo pipefail
  key=\"\${HOME}/${VM_SIGNING_KEY_REL}\"
  git_local=\"\${HOME}/${VM_GIT_LOCAL_CONFIG_REL}\"
  mkdir -p \"\$(dirname \"\${git_local}\")\"
  install -m 644 /dev/null \"\${key}.pub\"
  cat > \"\${key}.pub\"
  chmod 644 \"\${key}.pub\"
  cat > \"\${git_local}\" <<EOF
[user]
	signingkey = \${key}.pub

[gpg]
	format = ssh

[commit]
	gpgsign = true

[credential \"https://github.com\"]
	helper =
	helper = !PATH=\"\\\$HOME/.nix-profile/bin:/.sprite/bin:\\\$PATH\" gh auth git-credential

[credential \"https://gist.github.com\"]
	helper =
	helper = !PATH=\"\\\$HOME/.nix-profile/bin:/.sprite/bin:\\\$PATH\" gh auth git-credential
EOF
  chmod 644 \"\${git_local}\"
  echo \"\"
  echo \"VM commit-signing public key (${vm_name}):\"
  cat \"\${key}.pub\"
  echo \"Add once at https://github.com/settings/keys as Key type 'Signing Key' (NOT Authentication Key).\"
"

echo "Seeded ${vm_name} cleanly."
