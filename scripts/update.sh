#!/usr/bin/env bash
# Manage independent updates for the macOS host (prompt security updates) and
# isolated Linux dev VMs (2-week soak delay via nixpkgs-dev / home-manager-dev).
#
# Subcommands:
#   check-host                     Check host Nix inputs, Homebrew casks, and MAS apps
#   apply-host                     Update host Nix + Homebrew pins, darwin-rebuild, brew & MAS
#   check-dev [--soak-days N]      Check dev VM Nix pins against soaked upstream (default: 14d)
#   apply-dev [--soak-days N] [--latest] [--rebuild]
#                                  Advance dev VM Nix pins (default: >=14d soak; --latest for HEAD)
set -euo pipefail

export PATH="/etc/profiles/per-user/${USER}/bin:${HOME}/.nix-profile/bin:/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin:/opt/homebrew/bin:/usr/local/bin:${PATH}"

REPO="${DOTFILES:-${HOME}/dotfiles}"
LOCK_FILE="${REPO}/flake.lock"
HOST_INPUTS=(nixpkgs nix-darwin home-manager nix-homebrew homebrew-core homebrew-cask)
DEV_INPUTS=(nixpkgs-dev home-manager-dev)

usage() {
  cat <<'EOF'
Usage: update.sh <command> [options]

Commands:
  check-host                          Check host Nix inputs, Homebrew casks, and MAS apps
  apply-host                          Update host Nix + Homebrew pins, darwin-rebuild, brew & MAS
  check-dev [--soak-days N]           Check dev VM Nix inputs against soaked upstream (default: 14d)
  apply-dev [--soak-days N] [--latest] [--rebuild]
                                      Update dev VM Nix pins (default: >=14d soak; --latest for HEAD)
EOF
}

lock_node_field() {
  local input="$1"
  local field="$2"
  jq -r --arg name "$input" --arg field "$field" '
    .nodes[.nodes.root.inputs[$name]].locked[$field] // empty
  ' "${LOCK_FILE}"
}

format_epoch_utc() {
  local epoch="$1"
  if date -u -r "${epoch}" '+%Y-%m-%d' >/dev/null 2>&1; then
    date -u -r "${epoch}" '+%Y-%m-%d'
  else
    date -u -d "@${epoch}" '+%Y-%m-%d'
  fi
}

iso_days_ago() {
  local days="$1"
  if date -u -v"-${days}d" '+%Y-%m-%dT%H:%M:%SZ' >/dev/null 2>&1; then
    date -u -v"-${days}d" '+%Y-%m-%dT%H:%M:%SZ'
  else
    date -u -d "${days} days ago" '+%Y-%m-%dT%H:%M:%SZ'
  fi
}

github_head_rev() {
  local owner="$1"
  local repo="$2"
  local ref="$3"
  git ls-remote "https://github.com/${owner}/${repo}.git" "refs/heads/${ref}" 2>/dev/null | awk '{print $1}' | head -n 1
}

github_soaked_commit() {
  local owner="$1"
  local repo="$2"
  local ref="$3"
  local until_iso="$4"
  curl -fsSL \
    -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/${owner}/${repo}/commits?sha=${ref}&until=${until_iso}&per_page=1" \
    | jq -r '.[0] | "\(.sha)\t\(.commit.committer.date)"'
}

check_flake_input_vs_head() {
  local input="$1"
  local owner repo ref locked_rev locked_ts locked_date age_days head_rev status
  owner="$(lock_node_field "$input" owner)"
  repo="$(lock_node_field "$input" repo)"
  ref="$(jq -r --arg name "$input" '.nodes[.nodes.root.inputs[$name]].original.ref // "HEAD"' "${LOCK_FILE}")"
  locked_rev="$(lock_node_field "$input" rev)"
  locked_ts="$(lock_node_field "$input" lastModified)"
  if [ -z "$locked_rev" ]; then
    printf '  %-18s not locked yet\n' "$input"
    return 0
  fi
  locked_date="$(format_epoch_utc "$locked_ts")"
  age_days="$(( ( $(date +%s) - locked_ts ) / 86400 ))"
  if [ "$ref" = "HEAD" ]; then
    head_rev="$(git ls-remote "https://github.com/${owner}/${repo}.git" HEAD 2>/dev/null | awk '{print $1}' | head -n 1)"
  else
    head_rev="$(github_head_rev "$owner" "$repo" "$ref")"
  fi
  if [ -z "$head_rev" ]; then
    status="unknown (lookup failed)"
  elif [ "$locked_rev" = "$head_rev" ]; then
    status="up to date"
  else
    status="update available (${head_rev:0:9})"
  fi
  printf '  %-18s %s (%s, %2dd old) -> %s\n' "$input" "${locked_rev:0:9}" "$locked_date" "$age_days" "$status"
}

cmd_check_host() {
  echo "==> Host Nix & Homebrew tap inputs (flake.lock vs upstream HEAD)"
  for input in "${HOST_INPUTS[@]}"; do
    check_flake_input_vs_head "$input"
  done

  echo ""
  echo "==> Non-self-updating Homebrew casks vs formulae.brew.sh"
  if command -v brew >/dev/null 2>&1; then
    local outdated=0
    local auto_skipped=0
    while read -r cask installed_ver; do
      [ -n "$cask" ] || continue
      cask_meta="$(curl -fsSL "https://formulae.brew.sh/api/cask/${cask}.json" 2>/dev/null | jq -r '[.version // "", (.auto_updates // false | tostring)] | @tsv' || true)"
      latest_ver="$(printf '%s' "$cask_meta" | cut -f1)"
      auto_updates="$(printf '%s' "$cask_meta" | cut -f2)"
      if [ "$auto_updates" = "true" ]; then
        auto_skipped=$((auto_skipped + 1))
        continue
      fi
      if [ -z "$latest_ver" ]; then
        printf '  %-24s %s -> lookup failed\n' "$cask" "$installed_ver"
      elif [ "$installed_ver" != "$latest_ver" ]; then
        printf '  %-24s %s -> %s\n' "$cask" "$installed_ver" "$latest_ver"
        outdated=$((outdated + 1))
      fi
    done < <(brew list --cask --versions 2>/dev/null)
    if [ "$outdated" -eq 0 ]; then
      echo "  All non-self-updating casks match latest Homebrew versions."
    fi
    if [ "$auto_skipped" -gt 0 ]; then
      printf '  (%d self-updating cask(s) skipped; managed by their own auto-updaters)\n' "$auto_skipped"
    fi
  else
    echo "  brew not found; skipping cask check."
  fi

  echo ""
  echo "==> Mac App Store updates"
  if command -v mas >/dev/null 2>&1; then
    mas_out="$(mas outdated || true)"
    if [ -n "$mas_out" ]; then
      printf '%s\n' "$mas_out"
    else
      echo "  All Mac App Store apps are up to date."
    fi
  else
    echo "  mas not installed (will use nix shell nixpkgs#mas on apply-host)."
  fi
}

cmd_apply_host() {
  cd "${REPO}"
  echo "==> Updating host Nix and Homebrew tap pins (dev VM pins untouched)..."
  nix flake update "${HOST_INPUTS[@]}"

  echo "==> Rebuilding macOS system..."
  sudo darwin-rebuild switch --flake "${REPO}"

  echo "==> Upgrading Homebrew formulae and non-self-updating casks..."
  export HOMEBREW_NO_AUTO_UPDATE=1
  export HOMEBREW_NO_INSTALL_FROM_API=1
  brew upgrade

  echo "==> Upgrading Mac App Store apps..."
  if command -v mas >/dev/null 2>&1; then
    mas upgrade
  else
    nix shell --inputs-from "${REPO}" nixpkgs#mas -c mas upgrade
  fi

  echo ""
  echo "Host updates applied. Review 'git diff flake.lock' and commit when ready."
}

cmd_check_dev() {
  local soak_days=14
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --soak-days)
        [ "$#" -ge 2 ] || { echo "Missing value for --soak-days" >&2; exit 2; }
        soak_days="$2"
        shift 2
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      *)
        echo "Unknown option: $1" >&2
        exit 2
        ;;
    esac
  done

  local until_iso
  until_iso="$(iso_days_ago "$soak_days")"
  echo "==> Dev VM Nix inputs (soak window: ${soak_days}d, cutoff: ${until_iso})"

  for input in "${DEV_INPUTS[@]}"; do
    local owner repo ref locked_rev locked_ts locked_date age_days soaked_line soaked_rev soaked_date status
    owner="$(lock_node_field "$input" owner)"
    repo="$(lock_node_field "$input" repo)"
    ref="$(jq -r --arg name "$input" '.nodes[.nodes.root.inputs[$name]].original.ref // "master"' "${LOCK_FILE}")"
    locked_rev="$(lock_node_field "$input" rev)"
    locked_ts="$(lock_node_field "$input" lastModified)"
    if [ -z "$locked_rev" ]; then
      printf '  %-18s not locked yet\n' "$input"
      continue
    fi
    locked_date="$(format_epoch_utc "$locked_ts")"
    age_days="$(( ( $(date +%s) - locked_ts ) / 86400 ))"
    soaked_line="$(github_soaked_commit "$owner" "$repo" "$ref" "$until_iso" 2>/dev/null || true)"
    soaked_rev="$(printf '%s' "$soaked_line" | cut -f1)"
    soaked_date="$(printf '%s' "$soaked_line" | cut -f2 | cut -dT -f1)"
    if [ -z "$soaked_rev" ]; then
      status="unknown (GitHub lookup failed)"
    elif [ "$locked_rev" = "$soaked_rev" ]; then
      status="up to date with ${soak_days}d soak"
    else
      status="soaked update ready: ${soaked_rev:0:9} (${soaked_date})"
    fi
    printf '  %-18s %s (%s, %2dd old) -> %s\n' "$input" "${locked_rev:0:9}" "$locked_date" "$age_days" "$status"
  done
}

cmd_apply_dev() {
  local soak_days=14
  local use_latest=0
  local rebuild_vms=0

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --soak-days)
        [ "$#" -ge 2 ] || { echo "Missing value for --soak-days" >&2; exit 2; }
        soak_days="$2"
        shift 2
        ;;
      --latest)
        use_latest=1
        shift
        ;;
      --rebuild)
        rebuild_vms=1
        shift
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      *)
        echo "Unknown option: $1" >&2
        exit 2
        ;;
    esac
  done

  cd "${REPO}"
  if [ "$use_latest" -eq 1 ]; then
    echo "==> Updating dev VM Nix pins to upstream HEAD (host pins untouched)..."
    nix flake update "${DEV_INPUTS[@]}"
  else
    local until_iso
    until_iso="$(iso_days_ago "$soak_days")"
    echo "==> Resolving dev VM Nix pins >= ${soak_days} days old (cutoff: ${until_iso})..."
    local np_line hm_line np_rev hm_rev
    np_line="$(github_soaked_commit NixOS nixpkgs nixpkgs-unstable "$until_iso")"
    hm_line="$(github_soaked_commit nix-community home-manager master "$until_iso")"
    np_rev="$(printf '%s' "$np_line" | cut -f1)"
    hm_rev="$(printf '%s' "$hm_line" | cut -f1)"
    if [ -z "$np_rev" ] || [ -z "$hm_rev" ]; then
      echo "Error: failed to resolve soaked commits from GitHub API." >&2
      exit 1
    fi
    echo "  nixpkgs-dev      -> ${np_rev} ($(printf '%s' "$np_line" | cut -f2))"
    echo "  home-manager-dev -> ${hm_rev} ($(printf '%s' "$hm_line" | cut -f2))"
    nix flake lock \
      --override-input nixpkgs-dev "github:NixOS/nixpkgs/${np_rev}" \
      --override-input home-manager-dev "github:nix-community/home-manager/${hm_rev}"
  fi

  if [ "$rebuild_vms" -eq 1 ]; then
    echo "==> Applying updated dev VM closure to dev-local and dev-remote..."
    dev setup local --sync-local
    dev setup remote --sync-local
  else
    echo ""
    echo "Dev VM pins updated in flake.lock (host pins untouched)."
    echo "Review 'git diff flake.lock', commit/push, then run 'dev setup local' and 'dev setup remote'"
    echo "(or re-run with --rebuild to sync locally right away)."
  fi
}

main() {
  if [ "$#" -lt 1 ]; then
    usage >&2
    exit 2
  fi
  local cmd="$1"
  shift
  case "$cmd" in
    check-host) cmd_check_host "$@" ;;
    apply-host) cmd_apply_host "$@" ;;
    check-dev)  cmd_check_dev "$@" ;;
    apply-dev)  cmd_apply_dev "$@" ;;
    -h | --help) usage ;;
    *)
      echo "Unknown command: $cmd" >&2
      usage >&2
      exit 2
      ;;
  esac
}

main "$@"
