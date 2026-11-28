#!/usr/bin/env bash
# Simple end-to-end smoke check for isolated Linux dev VMs (dev-local and dev-remote).
# Clones a test repo, pushes an empty commit to a random dev-vm/* branch,
# creates a PR on dev-local when gh is authenticated (PRs are disallowed on
# dev-remote by design), and cleans up.
set -euo pipefail

repo="${DEV_VM_SELFCHECK_REPO:-denniskempin/chip8emu}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo)
      [ "$#" -ge 2 ] || { echo "Missing value for --repo" >&2; exit 2; }
      repo="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: dev-vm-selfcheck [--repo <owner/repo>]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

is_remote=0
if [ -d /.sprite ]; then
  is_remote=1
fi

if [ "$is_remote" -eq 1 ]; then
  clone_url="https://github.com/${repo}.git"
else
  clone_url="git@github.com:${repo}.git"
fi

rand_hex="$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')"
branch="dev-vm/selfcheck-$(date -u +%Y%m%d%H%M%S)-${rand_hex}"
tmpdir="$(mktemp -d)"
repo_dir="${tmpdir}/repo"
pushed=0
pr_url=""

cleanup() {
  local rc=$?
  if [ -n "$pr_url" ]; then
    (cd "$repo_dir" && gh pr close "$pr_url" --delete-branch >/dev/null 2>&1) \
      || git -C "$repo_dir" push origin --delete "$branch" >/dev/null 2>&1 \
      || true
  elif [ "$pushed" -eq 1 ]; then
    git -C "$repo_dir" push origin --delete "$branch" >/dev/null 2>&1 || true
  fi
  rm -rf "$tmpdir"
  exit "$rc"
}
trap cleanup EXIT

printf 'Cloning %s...\n' "$clone_url"
git clone --depth 1 "$clone_url" "$repo_dir"
printf '[PASS] cloned %s\n' "$repo"

git -C "$repo_dir" checkout -b "$branch"
git -C "$repo_dir" commit --allow-empty -m "selfcheck: ${branch}"
git -C "$repo_dir" push -u origin "$branch"
pushed=1
printf '[PASS] pushed %s\n' "$branch"

if [ "$is_remote" -eq 0 ] && gh auth status >/dev/null 2>&1; then
  pr_url="$(cd "$repo_dir" && gh pr create --head "$branch" --title "selfcheck: ${branch}" --body "Automated dev-vm selfcheck.")"
  printf '[PASS] created PR %s\n' "$pr_url"
elif [ "$is_remote" -eq 1 ]; then
  printf '[PASS] skipped PR creation on dev-remote (Git-only connector; PRs created on macOS/dev-local)\n'
else
  printf '[SKIP] gh pr create (gh is not authenticated on dev-local)\n'
fi

printf 'Selfcheck passed.\n'
