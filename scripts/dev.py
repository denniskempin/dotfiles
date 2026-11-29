#!/usr/bin/env python3
"""Host-side CLI for managing isolated Linux dev VMs (OrbStack & Fly.io Sprites).

Subcommands:
  dev [local|remote]            Attach to a VM (default: local)
  dev attach [local|remote]     Attach to dev-local over SSH or dev-remote via sprite console
  dev setup <local|remote>      Provision, bootstrap, and verify a VM
  dev verify <local|remote>     Run the end-to-end smoke check on a VM
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import getpass
import io
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
from typing import Sequence

ORB_VM_NAME = os.environ.get("ORB_VM_NAME", "dev-local")
ORB_VM_USER = os.environ.get("ORB_VM_USER", "denniskempin")
ORB_IMAGE = os.environ.get("ORB_IMAGE", "ubuntu:noble")
SPRITE_VM_NAME = os.environ.get("SPRITE_NAME", "dev-remote")
DEFAULT_DOTFILES = Path(os.environ.get("DOTFILES", str(Path.home() / "dotfiles")))

TARGET_ALIASES = frozenset({"local", "dev-local", "remote", "dev-remote"})


@dataclass(frozen=True)
class Target:
    kind: str  # "local" | "remote"
    ssh_host: str | None
    vm_name: str


def resolve_target(name: str) -> Target:
    """Normalize a target alias into a Target descriptor."""
    if name in ("local", "dev-local"):
        vm_name = ORB_VM_NAME
        return Target(
            kind="local",
            ssh_host="dev-local",
            vm_name=vm_name,
        )
    if name in ("remote", "dev-remote"):
        vm_name = SPRITE_VM_NAME
        return Target(
            kind="remote",
            ssh_host=None,
            vm_name=vm_name,
        )
    raise ValueError(
        f"Unknown target {name!r}; expected one of: local, dev-local, remote, dev-remote"
    )


def _ssh_target_args(target: Target) -> list[str]:
    """Return SSH -o overrides when local VM name or user differs from ssh config defaults."""
    if target.kind != "local":
        raise ValueError(f"SSH is not supported for target {target.vm_name!r} (kind={target.kind!r})")
    if target.vm_name != "dev-local" or ORB_VM_USER != "denniskempin":
        return ["-o", f"User={ORB_VM_USER}@{target.vm_name}"]
    return []


def _augmented_path(base_env: dict[str, str]) -> str:
    user = base_env.get("USER") or getpass.getuser()
    home = base_env.get("HOME") or str(Path.home())
    candidates = [
        f"/etc/profiles/per-user/{user}/bin",
        f"{home}/.nix-profile/bin",
        "/run/current-system/sw/bin",
        "/nix/var/nix/profiles/default/bin",
        "/opt/homebrew/bin",
        "/usr/local/bin",
    ]
    existing = base_env.get("PATH", "")
    if existing:
        candidates.extend(existing.split(os.pathsep))
    deduped: list[str] = []
    seen: set[str] = set()
    for entry in candidates:
        if entry and entry not in seen:
            seen.add(entry)
            deduped.append(entry)
    return os.pathsep.join(deduped)


def interactive_env(base_env: dict[str, str] | None = None) -> dict[str, str]:
    """Environment for interactive sessions (preserves real TERM)."""
    env = dict(os.environ if base_env is None else base_env)
    env["PATH"] = _augmented_path(env)
    return env


def clean_env(base_env: dict[str, str] | None = None) -> dict[str, str]:
    """Environment for non-interactive automation commands."""
    env = interactive_env(base_env)
    env["TERM"] = "dumb"
    env["NO_COLOR"] = "1"
    env["PAGER"] = "cat"
    return env


def _guest_exec_prefix(target: Target) -> list[str]:
    if target.kind == "local":
        return ["orb", "-m", target.vm_name]
    return ["sprite", "exec", "--no-port-forward", "-s", target.vm_name, "--"]


def orb_exists(vm_name: str) -> bool:
    """Return True if an OrbStack VM with vm_name exists."""
    res = subprocess.run(
        ["orb", "list", "-q"],
        env=clean_env(),
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=True,
    )
    return vm_name in {line.strip() for line in res.stdout.splitlines() if line.strip()}


def _looks_like_not_found(text: str) -> bool:
    lowered = text.lower()
    return (
        bool(re.search(r"\b404\b", lowered))
        or "not found" in lowered
        or "does not exist" in lowered
    )


def sprite_exists(vm_name: str) -> bool:
    """Return True if a Fly.io Sprite with vm_name exists."""
    res = subprocess.run(
        ["sprite", "info", "-s", vm_name],
        env=clean_env(),
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    combined = f"{res.stdout}\n{res.stderr}".strip()
    if res.returncode == 0 and res.stdout.strip():
        return True
    if _looks_like_not_found(combined):
        return False
    detail = combined or f"exit code {res.returncode}"
    raise RuntimeError(f"Failed to query Sprite {vm_name!r}: {detail}")


def check_dotfiles_repo_state(dotfiles_dir: Path) -> tuple[bool, int]:
    """Return (is_dirty, unpushed_commit_count) for the local dotfiles git checkout."""
    status_res = subprocess.run(
        ["git", "-C", str(dotfiles_dir), "status", "--porcelain"],
        env=clean_env(),
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    if status_res.returncode != 0:
        detail = (status_res.stderr or status_res.stdout).strip()
        print(
            f"Warning: git status failed in {dotfiles_dir} (rc={status_res.returncode})"
            + (f": {detail}" if detail else ""),
            file=sys.stderr,
        )
        is_dirty = False
    else:
        is_dirty = bool(status_res.stdout.strip())

    unpushed = 0
    rev_res = subprocess.run(
        ["git", "-C", str(dotfiles_dir), "rev-list", "--count", "origin/main..HEAD"],
        env=clean_env(),
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    if rev_res.returncode != 0:
        detail = (rev_res.stderr or rev_res.stdout).strip()
        print(
            f"Warning: git rev-list origin/main..HEAD failed in {dotfiles_dir} "
            f"(rc={rev_res.returncode})" + (f": {detail}" if detail else ""),
            file=sys.stderr,
        )
    else:
        try:
            unpushed = int(rev_res.stdout.strip())
        except ValueError:
            unpushed = 0

    return is_dirty, unpushed


def build_local_dotfiles_tarball(dotfiles_dir: Path) -> bytes:
    """Build an in-memory .tar.gz of tracked & unignored files, strictly excluding .git."""
    res = subprocess.run(
        ["git", "-C", str(dotfiles_dir), "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
        env=clean_env(),
        stdin=subprocess.DEVNULL,
        capture_output=True,
        check=True,
    )

    rel_paths: list[str] = []
    seen: set[str] = set()
    for raw_entry in res.stdout.split(b"\x00"):
        if not raw_entry:
            continue
        rel = os.fsdecode(raw_entry)
        while rel.startswith("./"):
            rel = rel[2:]
        if not rel or rel in seen:
            continue
        parts = Path(rel).parts
        if Path(rel).is_absolute() or ".." in parts or ".git" in parts:
            continue
        seen.add(rel)
        rel_paths.append(rel)

    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tf:
        for rel in sorted(rel_paths):
            full_path = dotfiles_dir / rel
            if not os.path.lexists(full_path):
                continue
            if full_path.is_dir() and not full_path.is_symlink():
                continue
            tf.add(str(full_path), arcname=rel, recursive=False)
    return buf.getvalue()


def cmd_attach(target: Target) -> int:
    """Attach to target VM (SSH for local OrbStack; sprite console for remote Sprite)."""
    env = interactive_env()
    if target.kind == "remote":
        env.pop("SSH_AUTH_SOCK", None)
        os.execvpe("sprite", ["sprite", "console", "-s", target.vm_name], env)
        return 0
    assert target.ssh_host is not None
    os.execvpe(
        "ssh",
        ["ssh", *_ssh_target_args(target), target.ssh_host],
        env,
    )
    return 0


def verify_vm(target: Target, *, repo: str | None = None) -> int:
    """Connect to a dev VM and run its end-to-end smoke check."""
    print(f"Verifying {target.vm_name}...")
    env = clean_env()
    selfcheck_args = ["--repo", repo] if repo else []

    if target.kind == "local":
        assert target.ssh_host is not None
        cmd = [
            "ssh",
            "-o",
            "BatchMode=yes",
            "-o",
            "ConnectTimeout=10",
            "-o",
            "StrictHostKeyChecking=accept-new",
            *_ssh_target_args(target),
            target.ssh_host,
            "~/.nix-profile/bin/dev-vm-selfcheck",
            *selfcheck_args,
        ]
    else:
        cmd = [
            *_guest_exec_prefix(target),
            "bash",
            "-c",
            'exec "${HOME}/.nix-profile/bin/dev-vm-selfcheck" "$@"',
            "--",
            *selfcheck_args,
        ]

    res = subprocess.run(cmd, env=env, stdin=subprocess.DEVNULL, check=False)
    if res.returncode != 0:
        print(f"[FAIL] selfcheck failed on {target.vm_name}", file=sys.stderr)
        return 1

    print(f"Verified {target.vm_name} cleanly.")
    return 0


def cmd_setup(
    target: Target,
    *,
    recreate: bool = False,
    sync_local: bool = False,
    allow_dirty: bool = False,
    skip_verify: bool = False,
    dotfiles_dir: Path | None = None,
) -> int:
    """Provision/recreate a VM, bootstrap it, verify it, and checkpoint new Sprites."""
    repo_dir = DEFAULT_DOTFILES if dotfiles_dir is None else dotfiles_dir
    env = clean_env()

    # 1. Dirty / unpushed dotfiles guardrail.
    is_dirty, unpushed = check_dotfiles_repo_state(repo_dir)
    if (is_dirty or unpushed > 0) and not sync_local and not allow_dirty:
        reasons = []
        if is_dirty:
            reasons.append("uncommitted local changes")
        if unpushed > 0:
            reasons.append(f"{unpushed} unpushed commit(s) ahead of origin/main")
        print(
            f"Error: {repo_dir} has {' and '.join(reasons)}.\n"
            "VM bootstrap pulls origin/main from GitHub, so local changes would be ignored.\n"
            "Either:\n"
            "  - Push your changes to origin/main first, OR\n"
            "  - Re-run with --sync-local (one-way read-only tarball sync, no .git), OR\n"
            "  - Re-run with --allow-dirty (bootstrap from origin/main anyway).",
            file=sys.stderr,
        )
        return 1

    # Validate stage-0 bootstrap script exists before touching or recreating any VM.
    bootstrap_path = repo_dir / "scripts" / "bootstrap-linux.sh"
    if not bootstrap_path.is_file():
        raise FileNotFoundError(f"Bootstrap script not found: {bootstrap_path}")

    # 2. Provision / recreate VM.
    created = False
    if target.kind == "local":
        exists = orb_exists(target.vm_name)
        if recreate and exists:
            print(f"Deleting existing OrbStack VM {target.vm_name}...")
            subprocess.run(
                ["orb", "delete", "-f", target.vm_name],
                env=env,
                stdin=subprocess.DEVNULL,
                check=True,
            )
            exists = False
        if not exists:
            print(
                f"Creating isolated OrbStack VM {target.vm_name} "
                f"({ORB_IMAGE}, user {ORB_VM_USER})..."
            )
            subprocess.run(
                ["orb", "create", "--isolated", "-u", ORB_VM_USER, ORB_IMAGE, target.vm_name],
                env=env,
                stdin=subprocess.DEVNULL,
                check=True,
            )
            created = True
        # Ensure OrbStack forwards the host 1Password SSH agent into the isolated VM.
        subprocess.run(
            ["orb", "config", "set", f"machine.{target.vm_name}.forward_ssh_agent", "true"],
            env=env,
            stdin=subprocess.DEVNULL,
            check=True,
        )
        if created:
            subprocess.run(
                ["orb", "restart", target.vm_name],
                env=env,
                stdin=subprocess.DEVNULL,
                check=True,
            )
        else:
            subprocess.run(
                ["orb", "start", target.vm_name],
                env=env,
                stdin=subprocess.DEVNULL,
                check=True,
            )
    else:
        exists = sprite_exists(target.vm_name)
        if recreate and exists:
            print(f"Destroying existing Sprite {target.vm_name}...")
            subprocess.run(
                ["sprite", "destroy", "--force", target.vm_name],
                env=env,
                stdin=subprocess.DEVNULL,
                check=True,
            )
            exists = False
        if not exists:
            print(f"Creating Sprite {target.vm_name}...")
            subprocess.run(
                ["sprite", "create", "--skip-console", target.vm_name],
                env=env,
                stdin=subprocess.DEVNULL,
                check=True,
            )
            created = True

    # 3. Optional one-way tarball sync of local dotfiles (no .git directory).
    if sync_local:
        print(f"Syncing local dotfiles (without .git) to {target.vm_name}...")
        tarball = build_local_dotfiles_tarball(repo_dir)
        subprocess.run(
            [
                *_guest_exec_prefix(target),
                "bash",
                "-c",
                'tmp="$(mktemp -d "${HOME}/.dotfiles-sync.XXXXXX")" '
                "&& trap 'rm -rf \"$tmp\"' EXIT "
                '&& tar -xzf - -C "$tmp" '
                '&& rm -rf "${HOME}/dotfiles" '
                '&& mv "$tmp" "${HOME}/dotfiles"',
            ],
            input=tarball,
            env=env,
            check=True,
        )

    # 4. Stream stage-0 bootstrap script into the VM.
    bootstrap_script = bootstrap_path.read_bytes()
    bootstrap_profile = "dev-remote" if target.kind == "remote" else "dev-local"
    bootstrap_cmd = [*_guest_exec_prefix(target), "bash", "-s", "--", "--profile", bootstrap_profile]
    print(f"==> Bootstrapping {target.vm_name} via scripts/bootstrap-linux.sh ({bootstrap_profile})...")
    subprocess.run(bootstrap_cmd, input=bootstrap_script, env=env, check=True)

    # 5. Verify VM unless skipped.
    if not skip_verify:
        print(f"==> Verifying {target.vm_name}...")
        rc = verify_vm(target)
        if rc != 0:
            return rc

    # 6. Create baseline checkpoint on newly created Sprites.
    if target.kind == "remote" and created:
        print(f"Creating baseline checkpoint on {target.vm_name}...")
        subprocess.run(
            ["sprite", "checkpoint", "create", "-s", target.vm_name, "--comment", "dev setup baseline"],
            env=env,
            stdin=subprocess.DEVNULL,
            check=True,
        )

    print(f"Completed setup for {target.vm_name} cleanly.")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="dev",
        description=(
            "Manage isolated Linux dev VMs (OrbStack local & Fly.io Sprites remote). "
            "Shorthand: `dev` attaches to local; `dev <local|remote>` attaches to that target."
        ),
    )
    subparsers = parser.add_subparsers(dest="command", required=True)

    target_choices = ["local", "dev-local", "remote", "dev-remote"]

    p_attach = subparsers.add_parser(
        "attach",
        help="Attach to dev-local over SSH or dev-remote via sprite console",
    )
    p_attach.add_argument(
        "target",
        nargs="?",
        default="local",
        choices=target_choices,
        help="Target VM (default: local)",
    )

    p_setup = subparsers.add_parser("setup", help="Provision, bootstrap, and verify a dev VM")
    p_setup.add_argument("target", choices=target_choices, help="Target VM")
    p_setup.add_argument(
        "--recreate",
        action="store_true",
        help="Destroy and recreate the VM before bootstrapping",
    )
    p_setup.add_argument(
        "--sync-local",
        action="store_true",
        help="Push local dotfiles via one-way read-only tarball (no .git)",
    )
    p_setup.add_argument(
        "--allow-dirty",
        action="store_true",
        help="Allow setup when ~/dotfiles has uncommitted or unpushed changes",
    )
    p_setup.add_argument(
        "--skip-verify",
        action="store_true",
        help="Skip post-bootstrap verification",
    )

    p_verify = subparsers.add_parser("verify", help="Run the end-to-end smoke check on a dev VM")
    p_verify.add_argument("target", choices=target_choices, help="Target VM")
    p_verify.add_argument(
        "--repo",
        default=None,
        help="GitHub owner/repo to test against (default: denniskempin/chip8emu)",
    )

    return parser


def parse_args(argv: Sequence[str] | None = None) -> argparse.Namespace:
    args_list = list(sys.argv[1:] if argv is None else argv)
    if not args_list:
        args_list = ["attach", "local"]
    elif args_list[0] in TARGET_ALIASES:
        args_list = ["attach", *args_list]
    return build_parser().parse_args(args_list)


def main(argv: Sequence[str] | None = None) -> int:
    args = parse_args(argv)
    if args.command == "attach":
        return cmd_attach(resolve_target(args.target))
    if args.command == "setup":
        return cmd_setup(
            resolve_target(args.target),
            recreate=args.recreate,
            sync_local=args.sync_local,
            allow_dirty=args.allow_dirty,
            skip_verify=args.skip_verify,
        )
    if args.command == "verify":
        return verify_vm(resolve_target(args.target), repo=args.repo)
    raise AssertionError(f"Unhandled command: {args.command}")


if __name__ == "__main__":
    try:
        sys.exit(main())
    except subprocess.CalledProcessError as exc:
        cmd_str = (
            " ".join(str(part) for part in exc.cmd)
            if isinstance(exc.cmd, (list, tuple))
            else str(exc.cmd)
        )
        print(f"Error: command failed (rc={exc.returncode}): {cmd_str}", file=sys.stderr)
        if exc.stderr:
            stderr_text = (
                exc.stderr.decode(errors="replace")
                if isinstance(exc.stderr, bytes)
                else str(exc.stderr)
            ).strip()
            if stderr_text:
                print(stderr_text, file=sys.stderr)
        sys.exit(exc.returncode or 1)
    except (ValueError, FileNotFoundError, RuntimeError) as exc:
        print(f"Error: {exc}", file=sys.stderr)
        sys.exit(1)
    except KeyboardInterrupt:
        sys.exit(130)
