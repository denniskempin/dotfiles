"""Unit tests for scripts/dev.py."""

from __future__ import annotations

import io
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest import mock

# Ensure scripts/ is importable regardless of working directory.
SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import dev  # noqa: E402


def _completed(
    args: list[str] | str = "",
    returncode: int = 0,
    stdout: str | bytes = "",
    stderr: str | bytes = "",
) -> subprocess.CompletedProcess:
    return subprocess.CompletedProcess(
        args=args, returncode=returncode, stdout=stdout, stderr=stderr
    )


class TestCLIParsing(unittest.TestCase):
    def test_default_attaches_to_local(self) -> None:
        args = dev.parse_args([])
        self.assertEqual(args.command, "attach")
        self.assertEqual(args.target, "local")

    def test_shorthand_local_and_remote(self) -> None:
        args_local = dev.parse_args(["local"])
        self.assertEqual(args_local.command, "attach")
        self.assertEqual(args_local.target, "local")

        args_remote = dev.parse_args(["remote"])
        self.assertEqual(args_remote.command, "attach")
        self.assertEqual(args_remote.target, "remote")

        args_dev_remote = dev.parse_args(["dev-remote"])
        self.assertEqual(args_dev_remote.command, "attach")
        self.assertEqual(args_dev_remote.target, "dev-remote")

    def test_explicit_attach(self) -> None:
        args = dev.parse_args(["attach"])
        self.assertEqual(args.command, "attach")
        self.assertEqual(args.target, "local")

        args2 = dev.parse_args(["attach", "remote"])
        self.assertEqual(args2.command, "attach")
        self.assertEqual(args2.target, "remote")

    def test_setup_flags(self) -> None:
        args = dev.parse_args(["setup", "remote", "--recreate", "--sync-local"])
        self.assertEqual(args.command, "setup")
        self.assertEqual(args.target, "remote")
        self.assertTrue(args.recreate)
        self.assertTrue(args.sync_local)
        self.assertFalse(args.allow_dirty)
        self.assertFalse(args.skip_verify)

    def test_verify_flags(self) -> None:
        args = dev.parse_args(["verify", "local", "--sign"])
        self.assertEqual(args.command, "verify")
        self.assertEqual(args.target, "local")
        self.assertTrue(args.sign)
        self.assertFalse(args.allow_local_dotfiles)

    def test_sandbox_flags(self) -> None:
        args = dev.parse_args(["sandbox", "task1", "--keep"])
        self.assertEqual(args.command, "sandbox")
        self.assertEqual(args.name, "task1")
        self.assertTrue(args.keep)

    def test_resolve_target(self) -> None:
        local = dev.resolve_target("local")
        self.assertEqual(local.kind, "local")
        self.assertEqual(local.ssh_host, "dev-local")
        self.assertEqual(local.host_key_alias, f"{dev.ORB_VM_NAME}.orb.local")

        remote = dev.resolve_target("dev-remote")
        self.assertEqual(remote.kind, "remote")
        self.assertEqual(remote.ssh_host, "dev-remote")
        self.assertEqual(remote.host_key_alias, f"{dev.SPRITE_VM_NAME}.sprite.local")

        with mock.patch.object(dev, "ORB_VM_NAME", "custom-orb"):
            custom_local = dev.resolve_target("local")
            self.assertEqual(custom_local.vm_name, "custom-orb")
            self.assertEqual(custom_local.host_key_alias, "custom-orb.orb.local")

        with mock.patch.object(dev, "SPRITE_VM_NAME", "custom-sprite"):
            custom_remote = dev.resolve_target("remote")
            self.assertEqual(custom_remote.vm_name, "custom-sprite")
            self.assertEqual(custom_remote.host_key_alias, "custom-sprite.sprite.local")

        with self.assertRaises(ValueError):
            dev.resolve_target("bogus")

    def test_clean_env_and_interactive_env(self) -> None:
        base = {
            "USER": "alice",
            "HOME": "/home/alice",
            "PATH": "/opt/homebrew/bin:/usr/bin:/usr/bin",
            "TERM": "xterm-256color",
        }
        clean = dev.clean_env(base)
        self.assertEqual(clean["TERM"], "dumb")
        self.assertEqual(clean["NO_COLOR"], "1")
        self.assertEqual(clean["PAGER"], "cat")
        self.assertTrue(clean["PATH"].startswith("/etc/profiles/per-user/alice/bin:/home/alice/.nix-profile/bin:"))
        path_parts = clean["PATH"].split(os.pathsep)
        self.assertIn("/run/current-system/sw/bin", path_parts)
        self.assertIn("/nix/var/nix/profiles/default/bin", path_parts)
        self.assertEqual(len(path_parts), len(set(path_parts)))

        inter = dev.interactive_env(base)
        self.assertEqual(inter["TERM"], "xterm-256color")
        self.assertNotIn("NO_COLOR", inter)


class TestOrbAndGitHelpers(unittest.TestCase):
    def test_orb_exists_present_and_absent(self) -> None:
        with mock.patch("dev.subprocess.run", return_value=_completed(stdout="dev-local\nother-vm\n")):
            self.assertTrue(dev.orb_exists("dev-local"))
            self.assertFalse(dev.orb_exists("missing-vm"))

    def test_check_dotfiles_repo_state_clean_dirty_unpushed(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            origin = root / "origin.git"
            repo = root / "dotfiles"
            git_env = {
                **os.environ,
                "GIT_AUTHOR_NAME": "Test User",
                "GIT_AUTHOR_EMAIL": "test@example.com",
                "GIT_COMMITTER_NAME": "Test User",
                "GIT_COMMITTER_EMAIL": "test@example.com",
                "GIT_CONFIG_NOSYSTEM": "1",
                "GIT_CONFIG_GLOBAL": "/dev/null",
            }
            subprocess.run(["git", "init", "--bare", "-q", str(origin)], env=git_env, check=True)
            subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], env=git_env, check=True)
            subprocess.run(["git", "-C", str(repo), "remote", "add", "origin", str(origin)], env=git_env, check=True)

            (repo / "README.md").write_text("initial\n")
            subprocess.run(["git", "-C", str(repo), "add", "README.md"], env=git_env, check=True)
            subprocess.run(["git", "-C", str(repo), "commit", "-q", "-m", "init"], env=git_env, check=True)
            subprocess.run(["git", "-C", str(repo), "push", "-q", "-u", "origin", "main"], env=git_env, check=True)

            # Clean and pushed
            self.assertEqual(dev.check_dotfiles_repo_state(repo), (False, 0))

            # Dirty working tree
            (repo / "untracked.txt").write_text("dirty\n")
            self.assertEqual(dev.check_dotfiles_repo_state(repo), (True, 0))

            # Committed but unpushed
            subprocess.run(["git", "-C", str(repo), "add", "untracked.txt"], env=git_env, check=True)
            subprocess.run(["git", "-C", str(repo), "commit", "-q", "-m", "local commit"], env=git_env, check=True)
            self.assertEqual(dev.check_dotfiles_repo_state(repo), (False, 1))

    def test_check_dotfiles_repo_state_warns_on_git_error(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            stderr_buf = io.StringIO()
            with mock.patch("sys.stderr", stderr_buf):
                is_dirty, unpushed = dev.check_dotfiles_repo_state(Path(tmp))
            self.assertFalse(is_dirty)
            self.assertEqual(unpushed, 0)
            self.assertIn("Warning:", stderr_buf.getvalue())


class TestSpriteUrlAuth(unittest.TestCase):
    def test_url_settings_auth_json(self) -> None:
        payload = json.dumps({"name": "dev-remote", "url_settings": {"auth": "sprite"}})
        with mock.patch("dev.subprocess.run", return_value=_completed(stdout=payload)) as run_mock:
            self.assertEqual(dev.sprite_url_auth("dev-remote"), "sprite")
            run_mock.assert_called_once()

    def test_top_level_auth_json(self) -> None:
        payload = json.dumps({"name": "dev-remote", "auth": "public"})
        with mock.patch("dev.subprocess.run", return_value=_completed(stdout=payload)):
            self.assertEqual(dev.sprite_url_auth("dev-remote"), "public")

    def test_url_auth_key_json(self) -> None:
        payload = json.dumps({"name": "dev-remote", "url_auth": "sprite"})
        with mock.patch("dev.subprocess.run", return_value=_completed(stdout=payload)):
            self.assertEqual(dev.sprite_url_auth("dev-remote"), "sprite")

    def test_secondary_sprite_info_fallback_when_api_json_lacks_auth_field(self) -> None:
        responses = [
            _completed(returncode=0, stdout=json.dumps({"name": "dev-remote", "url": "https://x.sprites.dev"})),
            _completed(returncode=0, stdout="Name: dev-remote\nAuth: sprite\n"),
        ]
        with mock.patch("dev.subprocess.run", side_effect=responses) as run_mock:
            self.assertEqual(dev.sprite_url_auth("dev-remote"), "sprite")
            self.assertEqual(run_mock.call_count, 2)
            self.assertEqual(run_mock.call_args_list[0].args[0][:2], ["sprite", "api"])
            self.assertEqual(run_mock.call_args_list[1].args[0][:2], ["sprite", "info"])

    def test_fallback_to_sprite_info_on_non_json(self) -> None:
        responses = [
            _completed(returncode=0, stdout="not-valid-json"),
            _completed(returncode=0, stdout="Name: dev-remote\nURL: https://x.sprites.dev\nAuth: sprite\n"),
        ]
        with mock.patch("dev.subprocess.run", side_effect=responses) as run_mock:
            self.assertEqual(dev.sprite_url_auth("dev-remote"), "sprite")
            self.assertEqual(run_mock.call_count, 2)
            self.assertEqual(run_mock.call_args_list[0].args[0][:2], ["sprite", "api"])
            self.assertEqual(run_mock.call_args_list[1].args[0][:2], ["sprite", "info"])

    def test_fallback_to_sprite_info_on_api_error(self) -> None:
        responses = [
            _completed(returncode=1, stderr="unknown command: api"),
            _completed(returncode=0, stdout="Name: dev-remote\nAuth: public\n"),
        ]
        with mock.patch("dev.subprocess.run", side_effect=responses):
            self.assertEqual(dev.sprite_url_auth("dev-remote"), "public")

    def test_not_found_returns_none(self) -> None:
        with mock.patch(
            "dev.subprocess.run",
            return_value=_completed(returncode=1, stderr="404 Not Found"),
        ) as run_mock:
            self.assertIsNone(dev.sprite_info_json("missing-vm"))
            run_mock.assert_called_once()

    def test_exit_zero_not_found_json_returns_none(self) -> None:
        payload = json.dumps({"status": 404, "error": "sprite not found"})
        with mock.patch("dev.subprocess.run", return_value=_completed(returncode=0, stdout=payload)) as run_mock:
            self.assertIsNone(dev.sprite_info_json("missing-vm"))
            run_mock.assert_called_once()

    def test_exit_zero_error_json_raises_when_info_also_fails(self) -> None:
        responses = [
            _completed(returncode=0, stdout=json.dumps({"error": "unauthorized"})),
            _completed(returncode=1, stderr="401 Unauthorized"),
        ]
        with mock.patch("dev.subprocess.run", side_effect=responses) as run_mock:
            with self.assertRaises(RuntimeError) as ctx:
                dev.sprite_info_json("dev-remote")
            self.assertEqual(run_mock.call_count, 2)
            self.assertIn("401 Unauthorized", str(ctx.exception))

    def test_network_500_error_raises_instead_of_returning_none(self) -> None:
        responses = [
            _completed(returncode=1, stderr="HTTP 500 Internal Server Error"),
            _completed(returncode=1, stderr="500 upstream timeout on port 4040"),
        ]
        with mock.patch("dev.subprocess.run", side_effect=responses):
            with self.assertRaises(RuntimeError) as ctx:
                dev.sprite_info_json("dev-remote")
            self.assertIn("500 upstream timeout", str(ctx.exception))

    def test_url_encodes_vm_name(self) -> None:
        payload = json.dumps({"name": "a/b", "auth": "sprite"})
        with mock.patch("dev.subprocess.run", return_value=_completed(stdout=payload)) as run_mock:
            dev.sprite_info_json("a/b")
            self.assertEqual(run_mock.call_args.args[0], ["sprite", "api", "/v1/sprites/a%2Fb"])

    def test_verify_rejects_public_auth(self) -> None:
        target = dev.resolve_target("remote")
        payload = json.dumps({"name": "dev-remote", "url_settings": {"auth": "public"}})
        with mock.patch("dev.subprocess.run", return_value=_completed(stdout=payload)) as run_mock:
            rc = dev.verify_vm(target)
            self.assertEqual(rc, 1)
            # Stops immediately after auth failure; does not proceed to guest exec.
            run_mock.assert_called_once()


class TestLocalDotfilesTarball(unittest.TestCase):
    def test_excludes_git_preserves_dotfiles_modes_and_symlinks(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / "dotfiles"
            repo.mkdir()
            subprocess.run(["git", "init", "-q", str(repo)], check=True)

            # Ignored file should not appear, while .gitignore itself and nested dotfiles MUST appear.
            (repo / ".gitignore").write_text("*.ignored\n")
            (repo / "secret.ignored").write_text("do-not-include")
            cursor_rules = repo / ".cursor" / "rules"
            cursor_rules.mkdir(parents=True)
            (cursor_rules / "example.mdc").write_text("rule content\n")

            # Regular file & executable script.
            (repo / "README.md").write_text("hello\n")
            scripts_dir = repo / "scripts"
            scripts_dir.mkdir()
            exec_script = scripts_dir / "tool.sh"
            exec_script.write_text("#!/usr/bin/env bash\necho hi\n")
            exec_script.chmod(0o755)

            # Symlink.
            link_path = repo / "link-readme"
            link_path.symlink_to("README.md")

            # Tracked file that gets deleted from working tree (should be skipped cleanly).
            deleted = repo / "deleted.txt"
            deleted.write_text("temp")

            subprocess.run(["git", "-C", str(repo), "add", "."], check=True)
            deleted.unlink()

            # Untracked unignored file (should be included).
            (repo / "untracked.txt").write_text("local edit\n")

            tarball = dev.build_local_dotfiles_tarball(repo)

        with tarfile.open(fileobj=io.BytesIO(tarball), mode="r:gz") as tf:
            members = {m.name: m for m in tf.getmembers()}

        self.assertIn(".gitignore", members)
        self.assertIn(".cursor/rules/example.mdc", members)
        self.assertIn("README.md", members)
        self.assertIn("scripts/tool.sh", members)
        self.assertIn("link-readme", members)
        self.assertIn("untracked.txt", members)
        self.assertNotIn("secret.ignored", members)
        self.assertNotIn("deleted.txt", members)
        for name in members:
            self.assertNotIn(".git", Path(name).parts)

        self.assertTrue(members["scripts/tool.sh"].mode & stat.S_IXUSR)
        self.assertTrue(members["link-readme"].issym())
        self.assertEqual(members["link-readme"].linkname, "README.md")


class TestSetupBehavior(unittest.TestCase):
    def _make_fake_dotfiles(self, root: Path) -> Path:
        repo = root / "dotfiles"
        (repo / "scripts").mkdir(parents=True)
        (repo / "scripts" / "bootstrap-linux.sh").write_text("#!/usr/bin/env bash\necho ok\n")
        return repo

    def test_missing_bootstrap_script_fails_before_touching_vm(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / "dotfiles"
            repo.mkdir()
            with mock.patch("dev.check_dotfiles_repo_state", return_value=(False, 0)):
                with mock.patch("dev.subprocess.run") as run_mock:
                    with self.assertRaises(FileNotFoundError):
                        dev.cmd_setup(dev.resolve_target("local"), recreate=True, dotfiles_dir=repo)
                    run_mock.assert_not_called()

    def test_dirty_repo_guardrail_blocks_by_default(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = self._make_fake_dotfiles(Path(tmp))
            with mock.patch("dev.check_dotfiles_repo_state", return_value=(True, 0)):
                with mock.patch("dev.subprocess.run") as run_mock:
                    rc = dev.cmd_setup(dev.resolve_target("local"), dotfiles_dir=repo)
                    self.assertEqual(rc, 1)
                    run_mock.assert_not_called()

    def test_unpushed_commits_guardrail_blocks_by_default(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = self._make_fake_dotfiles(Path(tmp))
            with mock.patch("dev.check_dotfiles_repo_state", return_value=(False, 2)):
                with mock.patch("dev.subprocess.run") as run_mock:
                    rc = dev.cmd_setup(dev.resolve_target("local"), dotfiles_dir=repo)
                    self.assertEqual(rc, 1)
                    run_mock.assert_not_called()

    def test_allow_dirty_bypasses_guardrail(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = self._make_fake_dotfiles(Path(tmp))
            with mock.patch("dev.check_dotfiles_repo_state", return_value=(True, 1)):
                with mock.patch("dev.orb_exists", return_value=True):
                    with mock.patch("dev.verify_vm", return_value=0) as verify_mock:
                        with mock.patch("dev.subprocess.run", return_value=_completed()) as run_mock:
                            rc = dev.cmd_setup(
                                dev.resolve_target("local"),
                                allow_dirty=True,
                                dotfiles_dir=repo,
                            )
                            self.assertEqual(rc, 0)
                            verify_mock.assert_called_once()
                            # Bootstrap was run without --skip-git-sync.
                            bootstrap_calls = [
                                c.args[0]
                                for c in run_mock.call_args_list
                                if "bootstrap" in " ".join(c.args[0]) or "--profile" in c.args[0]
                            ]
                            self.assertEqual(len(bootstrap_calls), 1)
                            self.assertNotIn("--skip-git-sync", bootstrap_calls[0])

    def test_sync_local_bypasses_guardrail_and_streams_tarball(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = self._make_fake_dotfiles(Path(tmp))
            with mock.patch("dev.check_dotfiles_repo_state", return_value=(True, 0)):
                with mock.patch("dev.orb_exists", return_value=True):
                    with mock.patch("dev.build_local_dotfiles_tarball", return_value=b"TARBYTES"):
                        with mock.patch("dev.verify_vm", return_value=0) as verify_mock:
                            with mock.patch("dev.subprocess.run", return_value=_completed()) as run_mock:
                                rc = dev.cmd_setup(
                                    dev.resolve_target("local"),
                                    sync_local=True,
                                    dotfiles_dir=repo,
                                )
                                self.assertEqual(rc, 0)
                                verify_mock.assert_called_once_with(
                                    dev.resolve_target("local"),
                                    sign=False,
                                    allow_local_dotfiles=True,
                                )
                                tar_calls = [
                                    c for c in run_mock.call_args_list
                                    if "tar -xzf -" in " ".join(c.args[0])
                                ]
                                self.assertEqual(len(tar_calls), 1)
                                self.assertEqual(tar_calls[0].kwargs.get("input"), b"TARBYTES")
                                self.assertIn("mktemp -d", " ".join(tar_calls[0].args[0]))
                                self.assertIn('mv "$tmp" "${HOME}/dotfiles"', " ".join(tar_calls[0].args[0]))

                                cmds = [c.args[0] for c in run_mock.call_args_list]
                                self.assertTrue(any("--skip-git-sync" in cmd for cmd in cmds))

    def test_fresh_creation_evicts_known_host(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = self._make_fake_dotfiles(Path(tmp))
            calls: list[list[str]] = []

            def fake_run(cmd: list[str], **kwargs):
                calls.append(list(cmd))
                return _completed()

            with mock.patch("dev.check_dotfiles_repo_state", return_value=(False, 0)):
                with mock.patch("dev.orb_exists", return_value=False):
                    with mock.patch("dev.verify_vm", return_value=0):
                        with mock.patch("dev.subprocess.run", side_effect=fake_run):
                            rc = dev.cmd_setup(
                                dev.resolve_target("local"),
                                recreate=False,
                                dotfiles_dir=repo,
                            )
            self.assertEqual(rc, 0)
            create_idx = next(i for i, c in enumerate(calls) if c[:2] == ["orb", "create"])
            evict_idx = calls.index(["ssh-keygen", "-R", f"{dev.ORB_VM_NAME}.orb.local"])
            self.assertLess(create_idx, evict_idx)

    def test_verify_failure_returns_nonzero_and_skips_baseline_checkpoint(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = self._make_fake_dotfiles(Path(tmp))
            calls: list[list[str]] = []

            def fake_run(cmd: list[str], **kwargs):
                calls.append(list(cmd))
                return _completed()

            with mock.patch("dev.check_dotfiles_repo_state", return_value=(False, 0)):
                with mock.patch("dev.sprite_info_json", return_value=None):
                    with mock.patch("dev.verify_vm", return_value=1):
                        with mock.patch("dev.subprocess.run", side_effect=fake_run):
                            rc = dev.cmd_setup(
                                dev.resolve_target("remote"),
                                dotfiles_dir=repo,
                            )
            self.assertEqual(rc, 1)
            self.assertFalse(any(c[:2] == ["sprite", "checkpoint"] for c in calls))

    def test_skip_verify_skips_verify_vm(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = self._make_fake_dotfiles(Path(tmp))
            with mock.patch("dev.check_dotfiles_repo_state", return_value=(False, 0)):
                with mock.patch("dev.orb_exists", return_value=True):
                    with mock.patch("dev.verify_vm") as verify_mock:
                        with mock.patch("dev.subprocess.run", return_value=_completed()):
                            rc = dev.cmd_setup(
                                dev.resolve_target("local"),
                                skip_verify=True,
                                dotfiles_dir=repo,
                            )
            self.assertEqual(rc, 0)
            verify_mock.assert_not_called()

    def test_recreate_local_evicts_known_host_after_delete(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = self._make_fake_dotfiles(Path(tmp))
            calls: list[list[str]] = []

            def fake_run(cmd: list[str], **kwargs):
                calls.append(list(cmd))
                return _completed()

            with mock.patch("dev.check_dotfiles_repo_state", return_value=(False, 0)):
                with mock.patch("dev.orb_exists", return_value=True):
                    with mock.patch("dev.verify_vm", return_value=0):
                        with mock.patch("dev.subprocess.run", side_effect=fake_run):
                            rc = dev.cmd_setup(
                                dev.resolve_target("local"),
                                recreate=True,
                                dotfiles_dir=repo,
                            )
            self.assertEqual(rc, 0)
            delete_idx = calls.index(["orb", "delete", "-f", dev.ORB_VM_NAME])
            evict_idx = calls.index(["ssh-keygen", "-R", f"{dev.ORB_VM_NAME}.orb.local"])
            create_idx = next(i for i, c in enumerate(calls) if c[:2] == ["orb", "create"])
            self.assertLess(delete_idx, evict_idx)
            self.assertLess(evict_idx, create_idx)

    def test_recreate_remote_evicts_known_host_and_creates_checkpoint(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = self._make_fake_dotfiles(Path(tmp))
            calls: list[list[str]] = []

            def fake_run(cmd: list[str], **kwargs):
                calls.append(list(cmd))
                return _completed()

            with mock.patch("dev.check_dotfiles_repo_state", return_value=(False, 0)):
                with mock.patch("dev.sprite_info_json", return_value={"name": dev.SPRITE_VM_NAME}):
                    with mock.patch("dev.verify_vm", return_value=0):
                        with mock.patch("dev.subprocess.run", side_effect=fake_run):
                            rc = dev.cmd_setup(
                                dev.resolve_target("remote"),
                                recreate=True,
                                dotfiles_dir=repo,
                            )
            self.assertEqual(rc, 0)
            destroy_idx = calls.index(["sprite", "destroy", "--force", dev.SPRITE_VM_NAME])
            evict_idx = calls.index(["ssh-keygen", "-R", f"{dev.SPRITE_VM_NAME}.sprite.local"])
            create_idx = calls.index(["sprite", "create", "--skip-console", dev.SPRITE_VM_NAME])
            checkpoint_idx = calls.index(
                ["sprite", "checkpoint", "create", "-s", dev.SPRITE_VM_NAME, "--comment", "dev setup baseline"]
            )
            self.assertLess(destroy_idx, evict_idx)
            self.assertLess(evict_idx, create_idx)
            self.assertLess(create_idx, checkpoint_idx)


class TestVerifyStages(unittest.TestCase):
    def test_local_runs_3_stages_in_order(self) -> None:
        target = dev.resolve_target("local")
        calls: list[list[str]] = []

        def fake_run(cmd: list[str], **kwargs):
            calls.append(list(cmd))
            if "printf OK" in cmd:
                return _completed(returncode=0, stdout="OK", stderr="")
            return _completed(returncode=0)

        with mock.patch("dev.subprocess.run", side_effect=fake_run):
            rc = dev.verify_vm(target, sign=True, allow_local_dotfiles=True)

        self.assertEqual(rc, 0)
        self.assertEqual(len(calls), 3)
        # Stage 1 (login bash)
        self.assertEqual(calls[0], ["orb", "-m", target.vm_name, "bash", "-lc", "printf OK"])
        # Stage 2 (guest non-SSH selfcheck)
        self.assertIn("--non-ssh", calls[1])
        self.assertIn("--allow-local-dotfiles", calls[1])
        # Stage 3 (SSH selfcheck)
        self.assertEqual(calls[2][0], "ssh")
        self.assertIn("--ssh", calls[2])
        self.assertIn("--sign", calls[2])

    def test_local_omits_optional_flags_by_default(self) -> None:
        target = dev.resolve_target("local")
        calls: list[list[str]] = []

        def fake_run(cmd: list[str], **kwargs):
            calls.append(list(cmd))
            if "printf OK" in cmd:
                return _completed(returncode=0, stdout="OK", stderr="")
            return _completed(returncode=0)

        with mock.patch("dev.subprocess.run", side_effect=fake_run):
            rc = dev.verify_vm(target, sign=False, allow_local_dotfiles=False)

        self.assertEqual(rc, 0)
        self.assertEqual(len(calls), 3)
        self.assertNotIn("--allow-local-dotfiles", calls[1])
        self.assertNotIn("--sign", calls[2])

    def test_remote_runs_4_stages_in_order(self) -> None:
        target = dev.resolve_target("remote")
        calls: list[list[str]] = []

        def fake_run(cmd: list[str], **kwargs):
            calls.append(list(cmd))
            if cmd[:2] == ["sprite", "api"]:
                return _completed(stdout=json.dumps({"url_settings": {"auth": "sprite"}}))
            if "printf OK" in cmd:
                return _completed(returncode=0, stdout="OK", stderr="")
            return _completed(returncode=0)

        with mock.patch("dev.subprocess.run", side_effect=fake_run):
            rc = dev.verify_vm(target)

        self.assertEqual(rc, 0)
        self.assertEqual(len(calls), 4)
        self.assertEqual(calls[0][:2], ["sprite", "api"])
        self.assertEqual(
            calls[1],
            ["sprite", "exec", "--no-port-forward", "-s", target.vm_name, "--", "bash", "-lc", "printf OK"],
        )
        self.assertIn("--non-ssh", calls[2])
        self.assertEqual(calls[3][0], "ssh")
        self.assertIn("--ssh", calls[3])

    def test_verify_fails_if_login_bash_emits_stderr(self) -> None:
        target = dev.resolve_target("local")
        with mock.patch(
            "dev.subprocess.run",
            return_value=_completed(returncode=0, stdout="OK", stderr="warning: locale unset\n"),
        ) as run_mock:
            rc = dev.verify_vm(target)

        self.assertEqual(rc, 1)
        run_mock.assert_called_once()

    def test_verify_stage3_failure_stops_before_stage4(self) -> None:
        target = dev.resolve_target("local")
        calls: list[list[str]] = []

        def fake_run(cmd: list[str], **kwargs):
            calls.append(list(cmd))
            if "printf OK" in cmd:
                return _completed(returncode=0, stdout="OK", stderr="")
            if "--non-ssh" in cmd:
                return _completed(returncode=1)
            return _completed(returncode=0)

        with mock.patch("dev.subprocess.run", side_effect=fake_run):
            rc = dev.verify_vm(target)

        self.assertEqual(rc, 1)
        self.assertEqual(len(calls), 2)
        self.assertFalse(any(c[0] == "ssh" for c in calls))

    def test_verify_stage4_ssh_failure_returns_1(self) -> None:
        target = dev.resolve_target("local")

        def fake_run(cmd: list[str], **kwargs):
            if "printf OK" in cmd:
                return _completed(returncode=0, stdout="OK", stderr="")
            if cmd[0] == "ssh":
                return _completed(returncode=255)
            return _completed(returncode=0)

        with mock.patch("dev.subprocess.run", side_effect=fake_run):
            rc = dev.verify_vm(target)

        self.assertEqual(rc, 1)


class TestSandbox(unittest.TestCase):
    def test_normalize_sandbox_name(self) -> None:
        self.assertEqual(dev.normalize_sandbox_name("audit1"), "sandbox-audit1")
        self.assertEqual(dev.normalize_sandbox_name("sandbox-existing"), "sandbox-existing")
        for invalid in ("   ", "sandbox-", "sandbox--bad", "UPPER", "bad/name", "a b"):
            with self.assertRaises(ValueError, msg=f"Expected ValueError for {invalid!r}"):
                dev.normalize_sandbox_name(invalid)

    def test_sandbox_destroys_by_default_and_strips_agent_sock(self) -> None:
        seen_calls: list[tuple[list[str], dict[str, str]]] = []

        def fake_run(cmd: list[str], **kwargs):
            seen_calls.append((list(cmd), dict(kwargs.get("env", {}))))
            return _completed(returncode=0)

        with mock.patch.dict(os.environ, {"SSH_AUTH_SOCK": "/tmp/1password.sock"}):
            with mock.patch("dev.sprite_url_auth", return_value="sprite") as auth_mock:
                with mock.patch("dev.subprocess.run", side_effect=fake_run):
                    rc = dev.cmd_sandbox("audit1", keep=False)

        self.assertEqual(rc, 0)
        auth_mock.assert_called_once_with("sandbox-audit1")
        self.assertEqual(seen_calls[0][0], ["sprite", "create", "--skip-console", "sandbox-audit1"])
        self.assertEqual(seen_calls[1][0], ["sprite", "console", "-s", "sandbox-audit1"])
        self.assertNotIn("SSH_AUTH_SOCK", seen_calls[1][1])
        self.assertEqual(seen_calls[2][0], ["sprite", "destroy", "--force", "sandbox-audit1"])

    def test_sandbox_keep_skips_destroy(self) -> None:
        calls: list[list[str]] = []

        def fake_run(cmd: list[str], **kwargs):
            calls.append(list(cmd))
            return _completed(returncode=0)

        with mock.patch("dev.sprite_url_auth", return_value="sprite"):
            with mock.patch("dev.subprocess.run", side_effect=fake_run):
                rc = dev.cmd_sandbox("audit2", keep=True)

        self.assertEqual(rc, 0)
        self.assertEqual(
            calls,
            [
                ["sprite", "create", "--skip-console", "sandbox-audit2"],
                ["sprite", "console", "-s", "sandbox-audit2"],
            ],
        )

    def test_sandbox_rejects_public_auth_and_still_destroys(self) -> None:
        calls: list[list[str]] = []

        def fake_run(cmd: list[str], **kwargs):
            calls.append(list(cmd))
            return _completed(returncode=0)

        with mock.patch("dev.sprite_url_auth", return_value="public"):
            with mock.patch("dev.subprocess.run", side_effect=fake_run):
                rc = dev.cmd_sandbox("audit3", keep=False)

        self.assertEqual(rc, 1)
        self.assertEqual(
            calls,
            [
                ["sprite", "create", "--skip-console", "sandbox-audit3"],
                ["sprite", "destroy", "--force", "sandbox-audit3"],
            ],
        )

    def test_sandbox_destroys_on_keyboard_interrupt(self) -> None:
        calls: list[list[str]] = []

        def fake_run(cmd: list[str], **kwargs):
            calls.append(list(cmd))
            if cmd[:2] == ["sprite", "console"]:
                raise KeyboardInterrupt
            return _completed(returncode=0)

        with mock.patch("dev.sprite_url_auth", return_value="sprite"):
            with mock.patch("dev.subprocess.run", side_effect=fake_run):
                with self.assertRaises(KeyboardInterrupt):
                    dev.cmd_sandbox("audit4", keep=False)

        self.assertEqual(
            calls,
            [
                ["sprite", "create", "--skip-console", "sandbox-audit4"],
                ["sprite", "console", "-s", "sandbox-audit4"],
                ["sprite", "destroy", "--force", "sandbox-audit4"],
            ],
        )

    def test_sandbox_warns_when_destroy_fails(self) -> None:
        stderr_buf = io.StringIO()

        def fake_run(cmd: list[str], **kwargs):
            if cmd[:2] == ["sprite", "destroy"]:
                return _completed(returncode=1)
            return _completed(returncode=0)

        with mock.patch("sys.stderr", stderr_buf):
            with mock.patch("dev.sprite_url_auth", return_value="sprite"):
                with mock.patch("dev.subprocess.run", side_effect=fake_run):
                    rc = dev.cmd_sandbox("audit5", keep=False)

        self.assertEqual(rc, 0)
        self.assertIn("Warning: failed to destroy sandbox sandbox-audit5", stderr_buf.getvalue())


if __name__ == "__main__":
    unittest.main()
