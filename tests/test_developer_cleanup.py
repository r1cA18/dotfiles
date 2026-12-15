import importlib.util
from contextlib import ExitStack
import json
import os
from pathlib import Path
import subprocess
import shutil
import tempfile
import fcntl
import time
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "nix/home-manager/programs/developer-cleanup.py"
SPEC = importlib.util.spec_from_file_location("cleanup", SCRIPT)
cleanup = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(cleanup)


def stats():
    return {"candidates": 0, "cleaned": 0, "skipped": {}}


class CleanupTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.project = self.root / "project"
        self.project.mkdir()
        self.target = self.project / "target"
        self.target.mkdir()
        (self.target / ".rustc_info.json").write_text("{}")
        (self.target / "CACHEDIR.TAG").write_text("Signature: 8a477f597d28d172789f06886806bc55\n")
        (self.project / "Cargo.toml").write_text('[package]\nname="fixture"\nversion="0.1.0"\n')
        self.git(self.project, "init", "-q")
        self.idle = cleanup.Usage({}, set(), {})

    def git(self, path, *args):
        return subprocess.run(["git", "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgSign=false",
                               "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                               "-C", str(path), *args], check=True, text=True, capture_output=True)

    def repo(self, name="repo"):
        path = self.root / "Develop" / name
        path.mkdir(parents=True)
        self.git(path, "init", "-q", "-b", "main")
        (path / "README").write_text("fixture\n")
        self.git(path, "add", ".")
        self.git(path, "commit", "-qm", "fixture")
        self.git(path, "remote", "add", "origin", "https://example.invalid/project.git")
        self.git(path, "update-ref", "refs/remotes/origin/main", "HEAD")
        return path

    def clean_context(self, age=True, usage=None):
        stack = ExitStack()
        stack.enter_context(patch.object(cleanup, "old_tree", return_value=age))
        stack.enter_context(patch.object(cleanup.Usage, "read", return_value=usage or self.idle))
        return stack

    def test_only_recognized_rust_artifacts_are_discovered(self):
        (self.root / "other/target").mkdir(parents=True)
        (self.root / "other/build").mkdir(parents=True)
        (self.root / "link").symlink_to(self.project, target_is_directory=True)
        (self.project / "Package.swift").touch()
        (self.project / ".build").mkdir()
        self.assertEqual(list(cleanup.artifacts([self.root])),
                         [("rust", self.target), ("swift", self.project / ".build")])
        (self.target / "CACHEDIR.TAG").write_text("not a Cargo cache")
        self.assertEqual(list(cleanup.artifacts([self.root])), [("swift", self.project / ".build")])

    def test_age_checks_all_descendants_and_rejects_symlinks(self):
        future = time.time() + 60
        self.assertTrue(cleanup.old_tree(self.target, future))
        self.assertFalse(cleanup.old_tree(self.target, time.time() - 86400))
        nested = self.target / "debug"
        nested.mkdir()
        (nested / "new").write_text("data")
        os.utime(nested / "new", (future + 60, future + 60))
        self.assertFalse(cleanup.old_tree(self.target, future))
        (nested / "new").unlink()
        (nested / "link").symlink_to(self.project / "Cargo.toml")
        self.assertFalse(cleanup.old_tree(self.target, future))

    def test_runtime_data_and_ios_lab_are_not_scanned(self):
        for name in (".local", ".device-lab"):
            hidden = self.project / name / "nested"
            hidden.mkdir(parents=True)
            shutil.copyfile(self.project / "Cargo.toml", hidden / "Cargo.toml")
            shutil.copytree(self.target, hidden / "target")
        self.assertEqual(list(cleanup.artifacts([self.root])), [("rust", self.target)])

    def test_inventory_directory_in_develop_is_excluded_from_cleanup_scan(self):
        data = self.root / "Develop/developer-cleanup"
        data.mkdir(parents=True)
        shutil.copyfile(self.project / "Cargo.toml", data / "Cargo.toml")
        shutil.copytree(self.target, data / "target")
        self.git(data, "init", "-q")
        self.assertEqual(list(cleanup.artifacts([self.root / "Develop"], include_repos=True)), [])

    def test_scanner_does_not_keep_candidate_open_as_active_usage(self):
        opened = []
        original = Path.open
        def record(path, *args, **kwargs):
            stream = original(path, *args, **kwargs)
            opened.append(stream)
            return stream
        with patch.object(Path, "open", record):
            scanner = cleanup.artifacts([self.root])
            self.assertEqual(next(scanner), ("rust", self.target))
            self.assertTrue(all(stream.closed for stream in opened))
        scanner.close()

    def test_detached_age_check_requires_same_root_and_old_descendants(self):
        future = time.time() + 60
        original = self.target.lstat()
        detached = self.project / "detached"
        self.target.rename(detached)
        self.assertTrue(cleanup.old_tree(detached, future, renamed_root=original))
        (detached / "new").write_text("new")
        os.utime(detached / "new", (future + 1, future + 1))
        self.assertFalse(cleanup.old_tree(detached, future, renamed_root=original))
        other = self.project / "other"
        other.mkdir()
        self.assertFalse(cleanup.old_tree(other, future, renamed_root=original))

    def test_git_tracked_and_unverifiable_artifacts_are_preserved(self):
        self.git(self.project, "add", "target")
        with self.clean_context(), patch.object(cleanup, "run") as run:
            cleanup.clean_artifact("rust", self.target, True, 0, stats())
        run.assert_not_called()
        self.assertTrue(cleanup.tracked(self.root / "unknown"))

    def test_keep_marker_preserves_rust_output(self):
        (self.project / cleanup.KEEP_MARKER).touch()
        with self.clean_context(), patch.object(cleanup, "run") as run:
            cleanup.clean_artifact("rust", self.target, True, 0, stats())
        run.assert_not_called()

    def test_dry_run_never_cleans(self):
        with self.clean_context(), patch.object(cleanup, "run") as run:
            cleanup.clean_artifact("rust", self.target, False, 0, stats())
        run.assert_not_called()
        self.assertTrue(self.target.exists())

    def test_mobileandon_names_and_remote_aliases_are_protected(self):
        for name in ("MobileAndon", "mobile-andon-ios", "Mobile_Andon"):
            self.assertTrue(cleanup.protected(self.root / name / "target"))
        alias = self.root / "alias"
        alias.symlink_to(self.root / "MobileAndon", target_is_directory=True)
        self.assertTrue(cleanup.protected(alias / "target"))
        self.git(self.project, "remote", "add", "origin", "git@example.invalid:apps/MobileAndon.git")
        with self.clean_context(), patch.object(cleanup, "run") as run:
            cleanup.clean_artifact("rust", self.target, True, 0, stats())
        run.assert_not_called()
        self.project.rename(self.root / "MobileAndon")
        self.assertEqual(list(cleanup.artifacts([self.root])), [])

    def test_mobileandon_worktree_with_generic_name_is_protected(self):
        main = self.repo("MobileAndon")
        worktree = self.root / "generic-worktree"
        self.git(main, "worktree", "add", "-qb", "work", str(worktree))
        self.assertTrue(cleanup.protected_project(worktree))

    def test_scope_keeps_active_project_without_xcode_global_skip(self):
        usage = cleanup.Usage({"1": "Xcode", "2": "cargo"}, {self.root / "unrelated/target/file"},
                              {"2": self.root / "unrelated"})
        self.assertFalse(usage.busy(self.project))
        usage = cleanup.Usage({}, {self.target / "release/app"}, {})
        self.assertTrue(usage.busy(self.project))
        usage = cleanup.Usage({"2": "cargo"}, set(), {"2": self.root})
        self.assertTrue(usage.busy(self.project))

    def test_active_project_and_fresh_age_recheck_prevent_clean(self):
        busy = cleanup.Usage({}, {self.target / "app"}, {})
        with self.clean_context(usage=busy), patch.object(cleanup, "run") as run:
            cleanup.clean_artifact("rust", self.target, True, 0, stats())
        run.assert_not_called()
        with self.clean_context(), patch.object(cleanup, "old_tree", side_effect=[True, False]), \
                patch.object(cleanup, "run") as run:
            with self.assertRaises(cleanup.Busy):
                cleanup.clean_artifact("rust", self.target, True, 0, stats())
        run.assert_not_called()
        self.assertTrue((self.target / ".rustc_info.json").exists())
        with self.clean_context(), patch.object(cleanup, "run") as run:
            cleanup.clean_artifact("rust", self.target, True, 0, stats(), last_use=10)
        run.assert_not_called()
        with self.clean_context(), patch.object(cleanup.Usage, "read", side_effect=[self.idle, busy]), \
                patch.object(cleanup, "run") as run:
            with self.assertRaises(cleanup.Busy):
                cleanup.clean_artifact("rust", self.target, True, 0, stats())
        run.assert_not_called()
        self.assertTrue((self.target / ".rustc_info.json").exists())

    def test_usage_parses_nul_paths_and_fails_closed_for_unknown_builder_cwd(self):
        opened = b"p42\0ccargo\0\nfcwd\0n" + os.fsencode(self.project) + b"\0\n"
        ps = subprocess.CompletedProcess([], 0, stdout="42 /nix/store/cargo/bin/cargo\n")
        lsof = subprocess.CompletedProcess([], 0, stdout=opened)
        with patch.object(cleanup.subprocess, "run", side_effect=[ps, lsof]):
            self.assertTrue(cleanup.Usage.read().busy(self.project))
        lsof.stdout = b"p42\0ccargo\0\nf1\0n/dev/null\0\n"
        with patch.object(cleanup.subprocess, "run", side_effect=[ps, lsof]), \
                patch.object(cleanup, "alive", return_value=True):
            with self.assertRaises(cleanup.Busy):
                cleanup.Usage.read()
        with patch.object(cleanup.subprocess, "run", side_effect=[ps, lsof]), \
                patch.object(cleanup, "alive", return_value=False):
            self.assertFalse(cleanup.Usage.read().busy(self.project), "an exited build is not a blocker")

    def test_native_cargo_clean_uses_neutral_cwd_and_both_output_paths(self):
        result = stats()
        with self.clean_context(), patch.object(cleanup, "run") as run:
            cleanup.clean_artifact("rust", self.target, True, 0, result)
        command = run.call_args.args[0]
        self.assertIn("--offline", command)
        self.assertIn("--frozen", command)
        detached = Path(command[command.index("--target-dir") + 1])
        self.assertEqual(detached.name, "target")
        self.assertEqual(detached.parent.parent, self.project)
        self.assertNotEqual(detached, self.target)
        self.assertIn("build.build-dir=" + json.dumps(str(detached)), command)
        self.assertNotEqual(run.call_args.kwargs["cwd"], str(self.project))
        self.assertEqual(result["cleaned"], 1)

    def test_failure_restores_detached_output(self):
        with self.clean_context(), patch.object(cleanup, "run", side_effect=subprocess.CalledProcessError(1, ["cargo"])):
            with self.assertRaises(subprocess.CalledProcessError):
                cleanup.clean_artifact("rust", self.target, True, 0, stats())
        self.assertTrue((self.target / ".rustc_info.json").exists())
        self.assertEqual(list(self.project.glob(".developer-cleanup-*")), [])

    def test_activity_after_detach_restores_output_without_clean(self):
        busy = cleanup.Usage({}, {self.project / "src/main.rs"}, {})
        with self.clean_context(), patch.object(cleanup.Usage, "read", side_effect=[self.idle, busy]), \
                patch.object(cleanup, "run") as run:
            with self.assertRaises(cleanup.Busy):
                cleanup.clean_artifact("rust", self.target, True, 0, stats())
        run.assert_not_called()
        self.assertTrue((self.target / ".rustc_info.json").exists())

    def test_concurrent_new_target_is_never_cleaned(self):
        def clean_detached(command, **kwargs):
            self.target.mkdir()
            (self.target / "NEW_BUILD").write_text("keep")
            detached = Path(command[command.index("--target-dir") + 1])
            shutil.rmtree(detached)
        with self.clean_context(), patch.object(cleanup, "run", side_effect=clean_detached):
            cleanup.clean_artifact("rust", self.target, True, 0, stats())
        self.assertEqual((self.target / "NEW_BUILD").read_text(), "keep")
        self.assertTrue((self.project / "Cargo.toml").exists())

    def test_monitor_with_enough_space_avoids_all_heavy_work(self):
        space = shutil_usage(120)
        with patch.object(cleanup.shutil, "disk_usage", return_value=space), \
                patch.object(cleanup, "run") as run, patch.object(cleanup, "artifacts") as scan:
            result = cleanup.cleanup(self.root, True, monitor=True)
        run.assert_not_called()
        scan.assert_not_called()
        self.assertEqual(result["retention_days"], 7)

    def test_pressure_uses_three_days_and_stops_at_target(self):
        now = time.time()
        with patch.object(cleanup.shutil, "disk_usage", side_effect=[shutil_usage(90), shutil_usage(90),
                                                                    shutil_usage(155), shutil_usage(155)]), \
                patch.object(cleanup, "artifacts", return_value=[("rust", self.target)] * 2), \
                patch.object(cleanup, "clean_artifact") as clean, \
                patch.object(cleanup.time, "time", return_value=now):
            result = cleanup.cleanup(self.root, True, monitor=True)
        clean.assert_called_once()
        self.assertEqual(clean.call_args.args[3], now - 3 * 86400)
        self.assertEqual(result["skipped"]["free_space_target_reached"], 1)

    def test_build_load_counts_builders_and_reports_only_long_test_binaries(self):
        listing = "\n".join([
            "  101    01:02 /nix/store/x-cargo/bin/cargo",
            "  102    00:10 /nix/store/x-rustc/bin/rustc",
            "  103    00:11 /nix/store/x-rustc/bin/.rustc-wrapped",
            "  104 03:00:00 /Users/fixture/project/target/debug/deps/fixture-0123456789abcdef",
            "  105 1-00:00:00 /Users/fixture/project/target/aarch64-apple-darwin/debug/deps/app-0123456789abcdef",
            "  106    05:00 /Users/fixture/project/target/debug/deps/fresh-0123456789abcdef",
            "  107 09:00:00 /Applications/Fixture App.app/Contents/MacOS/Fixture App",
        ])
        result = subprocess.CompletedProcess([], 0, listing, "")
        with patch.object(cleanup.subprocess, "run", return_value=result), \
                patch.object(cleanup.os, "getloadavg", return_value=(12.345, 8.0, 4.0)):
            load = cleanup.build_load()
        self.assertEqual(load["load"], [12.35, 8.0, 4.0])
        self.assertEqual((load["cargo"], load["rustc"]), (1, 2))
        self.assertEqual([(test["pid"], test["hours"]) for test in load["stale_tests"]], [(104, 3.0), (105, 24.0)])

    def test_monitor_records_build_load_even_with_enough_space(self):
        sample = {"load": [1.0, 1.0, 1.0], "cargo": 0, "rustc": 0, "stale_tests": []}
        with patch.object(cleanup.shutil, "disk_usage", return_value=shutil_usage(120)), \
                patch.object(cleanup, "build_load", return_value=sample):
            result = cleanup.cleanup(self.root, True, monitor=True)
        self.assertEqual(result["build_load"], sample)
        with patch.object(cleanup.shutil, "disk_usage", return_value=shutil_usage(120)), \
                patch.object(cleanup, "build_load", side_effect=subprocess.TimeoutExpired("ps", 15)):
            result = cleanup.cleanup(self.root, True, monitor=True)
        self.assertNotIn("build_load", result)
        self.assertEqual(result["failures"], 0)

    def simulator_run(self, booted, processes, now, apply=True):
        devices = {"devices": {"runtime": [{"udid": udid, "name": name, "state": "Booted"}
                                           for udid, name in booted.items()]}}

        def fake(command, **kwargs):
            if command[0] == "/bin/ps":
                return subprocess.CompletedProcess(command, 0, "\n".join(processes), "")
            return subprocess.CompletedProcess(command, 0, json.dumps(devices), "")

        result = {"failures": 0}
        with patch.object(cleanup.subprocess, "run", side_effect=fake), \
                patch.object(cleanup, "simulators_available", return_value=True), \
                patch.object(cleanup, "run") as shutdown, \
                patch.object(cleanup.time, "time", return_value=now):
            cleanup.reap_simulators(apply, self.root, result)
        return [call.args[0][-1] for call in shutdown.call_args_list], result

    def test_simulator_shutdown_requires_two_idle_hours_and_keeps_used_devices(self):
        booted = {"AAAA": "agent-iPhone", "BBBB": "busy-iPhone", "CCCC": "Apple Watch MobileAndon QA"}
        processes = ["launchd_sim /Users/fixture/Library/Developer/CoreSimulator/Devices/AAAA/data/x.plist",
                     "/Users/fixture/Library/Developer/CoreSimulator/Devices/AAAA/data/Containers/Bundle/App",
                     "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild test -destination "
                     "platform=iOS Simulator,id=BBBB"]
        now = 1_000_000.0
        stopped, result = self.simulator_run(booted, processes, now)
        self.assertEqual(stopped, [])
        self.assertEqual(result["simulators"], {"booted": 3, "shutdown": 0})
        stopped, _ = self.simulator_run(booted, processes, now + 3600)
        self.assertEqual(stopped, [])
        stopped, result = self.simulator_run(booted, processes, now + 2 * 3600)
        self.assertEqual(stopped, ["AAAA"])
        self.assertEqual(result["simulators"]["shutdown"], 1)

    def test_simulator_use_resets_idle_time_and_dry_run_only_plans(self):
        booted = {"AAAA": "agent-iPhone"}
        now = 1_000_000.0
        self.simulator_run(booted, [], now)
        self.simulator_run(booted, ["/bin/zsh -c xcrun simctl launch AAAA app"], now + 3600)
        stopped, _ = self.simulator_run(booted, [], now + 2 * 3600)
        self.assertEqual(stopped, [])
        stopped, result = self.simulator_run(booted, [], now + 4 * 3600, apply=False)
        self.assertEqual(stopped, [])
        self.assertEqual(result["simulators"]["shutdown"], 0)

    def test_simulator_shutdown_fails_closed_for_xcode_and_unnamed_destinations(self):
        booted = {"AAAA": "agent-iPhone"}
        now = 1_000_000.0
        self.simulator_run(booted, [], now)
        for blocker in ("/Applications/Xcode.app/Contents/MacOS/Xcode",
                        "/usr/bin/xcodebuild test -destination platform=iOS Simulator,name=iPhone 17"):
            stopped, _ = self.simulator_run(booted, [blocker], now + 3 * 3600)
            self.assertEqual(stopped, [])
        stopped, _ = self.simulator_run(booted, ["/usr/bin/xcodebuild build -destination "
                                                 "generic/platform=iOS Simulator"], now + 3 * 3600)
        self.assertEqual(stopped, [], "idle time restarts after an unknown state")
        stopped, _ = self.simulator_run(booted, [], now + 5 * 3600)
        self.assertEqual(stopped, ["AAAA"])

    def build_units(self):
        profile = self.target / "debug"
        for folder in (".fingerprint/fixture-aaaaaaaaaaaaaaaa", ".fingerprint/fixture-bbbbbbbbbbbbbbbb",
                       "build/fixture-aaaaaaaaaaaaaaaa", "deps", "examples",
                       "incremental/fixture-old", "incremental/fixture-new"):
            (profile / folder).mkdir(parents=True, exist_ok=True)
        files = [".fingerprint/fixture-aaaaaaaaaaaaaaaa/lib-fixture", ".fingerprint/fixture-bbbbbbbbbbbbbbbb/lib-fixture",
                 "build/fixture-aaaaaaaaaaaaaaaa/output", "deps/libfixture-aaaaaaaaaaaaaaaa.rlib",
                 "deps/fixture-aaaaaaaaaaaaaaaa.fixture.1234-cgu.0.rcgu.o", "deps/fixture-aaaaaaaaaaaaaaaa",
                 "deps/libfixture-bbbbbbbbbbbbbbbb.rlib", "examples/demo-aaaaaaaaaaaaaaaa",
                 "incremental/fixture-old/s-1.bin", "incremental/fixture-new/s-2.bin", "fixture", ".cargo-lock"]
        for name in files:
            (profile / name).write_text("x")
        old = time.time() - 10 * 86400
        os.utime(profile / "incremental/fixture-old/s-1.bin", (old, old))
        os.utime(profile / "incremental/fixture-old", (old, old))
        return profile

    def read_unit(self, profile, name):
        (profile / ".fingerprint" / name / "lib-fixture").read_text()

    def test_unit_reads_are_seen_after_arming_on_apfs(self):
        profile = self.build_units()
        now = time.time()
        units = cleanup.observe_units(self.target, now, {})
        self.assertTrue(all(last is None for _, last in units.values()), "first sight has no read history")
        self.read_unit(profile, "fixture-bbbbbbbbbbbbbbbb")
        units = cleanup.observe_units(self.target, now + 10, units)
        self.assertEqual(units["debug/.fingerprint/fixture-bbbbbbbbbbbbbbbb"], [now, now + 10])
        self.assertEqual(units["debug/.fingerprint/fixture-aaaaaaaaaaaaaaaa"], [now, None])
        self.read_unit(profile, "fixture-bbbbbbbbbbbbbbbb")
        units = cleanup.observe_units(self.target, now + 20, units)
        self.assertEqual(units["debug/.fingerprint/fixture-bbbbbbbbbbbbbbbb"][1], now + 20, "a second read is visible too")

    def test_prune_removes_only_units_cargo_has_not_read(self):
        profile = self.build_units()
        now = time.time()
        units = {"debug/.fingerprint/fixture-aaaaaaaaaaaaaaaa": [now - 5 * 86400, None],
                 "debug/.fingerprint/fixture-bbbbbbbbbbbbbbbb": [now - 5 * 86400, now - 3600]}
        result = {"pruned_units": 0, "pruned_bytes": 0, "skipped": {}}
        cleanup.prune_target(self.target, True, units, now - 3 * 86400, result)
        remaining = sorted(str(path.relative_to(profile)) for path in profile.rglob("*") if path.is_file())
        self.assertEqual(remaining, [".cargo-lock", ".fingerprint/fixture-bbbbbbbbbbbbbbbb/lib-fixture",
                                     "deps/libfixture-bbbbbbbbbbbbbbbb.rlib", "fixture", "incremental/fixture-new/s-2.bin"])
        self.assertEqual(result["pruned_units"], 2)
        self.assertEqual(list(units), ["debug/.fingerprint/fixture-bbbbbbbbbbbbbbbb"])

    def test_prune_keeps_new_units_and_dry_run_and_running_builds_keep_everything(self):
        profile = self.build_units()
        now = time.time()
        before = sorted(profile.rglob("*"))
        fresh = {"debug/.fingerprint/fixture-aaaaaaaaaaaaaaaa": [now - 86400, None]}
        result = {"pruned_units": 0, "pruned_bytes": 0, "skipped": {}}
        cleanup.prune_target(self.target, True, fresh, now - 3 * 86400, result)
        stale = {"debug/.fingerprint/fixture-aaaaaaaaaaaaaaaa": [now - 5 * 86400, None]}
        cleanup.prune_target(self.target, False, dict(stale), now - 3 * 86400, result)
        with (profile / ".cargo-lock").open("rb") as build:
            fcntl.flock(build, fcntl.LOCK_EX)
            with self.assertRaises(cleanup.Busy):
                cleanup.prune_target(self.target, True, dict(stale), now - 3 * 86400, result)
        self.assertEqual(sorted(p for p in profile.rglob("*") if "incremental/fixture-old" not in str(p)),
                         sorted(p for p in before if "incremental/fixture-old" not in str(p)))
        self.assertEqual(result["pruned_units"], 1, "only the old incremental session")

    def test_freed_bytes_ignore_hardlinked_outputs(self):
        (self.target / "a").write_bytes(b"x" * 8192)
        os.link(self.target / "a", self.target / "b")
        (self.target / "c").write_bytes(b"x" * 8192)
        self.assertEqual(cleanup.freed_bytes(self.target / "a"), 0)
        self.assertGreater(cleanup.freed_bytes(self.target / "c"), 0)

    def test_daily_prunes_variants_after_three_days_while_target_keeps_seven(self):
        now = time.time()
        with patch.object(cleanup.shutil, "disk_usage", return_value=shutil_usage(120)), \
                patch.object(cleanup, "artifacts", return_value=[("rust", self.target)]), \
                patch.object(cleanup, "protected_project", return_value=False), \
                patch.object(cleanup, "finished_project", return_value=False), \
                patch.object(cleanup, "clean_artifact") as clean, \
                patch.object(cleanup, "prune_target") as prune, \
                patch.object(cleanup, "run", return_value=""), \
                patch.object(cleanup.Usage, "read", return_value=self.idle), \
                patch.object(cleanup.time, "time", return_value=now):
            cleanup.cleanup(self.root, True)
        self.assertEqual(clean.call_args.args[3], now - 7 * 86400)
        self.assertEqual(prune.call_args.args[3], now - 3 * 86400)

    def test_building_target_is_skipped_and_keeps_its_history(self):
        profile = self.build_units()
        state = self.root / "state"
        state.mkdir()
        history = {str(self.target): {"debug/.fingerprint/fixture-aaaaaaaaaaaaaaaa": [1.0, None]}}
        (state / "units.json").write_text(json.dumps(history))
        with patch.object(cleanup.shutil, "disk_usage", return_value=shutil_usage(120)), \
                patch.object(cleanup, "artifacts", return_value=[("rust", self.target)]), \
                patch.object(cleanup, "protected_project", return_value=False), \
                patch.object(cleanup, "reap_simulators"), \
                patch.object(cleanup, "clean_artifact") as clean, \
                patch.object(cleanup, "run", return_value=""), \
                patch.object(cleanup.Usage, "read", return_value=self.idle), \
                (profile / ".cargo-lock").open("rb") as build:
            fcntl.flock(build, fcntl.LOCK_EX)
            result = cleanup.cleanup(self.root, True, state=state)
        clean.assert_not_called()
        self.assertEqual(result["skipped"]["cargo_building"], 1)
        self.assertEqual(json.loads((state / "units.json").read_text()), history)

    def test_simulator_runtime_processes_and_aliases(self):
        runtime = ("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/launchd_sim "
                   "/Users/fixture/Library/Developer/CoreSimulator/Devices/AAAA-1/data/var/run/launchd_bootstrap.plist")
        processes = [runtime, "/private/var/run/com.apple.security.cryptexd/mnt/com.apple.iPhoneOS.SimulatorRuntime-x/"
                     "usr/libexec/dasd AAAA-1"]
        with patch.object(cleanup.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "\n".join(processes), "")):
            self.assertEqual(cleanup.simulator_usage({"AAAA-1"}), set())
        lower = ["/bin/zsh -c xcrun simctl install aaaa-1 app.app"]
        with patch.object(cleanup.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "\n".join(lower), "")):
            self.assertEqual(cleanup.simulator_usage({"AAAA-1"}), {"AAAA-1"})
        for blocker in ("/usr/bin/xcrun simctl io booted screenshot shot.png",
                        "/Applications/Xcode 16.app/Contents/MacOS/Xcode -psn",
                        "/Applications/Xcode 16.app/Contents/Developer/usr/bin/xcodebuild test -destination platform=iOS Simulator,name=X"):
            with patch.object(cleanup.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, blocker, "")):
                self.assertIsNone(cleanup.simulator_usage({"AAAA-1"}), blocker)

    def test_simulator_shutdown_failure_continues_with_other_devices(self):
        booted = {"AAAA": "one", "BBBB": "two"}
        now = 1_000_000.0
        self.simulator_run(booted, [], now)
        devices = {"devices": {"r": [{"udid": u, "name": n, "state": "Booted"} for u, n in booted.items()]}}
        calls = []

        def shutdown(command):
            calls.append(command[-1])
            if command[-1] == "AAAA":
                raise subprocess.CalledProcessError(1, command)

        result = {"failures": 0}
        with patch.object(cleanup.subprocess, "run", side_effect=lambda c, **k: subprocess.CompletedProcess(
                    c, 0, "" if c[0] == "/bin/ps" else json.dumps(devices), "")), \
                patch.object(cleanup, "simulators_available", return_value=True), \
                patch.object(cleanup, "run", side_effect=shutdown), \
                patch.object(cleanup.time, "time", return_value=now + 3 * 3600):
            cleanup.reap_simulators(True, self.root, result)
        self.assertEqual(sorted(calls), ["AAAA", "BBBB"])
        self.assertEqual((result["failures"], result["simulators"]["shutdown"]), (1, 1))

    def test_git_timeout_keeps_normal_retention(self):
        repo = self.repo()
        self.git(repo, "switch", "-qc", "feature/slow")
        with patch.object(cleanup, "git_output", side_effect=subprocess.TimeoutExpired("git", 30)):
            self.assertFalse(cleanup.finished_project(repo))

    def test_merged_result_is_cached_and_negative_results_expire(self):
        cache = {}
        with patch.object(cleanup, "query_merged_pr", return_value=False) as query, \
                patch.object(cleanup.time, "time", return_value=1000.0):
            cleanup.merged_pr("p", "b", "h", cache)
            cleanup.merged_pr("p", "b", "h", cache)
        self.assertEqual(query.call_count, 1)
        with patch.object(cleanup, "query_merged_pr", return_value=True) as query, \
                patch.object(cleanup.time, "time", return_value=1000.0 + 7 * 3600):
            self.assertTrue(cleanup.merged_pr("p", "b", "h", cache))
            self.assertTrue(cleanup.merged_pr("p", "b", "h", cache))
        self.assertEqual(query.call_count, 1)

    def test_target_without_cache_tag_needs_cargo_fingerprints(self):
        (self.target / "CACHEDIR.TAG").unlink()
        self.assertEqual(list(cleanup.artifacts([self.root])), [])
        (self.target / "debug/.fingerprint").mkdir(parents=True)
        self.assertEqual(list(cleanup.artifacts([self.root])), [("rust", self.target)])

    def test_merged_pull_request_requires_clean_feature_branch_at_merged_head(self):
        repo = self.repo()
        self.git(repo, "switch", "-qc", "feature/done")
        head = self.git(repo, "rev-parse", "HEAD").stdout.strip()
        merged = subprocess.CompletedProcess([], 0, json.dumps([{"headRefOid": head}]), "")
        real_run = subprocess.run

        def fake(result):
            return lambda command, **kwargs: result if command[0] == "gh" else real_run(command, **kwargs)

        with patch.object(cleanup.subprocess, "run", side_effect=fake(merged)) as run:
            self.assertTrue(cleanup.finished_project(repo))
        gh = [call for call in run.call_args_list if call.args[0][0] == "gh"]
        self.assertEqual(gh[0].args[0][:5], ["gh", "pr", "list", "--head", "feature/done"])
        other = subprocess.CompletedProcess([], 0, json.dumps([{"headRefOid": "0" * 40}]), "")
        with patch.object(cleanup.subprocess, "run", side_effect=fake(other)):
            self.assertFalse(cleanup.finished_project(repo))
        failed = subprocess.CompletedProcess([], 1, "", "auth required")
        with patch.object(cleanup.subprocess, "run", side_effect=fake(failed)):
            self.assertFalse(cleanup.finished_project(repo))
        with patch.object(cleanup.subprocess, "run", side_effect=fake(merged)):
            (repo / "notes.txt").write_text("work in progress")
            self.assertFalse(cleanup.finished_project(repo))
            (repo / "notes.txt").unlink()
            self.git(repo, "switch", "-q", "main")
            self.assertFalse(cleanup.finished_project(repo))

    def test_finished_project_uses_one_day_retention_without_pressure(self):
        now = time.time()
        with patch.object(cleanup.shutil, "disk_usage", return_value=shutil_usage(120)), \
                patch.object(cleanup, "artifacts", return_value=[("rust", self.target)]), \
                patch.object(cleanup, "finished_project", return_value=True), \
                patch.object(cleanup, "clean_artifact") as clean, \
                patch.object(cleanup, "run", return_value=""), \
                patch.object(cleanup.Usage, "read", return_value=self.idle), \
                patch.object(cleanup.time, "time", return_value=now):
            result = cleanup.cleanup(self.root, True)
        self.assertEqual(clean.call_args.args[3], now - 86400)
        self.assertEqual(result["finished_projects"], 1)
        with patch.object(cleanup.shutil, "disk_usage", return_value=shutil_usage(120)), \
                patch.object(cleanup, "artifacts", return_value=[("rust", self.target)]), \
                patch.object(cleanup, "finished_project", return_value=False), \
                patch.object(cleanup, "clean_artifact") as clean, \
                patch.object(cleanup, "run", return_value=""), \
                patch.object(cleanup.Usage, "read", return_value=self.idle), \
                patch.object(cleanup.time, "time", return_value=now):
            cleanup.cleanup(self.root, True)
        self.assertEqual(clean.call_args.args[3], now - 7 * 86400)

    def test_daily_uses_seven_days_and_preserves_ios_and_docker_volumes(self):
        derived = self.root / "Library/Developer/Xcode/DerivedData/fixture"
        derived.mkdir(parents=True)
        (derived / "build-output").write_text("keep")
        ios = self.root / "Develop/MobileAndon/.device-lab/run/DerivedData"
        ios.mkdir(parents=True)
        (ios / "build-output").write_text("keep")
        socket = self.root / ".orbstack/run/docker.sock"
        socket.parent.mkdir(parents=True)
        socket.touch()
        with patch.object(cleanup.shutil, "disk_usage", return_value=shutil_usage(120)), \
                patch.object(cleanup.Usage, "read", return_value=self.idle), \
                patch.object(cleanup, "run", return_value="") as run:
            result = cleanup.cleanup(self.root, True)
        self.assertEqual(result["failures"], 0)
        self.assertEqual(result["retention_days"], 7)
        self.assertTrue((derived / "build-output").exists())
        self.assertTrue((ios / "build-output").exists())
        commands = [call.args[0] for call in run.call_args_list]
        self.assertIn(["uv", "cache", "prune"], commands)
        docker = [cmd for cmd in commands if cmd[0] == "docker"]
        self.assertEqual(len(docker), 5)
        builder_prunes = [cmd for cmd in docker if "builder" in cmd and "prune" in cmd]
        self.assertEqual(len(builder_prunes), 2)
        self.assertIn("until=168h", builder_prunes[0])
        self.assertIn("--max-used-space", builder_prunes[1])
        self.assertIn("10GiB", builder_prunes[1])
        self.assertNotIn("until=168h", builder_prunes[1], "hard cap must not be restricted to until=168h")
        for cmd in docker:
            self.assertIn("--config", cmd)
            self.assertIn(f"unix://{socket}", cmd)
            if "prune" in cmd:
                self.assertNotIn("--all", cmd)
            self.assertNotIn("rm", cmd)

    def test_tool_failure_is_reported_and_dry_run_does_not_prune(self):
        with patch.object(cleanup.shutil, "disk_usage", return_value=shutil_usage(120)), \
                patch.object(cleanup.Usage, "read", return_value=self.idle), \
                patch.object(cleanup, "run", side_effect=subprocess.CalledProcessError(1, ["nh"])) as run:
            result = cleanup.cleanup(self.root, False)
        self.assertEqual(result["failures"], 1)
        run.assert_called_once()
        self.assertIn("--dry", run.call_args.args[0])
        self.assertIn("--no-gc", run.call_args.args[0])
        self.assertTrue(self.target.exists())

    def test_report_candidates_and_ignored_secrets_are_never_deleted(self):
        repo = self.repo()
        with patch.object(cleanup.Usage, "read", return_value=self.idle):
            report = cleanup.repository_report([repo], self.root)
            self.assertEqual(report["review_candidates"], 1)
            (repo / ".git/info/exclude").write_text(".env\n")
            (repo / ".env").write_text("fixture-secret")
            report = cleanup.repository_report([repo], self.root)
        self.assertFalse(report["deletion_enabled"])
        self.assertIn("ignored_data", report["repositories"][0]["reasons"])
        self.assertEqual((repo / ".env").read_text(), "fixture-secret")
        self.assertNotIn("fixture-secret", json.dumps(report))

    def test_report_preserves_stash_local_commits_nested_and_active_repos(self):
        repo = self.repo()
        (repo / "README").write_text("change")
        self.git(repo, "stash", "push", "-qm", "fixture")
        self.git(repo, "commit", "--allow-empty", "-qm", "local")
        nested = repo / "nested"
        nested.mkdir()
        busy = cleanup.Usage({}, {repo / "README"}, {})
        with patch.object(cleanup.Usage, "read", return_value=busy):
            report = cleanup.repository_report([repo, nested], self.root)
        reasons = report["repositories"][0]["reasons"]
        for expected in ("stash", "local_commits", "nested_repository", "active_project"):
            self.assertIn(expected, reasons)
        self.assertEqual(report["review_candidates"], 0)
        self.assertTrue(repo.is_dir())

    def test_docker_environment_cannot_select_a_remote_builder(self):
        with patch.dict(os.environ, {"DOCKER_CONTEXT": "remote", "BUILDX_BUILDER": "remote"}), \
                patch.object(cleanup.subprocess, "run") as run:
            run.return_value.stdout = ""
            cleanup.run(["docker", "version"])
        self.assertNotIn("DOCKER_CONTEXT", run.call_args.kwargs["env"])
        self.assertNotIn("BUILDX_BUILDER", run.call_args.kwargs["env"])

    def test_private_atomic_reports(self):
        path = self.root / "report.json"
        cleanup.write_json(path, {"value": 1})
        cleanup.write_json(path, {"value": 2})
        self.assertEqual(json.loads(path.read_text()), {"value": 2})
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)

    def observe(self, paths):
        with patch.object(cleanup.Usage, "read", return_value=self.idle):
            report = cleanup.repository_report(paths, self.root)
        return cleanup.update_inventory(report, self.root)

    def ledger(self):
        return json.loads((self.root / "Develop/developer-cleanup/repositories.json").read_text())["repositories"]

    def test_inventory_distinguishes_commit_creation_edit_and_observation_dates(self):
        repo = self.repo()
        os.utime(repo / "README", (1_000_000_000, 1_000_000_000))
        now = time.time()
        with patch.object(cleanup.time, "time", return_value=now):
            report = self.observe([repo])
        record = next(iter(self.ledger().values()))
        self.assertEqual(record["last_tracked_file_modified_at"], 1_000_000_000)
        self.assertGreater(record["last_tracked_file_changed_at"], 1_000_000_000)
        self.assertEqual(record["directory_created_at"], getattr(repo.stat(), "st_birthtime", None))
        self.assertEqual(record["head"], self.git(repo, "rev-parse", "HEAD").stdout.strip())
        self.assertEqual(record["first_seen_at"], now)
        self.assertEqual(record["unchanged_since"], now)
        self.assertFalse(record["age_review_candidate"])
        self.assertEqual(report["inventory"]["recorded"], 1)

    def test_inventory_requires_thirty_observed_days_and_resets_after_gaps(self):
        repo = self.repo()
        now = time.time()
        details = cleanup.repository_details(repo)
        for key in ("directory_created_at", "directory_changed_at", "last_tracked_file_modified_at", "last_tracked_file_changed_at"):
            details[key] = now - 40 * 86400
        def observe(day, reasons=None):
            reasons = reasons or []
            report = {"repositories": [{"path": "Develop/repo", "review_candidate": not reasons, "reasons": reasons}]}
            with patch.object(cleanup.time, "time", return_value=now + day * 86400), \
                    patch.object(cleanup, "repository_details", return_value=dict(details)):
                cleanup.update_inventory(report, self.root)
            return next(iter(self.ledger().values()))
        self.assertFalse(observe(0)["age_review_candidate"])
        for day in range(1, 30):
            self.assertFalse(observe(day)["age_review_candidate"])
        self.assertTrue(observe(30)["age_review_candidate"])
        self.assertFalse(observe(33)["age_review_candidate"])
        self.assertEqual(observe(34, ["active_project"])["unchanged_since"], now + 34 * 86400)
        self.assertEqual(observe(35)["unchanged_since"], now + 35 * 86400)

    def test_inventory_tracks_edits_and_ref_changes_without_file_contents(self):
        repo = self.repo()
        self.observe([repo])
        before = next(iter(self.ledger().values()))
        (repo / "README").write_text("private fixture text")
        self.observe([repo])
        edited = next(iter(self.ledger().values()))
        self.assertNotEqual(before["fingerprint"], edited["fingerprint"])
        self.assertIn("dirty", edited["reasons"])
        self.assertFalse(edited["age_review_candidate"])
        self.git(repo, "restore", "README")
        self.git(repo, "branch", "extra")
        self.observe([repo])
        self.assertNotEqual(edited["fingerprint"], next(iter(self.ledger().values()))["fingerprint"])
        data = self.root / "Develop/developer-cleanup"
        self.assertNotIn("private fixture text", "".join(path.read_text() for path in data.iterdir()))

    def test_missing_clone_retains_restoration_reference_and_single_missing_event(self):
        repo = self.repo()
        self.observe([repo])
        before = next(iter(self.ledger().values()))
        shutil.rmtree(repo)
        self.observe([])
        self.observe([])
        record = next(iter(self.ledger().values()))
        self.assertEqual(record["status"], "missing")
        for key in ("origin_url", "head", "first_seen_at", "last_seen_at", "directory_created_at"):
            self.assertEqual(record[key], before[key])
        data = self.root / "Develop/developer-cleanup"
        events = [json.loads(line) for line in (data / "repository-events.jsonl").read_text().splitlines()]
        self.assertEqual([event["type"] for event in events], ["first_seen", "missing"])
        self.assertNotIn("deleted", {event["type"] for event in events})
        self.assertIn(before["head"], (data / "repositories.md").read_text())
        self.assertIn("missing", (data / "repositories.md").read_text())

    def test_replaced_clone_keeps_both_identities(self):
        repo = self.repo()
        self.observe([repo])
        moved = repo.with_name("old-repo")
        repo.rename(moved)
        self.repo()
        self.observe([repo])
        records = list(self.ledger().values())
        self.assertEqual(len(records), 2)
        self.assertEqual({row["status"] for row in records}, {"present", "replaced"})
        self.assertNotEqual(records[0]["filesystem_identity"], records[1]["filesystem_identity"])
        self.assertTrue(moved.is_dir())

    def test_inventory_does_not_call_missing_a_workspace_outage(self):
        repo = self.repo()
        (self.root / "Workspaces").mkdir()
        repo = repo.rename(self.root / "Workspaces/repo")
        self.observe([repo])
        (self.root / "Workspaces").rename(self.root / "unmounted")
        self.observe([])
        self.assertEqual(next(iter(self.ledger().values()))["status"], "unverifiable")

    def test_inventory_does_not_recreate_an_unavailable_develop_directory(self):
        repo = self.repo()
        self.observe([repo])
        before = (self.root / "Develop/developer-cleanup/repositories.json").read_bytes()
        (self.root / "Develop").rename(self.root / "unmounted")
        with self.assertRaises(RuntimeError):
            self.observe([])
        self.assertFalse((self.root / "Develop").exists())
        self.assertEqual((self.root / "unmounted/developer-cleanup/repositories.json").read_bytes(), before)

    def test_inventory_protects_mobileandon_and_rejects_unsafe_paths(self):
        repo = self.repo("alias")
        self.git(repo, "remote", "set-url", "origin", "https://example.invalid/MobileAndon.git")
        report = {"repositories": [{"path": "Develop/alias", "review_candidate": True, "reasons": []}]}
        cleanup.update_inventory(report, self.root)
        self.assertEqual(self.ledger(), {})
        for path in ("../outside", "/tmp/outside", "Library/repo"):
            with self.assertRaises(RuntimeError):
                cleanup.inventory_path(self.root, path)

    def test_inventory_strips_remote_credentials_and_has_private_permissions(self):
        repo = self.repo()
        self.git(repo, "remote", "set-url", "origin", "https://fixture-token:fixture-password@example.invalid/repo.git?token=fixture-query#fixture-fragment")
        self.observe([repo])
        data = self.root / "Develop/developer-cleanup"
        combined = "".join(path.read_text() for path in data.iterdir())
        for secret in ("fixture-token", "fixture-password", "fixture-query", "fixture-fragment"):
            self.assertNotIn(secret, combined)
        self.assertIn("https://example.invalid/repo.git", combined)
        self.assertEqual(data.stat().st_mode & 0o777, 0o700)
        for path in data.iterdir():
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(cleanup.safe_origin("git@example.invalid:owner/repo.git"), "git@example.invalid:owner/repo.git")
        self.assertEqual(cleanup.safe_origin("fixture-token@example.invalid:repo.git"), "example.invalid:repo.git")
        self.assertEqual(cleanup.safe_origin("ssh://git@example.invalid:2222/owner/repo.git"), "ssh://git@example.invalid:2222/owner/repo.git")
        self.assertIsNone(cleanup.safe_origin("https://example.invalid/repo\ninvalid"))

    def test_inventory_journal_survives_a_summary_write_failure(self):
        repo = self.repo()
        self.observe([repo])
        before = self.ledger()
        (repo / "README").write_text("change")
        with patch.object(cleanup, "write_json", side_effect=OSError("fixture write failure")):
            with self.assertRaises(OSError):
                self.observe([repo])
        self.assertEqual(self.ledger(), before)
        events = (self.root / "Develop/developer-cleanup/repository-events.jsonl").read_text().splitlines()
        self.assertEqual(json.loads(events[-1])["type"], "changed")

    def test_inventory_only_refreshes_candidates_without_cleanup_or_losing_full_report(self):
        repo = self.repo()
        state = self.root / ".local/state/developer-cleanup"
        state.mkdir(parents=True)
        with patch.object(cleanup.Usage, "read", return_value=self.idle):
            report = cleanup.repository_report([repo], self.root)
        report["repositories"].append({"path": "Develop/blocked", "review_candidate": False, "reasons": ["dirty"]})
        cleanup.write_json(state / "repo-report.json", report)
        original = (state / "repo-report.json").read_bytes()
        with patch.object(cleanup.Usage, "read", return_value=self.idle), patch.object(cleanup, "run") as run:
            result = cleanup.refresh_inventory(self.root, state)
        run.assert_not_called()
        self.assertEqual(result["recorded"], 1)
        self.assertEqual((state / "repo-report.json").read_bytes(), original)
        self.assertTrue((state / "inventory-report.json").exists())
        shutil.rmtree(repo)
        with patch.object(cleanup.Usage, "read", return_value=self.idle):
            cleanup.refresh_inventory(self.root, state)
        self.assertEqual(next(iter(self.ledger().values()))["status"], "missing")

    def test_inventory_only_preserves_nested_topology_from_full_report(self):
        repo = self.repo()
        state = self.root / ".local/state/developer-cleanup"
        state.mkdir(parents=True)
        cleanup.write_json(state / "repo-report.json", {"repositories": [
            {"path": "Develop/repo", "review_candidate": True, "reasons": []},
            {"path": "Develop/repo/nested", "review_candidate": False, "reasons": ["dirty"]}]})
        with patch.object(cleanup.Usage, "read", return_value=self.idle):
            cleanup.refresh_inventory(self.root, state)
        report = json.loads((state / "inventory-report.json").read_text())
        self.assertIn("nested_repository", report["repositories"][0]["reasons"])
        self.assertEqual(self.ledger(), {})

    def test_corrupt_inventory_is_preserved_and_stops_refresh(self):
        repo = self.repo()
        data = self.root / "Develop/developer-cleanup"
        data.mkdir(parents=True)
        (data / "repositories.json").write_text("invalid fixture")
        with self.assertRaises(ValueError):
            self.observe([repo])
        self.assertEqual((data / "repositories.json").read_text(), "invalid fixture")

    def test_daily_creates_inventory_and_keeps_clones_in_dry_run(self):
        repo = self.repo()
        state = self.root / ".local/state/developer-cleanup"
        state.mkdir(parents=True)
        with patch.object(cleanup.shutil, "disk_usage", return_value=shutil_usage(120)), \
                patch.object(cleanup.Usage, "read", return_value=self.idle), \
                patch.object(cleanup, "run", return_value=""):
            result = cleanup.cleanup(self.root, False, state=state)
        self.assertEqual(result["failures"], 0)
        self.assertEqual(len(self.ledger()), 1)
        report = json.loads((state / "repo-report.json").read_text())
        self.assertEqual(report["inventory"]["recorded"], 1)
        self.assertFalse(report["deletion_enabled"])
        self.assertTrue((repo / "README").exists())

    def test_daily_reports_inventory_failure_without_overwriting_corrupt_data(self):
        self.repo()
        state = self.root / ".local/state/developer-cleanup"
        state.mkdir(parents=True)
        data = self.root / "Develop/developer-cleanup"
        data.mkdir(parents=True)
        (data / "repositories.json").write_text("invalid fixture")
        with patch.object(cleanup.shutil, "disk_usage", return_value=shutil_usage(120)), \
                patch.object(cleanup.Usage, "read", return_value=self.idle), \
                patch.object(cleanup, "run", return_value=""):
            result = cleanup.cleanup(self.root, False, state=state)
        self.assertEqual(result["failures"], 1)
        self.assertEqual((data / "repositories.json").read_text(), "invalid fixture")
        self.assertEqual(json.loads((state / "repo-report.json").read_text())["review_candidates"], 1)

    def node_project(self, name="web"):
        repo = self.repo(name)
        (repo / "package.json").write_text("{}")
        modules = repo / "node_modules"
        (modules / "dep").mkdir(parents=True)
        (modules / "dep/index.js").write_text("")
        (repo / ".gitignore").write_text("node_modules\n")
        return repo, modules

    def age(self, *paths, days=30):
        past = time.time() - days * 86400
        for path in paths:
            for entry in [path, *path.rglob("*")] if path.is_dir() else [path]:
                os.utime(entry, (past, past), follow_symlinks=False)

    def git_activity(self, repo):
        return [Path(self.git(repo, "rev-parse", "--path-format=absolute", "--git-path", name).stdout.strip())
                for name in ("logs/HEAD",)]

    def test_dependency_output_needs_its_manifest(self):
        repo, modules = self.node_project()
        venv = repo / ".venv"
        venv.mkdir()
        (repo / "plain/node_modules").mkdir(parents=True)
        found = set(cleanup.artifacts([self.root / "Develop"]))
        self.assertIn(("node", modules), found)
        self.assertNotIn(("venv", venv), found)
        self.assertNotIn(("node", repo / "plain/node_modules"), found)
        (venv / "pyvenv.cfg").write_text("home = /usr\n")
        self.assertIn(("venv", venv), set(cleanup.artifacts([self.root / "Develop"])))

    def test_idle_dependency_output_is_removed_only_with_apply(self):
        repo, modules = self.node_project()
        self.age(modules, repo / "package.json", *self.git_activity(repo))
        cutoff = time.time() - 14 * 86400
        with patch.object(cleanup.Usage, "read", return_value=self.idle):
            result = stats()
            cleanup.clean_build_output("node", modules, False, cutoff, result)
            self.assertEqual(result["candidates"], 1)
            self.assertTrue(modules.exists())
            cleanup.clean_build_output("node", modules, True, cutoff, result)
        self.assertFalse(modules.exists())
        self.assertEqual(result["cleaned"], 1)
        self.assertEqual(list(repo.glob(".developer-cleanup-*")), [])
        self.assertTrue((repo / "package.json").exists())

    def test_recent_activity_marker_and_busy_keep_dependency_output(self):
        repo, modules = self.node_project()
        cutoff = time.time() - 14 * 86400
        with patch.object(cleanup.Usage, "read", return_value=self.idle):
            result = stats()
            cleanup.clean_build_output("node", modules, True, cutoff, result)
            self.assertEqual(result["skipped"], {"recent_project": 1})
            self.age(modules, repo / "package.json", *self.git_activity(repo))
            (repo.parent / cleanup.KEEP_MARKER).touch()
            cleanup.clean_build_output("node", modules, True, cutoff, result)
            self.assertEqual(result["skipped"]["protected_or_kept"], 1)
            (repo.parent / cleanup.KEEP_MARKER).unlink()
        busy = cleanup.Usage({}, {modules / "dep/index.js"}, {})
        with patch.object(cleanup.Usage, "read", return_value=busy):
            cleanup.clean_build_output("node", modules, True, cutoff, result)
        self.assertEqual(result["skipped"]["active_project"], 1)
        self.assertTrue((modules / "dep/index.js").exists())

    def test_output_restored_when_project_becomes_active_after_detach(self):
        repo, modules = self.node_project()
        self.age(modules, repo / "package.json", *self.git_activity(repo))
        busy = cleanup.Usage({}, {repo / "package.json"}, {})
        with patch.object(cleanup.Usage, "read", side_effect=[self.idle, busy]):
            with self.assertRaises(cleanup.Busy):
                cleanup.clean_build_output("node", modules, True, time.time() - 14 * 86400, stats())
        self.assertTrue((modules / "dep/index.js").exists())
        self.assertEqual(list(repo.glob(".developer-cleanup-*")), [])

    def test_untracked_project_output_is_kept(self):
        project = self.root / "loose"
        (project / "node_modules").mkdir(parents=True)
        (project / "package.json").write_text("{}")
        self.age(project)
        result = stats()
        with patch.object(cleanup.Usage, "read", return_value=self.idle):
            cleanup.clean_build_output("node", project / "node_modules", True, time.time() - 86400, result)
        self.assertEqual(result["skipped"], {"protected_or_kept": 1})
        self.assertTrue((project / "node_modules").exists())

    def test_old_derived_data_is_removed_and_recent_or_protected_is_kept(self):
        root = self.root / "Library/Developer/Xcode/DerivedData"
        old, recent, ios = root / "App-old", root / "App-new", root / "MobileAndon-abc"
        for path in (old, recent, ios):
            (path / "Build").mkdir(parents=True)
            (path / "info.plist").write_text("")
        self.age(old, ios)
        result = stats()
        cutoff = time.time() - 14 * 86400
        with patch.object(cleanup.Usage, "read", return_value=self.idle):
            for path in cleanup.derived_data(self.root):
                cleanup.clean_derived_data(path, True, cutoff, result)
        self.assertFalse(old.exists())
        self.assertTrue(recent.exists())
        self.assertTrue(ios.exists())
        self.assertEqual(result["cleaned"], 1)
        self.assertEqual(result["skipped"], {"recent_derived_data": 1, "protected_or_kept": 1})

    def test_daily_prunes_unused_package_caches_outside_projects(self):
        with patch.object(cleanup.shutil, "disk_usage", return_value=shutil_usage(120)), \
                patch.object(cleanup.Usage, "read", return_value=self.idle), \
                patch.object(cleanup, "run", return_value="") as run:
            cleanup.cleanup(self.root, True)
        calls = {tuple(call.args[0]): call.kwargs.get("cwd") for call in run.call_args_list}
        for command in (("pnpm", "store", "prune"), ("cargo-cache", "--autoclean"), ("uv", "cache", "prune")):
            self.assertIn(command, calls)
            self.assertNotIn(str(self.root), calls[command])
        busy = cleanup.Usage({"1": "cargo"}, set(), {"1": self.root / "elsewhere"})
        with patch.object(cleanup.shutil, "disk_usage", return_value=shutil_usage(120)), \
                patch.object(cleanup.Usage, "read", return_value=busy), \
                patch.object(cleanup, "run", return_value="") as run:
            result = cleanup.cleanup(self.root, True)
        self.assertNotIn(["cargo-cache", "--autoclean"], [call.args[0] for call in run.call_args_list])
        self.assertEqual(result["skipped"]["cargo_running"], 1)

    def test_r1hn_session_and_workspace_links_protect_repositories(self):
        repo = self.repo("protected-by-r1hn")
        sub = self.repo("linked-subrepo")
        ws = self.repo("parent-ws")
        (ws / "repos.json").write_text('{"sub": "https://example.invalid/linked-subrepo.git"}\n')
        (ws / "repos").mkdir()
        (ws / "repos/sub").symlink_to(sub, target_is_directory=True)
        meta_dir = self.root / ".local/state/r1hn/sessions/sess-1"
        meta_dir.mkdir(parents=True)
        (meta_dir / "meta.json").write_text(json.dumps({"state": "running", "cwd": str(repo)}))
        with patch.object(cleanup.Usage, "read", return_value=self.idle):
            report = cleanup.repository_report([repo, sub, ws], self.root)
        by_path = {entry["path"]: entry for entry in report["repositories"]}
        self.assertIn("r1hn_session_active", by_path["Develop/protected-by-r1hn"]["reasons"])
        self.assertFalse(by_path["Develop/protected-by-r1hn"]["review_candidate"])
        self.assertIn("workspace_referenced", by_path["Develop/linked-subrepo"]["reasons"])
        self.assertFalse(by_path["Develop/linked-subrepo"]["review_candidate"])

    def test_archive_repositories_removes_aged_clean_repo_logs_reason_and_detects_churn(self):
        old_repo = self.repo("idle-clean")
        env_repo = self.repo("has-env")
        (env_repo / ".gitignore").write_text(".env\n")
        self.git(env_repo, "add", ".gitignore")
        self.git(env_repo, "commit", "-qm", "ignore env")
        self.git(env_repo, "update-ref", "refs/remotes/origin/main", "HEAD")
        (env_repo / ".env").write_text("SECRET=1\n")

        state = self.root / ".local/state/developer-cleanup"
        state.mkdir(parents=True)
        old_ts = time.time() - 45 * 86400
        with patch.object(cleanup.Usage, "read", return_value=self.idle):
            report = cleanup.repository_report([old_repo, env_repo], self.root)
            cleanup.update_inventory(report, self.root)
            # Backdate observation anchors to simulate 45 days of idleness.
            for entry in report["repositories"]:
                obs = entry.get("observation")
                if obs:
                    for key in ("unchanged_since", "directory_changed_at",
                                "last_tracked_file_modified_at", "last_tracked_file_changed_at",
                                "directory_created_at"):
                        obs[key] = old_ts
            result = cleanup.archive_repositories(report, self.root, state, apply=True, retention_days=30)

        self.assertEqual(result["archived"], 1)
        self.assertFalse(old_repo.exists())
        self.assertTrue(env_repo.exists())
        log_entries = cleanup.load_archive_log(state / "archive-log.jsonl")
        self.assertEqual(len(log_entries), 1)
        self.assertEqual(log_entries[0]["path"], "Develop/idle-clean")
        self.assertIn("idle_days=", log_entries[0]["reason"])
        self.assertEqual(log_entries[0]["restore_command"], "ghq get https://example.invalid/project.git")
        archived_md = (self.root / "Develop/developer-cleanup/archived.md").read_text()
        self.assertIn("Develop/idle-clean", archived_md)

        # Simulating re-clone within 14 days must trigger reclone_churn regression warning.
        old_repo.mkdir(parents=True)
        churn = cleanup.detect_reclone_churn(self.root, log_entries, churn_window_days=14)
        self.assertEqual(len(churn), 1)
        self.assertEqual(churn[0]["code"], "reclone_churn")

    def test_docker_cleanup_reclaims_aged_containers_caps_buildkit_and_prunes_only_disposable_volumes(self):
        socket = self.root / ".orbstack/run/docker.sock"
        socket.parent.mkdir(parents=True)
        socket.touch()
        state = self.root / "state"
        state.mkdir()
        now = 1_800_000_000.0
        old_iso = "2026-10-01T00:00:00.123456789Z"
        recent_iso = datetime_iso(now - 3600)
        containers = [
            {"Id": "old-exited", "Name": "/old-worker", "Config": {"Labels": {}},
             "State": {"Running": False, "Status": "exited", "FinishedAt": old_iso}},
            {"Id": "created-never-started", "Name": "/created-worker", "Config": {"Labels": {}},
             "State": {"Running": False, "Status": "created", "FinishedAt": old_iso}},
            {"Id": "recent-exited", "Name": "/recent-worker", "Config": {"Labels": {}},
             "State": {"Running": False, "Status": "exited", "FinishedAt": recent_iso}},
            {"Id": "still-running", "Name": "/live-worker", "Config": {"Labels": {}},
             "State": {"Running": True, "Status": "running", "FinishedAt": old_iso}},
            {"Id": "protected-ma", "Name": "/mobile-andon-qa", "Config": {"Labels": {}},
             "State": {"Running": False, "Status": "exited", "FinishedAt": old_iso}},
            {"Id": "kept-label", "Name": "/keep-me", "Config": {"Labels": {"developer-cleanup.keep": "true"}},
             "State": {"Running": False, "Status": "exited", "FinishedAt": old_iso}},
        ]
        volumes = [
            {"Name": "proj-cargo-target", "CreatedAt": old_iso, "Labels": {}},
            {"Name": "proj-rust-target", "CreatedAt": old_iso, "Labels": {}},
            {"Name": "proj-cargo-cache", "CreatedAt": old_iso, "Labels": {}},
            {"Name": "proj-rustup", "CreatedAt": old_iso, "Labels": {}},
            {"Name": "proj-venv", "CreatedAt": old_iso, "Labels": {}},
            {"Name": "e2e_postgres", "CreatedAt": old_iso, "Labels": {}},
            {"Name": "recently-unmounted-cargo-cache", "CreatedAt": old_iso, "Labels": {}},
            {"Name": "recent-cargo-target", "CreatedAt": recent_iso, "Labels": {}},
            # Generic or persistent names must NEVER be matched as disposable.
            {"Name": "backup_target", "CreatedAt": old_iso, "Labels": {}},
            {"Name": "media_cache", "CreatedAt": old_iso, "Labels": {}},
            {"Name": "ci_data", "CreatedAt": old_iso, "Labels": {"com.docker.compose.project": "ci"}},
            {"Name": "qa_data", "CreatedAt": old_iso, "Labels": {"com.docker.compose.project": "qa"}},
            {"Name": "r1-chat_postgres", "CreatedAt": old_iso, "Labels": {}},
            {"Name": "synapse_data", "CreatedAt": old_iso, "Labels": {}},
            {"Name": "mobileandon-cargo-target", "CreatedAt": old_iso, "Labels": {}},
            {"Name": "kept-cargo-cache", "CreatedAt": old_iso, "Labels": {"developer-cleanup.keep": "true"}},
        ]
        calls = []

        def fake_run(cmd):
            calls.append(cmd)
            sub = cmd[cmd.index("unix://" + str(socket)) + 1:]
            if sub[:2] == ["container", "ls"]:
                return "\n".join(c["Id"] for c in containers) + "\n"
            if sub[:2] == ["container", "inspect"]:
                return "\n".join(json.dumps(c) for c in containers) + "\n"
            if sub[:2] == ["volume", "ls"]:
                return "\n".join(v["Name"] for v in volumes) + "\n"
            if sub[:2] == ["volume", "inspect"]:
                return "\n".join(json.dumps(v) for v in volumes) + "\n"
            return ""

        # First observation records first-seen dangling timestamps and deletes NO volumes yet
        # (even if CreatedAt is old, e.g. a long-lived container just stopped).
        result = {"skipped": {}, "failures": 0}
        with patch.object(cleanup, "run", side_effect=fake_run), \
                patch.object(cleanup.time, "time", return_value=now):
            cleanup.clean_docker(self.root, True, now - 7 * 86400, now - 7 * 86400,
                                 result, lambda fn: fn(), state=state)
        self.assertEqual(result["docker"]["volumes_removed"], 0)
        self.assertEqual(result["docker"]["volumes_preserved"], 8)
        tracked_vols = json.loads((state / "docker-volumes.json").read_text())
        self.assertIn("recently-unmounted-cargo-cache", tracked_vols)

        # Simulate 8 days passing for the first 6 volumes, while recently-unmounted was only seen 1 day ago.
        old_seen = now - 8 * 86400
        for name in ("proj-cargo-target", "proj-rust-target", "proj-cargo-cache",
                     "proj-rustup", "proj-venv", "e2e_postgres"):
            tracked_vols[name] = old_seen
        tracked_vols["recently-unmounted-cargo-cache"] = now - 86400
        cleanup.write_json(state / "docker-volumes.json", tracked_vols)

        # Dry-run never mutates containers, cache, images, or volumes.
        calls.clear()
        result = {"skipped": {}, "failures": 0}
        with patch.object(cleanup, "run", side_effect=fake_run), \
                patch.object(cleanup.time, "time", return_value=now):
            cleanup.clean_docker(self.root, False, now - 7 * 86400, now - 7 * 86400,
                                 result, lambda fn: fn(), state=state)
        self.assertFalse(any("rm" in cmd or "prune" in cmd for cmd in calls))

        # Apply removes only the aged exited container and continuously-dangling disposable volumes.
        calls.clear()
        result = {"skipped": {}, "failures": 0}
        with patch.object(cleanup, "run", side_effect=fake_run), \
                patch.object(cleanup.time, "time", return_value=now):
            cleanup.clean_docker(self.root, True, now - 7 * 86400, now - 7 * 86400,
                                 result, lambda fn: fn(), state=state)
        subcmds = [cmd[cmd.index("unix://" + str(socket)) + 1:] for cmd in calls]
        self.assertIn(["container", "rm", "old-exited"], subcmds)
        self.assertIn(["builder", "prune", "--force", "--filter", "until=168h"], subcmds)
        self.assertIn(["builder", "prune", "--force", "--max-used-space", "10GiB"], subcmds)
        self.assertIn(["image", "prune", "--force", "--filter", "until=720h"], subcmds)
        vol_rm = [sub for sub in subcmds if sub[:2] == ["volume", "rm"]]
        self.assertEqual(len(vol_rm), 1)
        removed_vols = set(vol_rm[0][2:])
        self.assertEqual(removed_vols, {"proj-cargo-target", "proj-rust-target", "proj-cargo-cache",
                                        "proj-rustup", "proj-venv", "e2e_postgres"})
        self.assertEqual(result["docker"], {"containers_removed": 1, "volumes_removed": 6, "volumes_preserved": 8})
        after_tracked = json.loads((state / "docker-volumes.json").read_text())
        self.assertNotIn("proj-cargo-target", after_tracked)
        self.assertIn("recently-unmounted-cargo-cache", after_tracked)

    def test_swift_xcode_and_gradle_build_outputs_follow_manifest_and_safety_checks(self):
        swift_repo = self.repo("swift-pkg")
        (swift_repo / "Package.swift").write_text("// swift-tools-version: 6.0\n")
        (swift_repo / ".build/arm64-apple-darwin/debug").mkdir(parents=True)
        (swift_repo / ".build/arm64-apple-darwin/debug/app").write_text("bin")
        # A build/ scripts directory without Xcode build markers inside a SwiftPM repo must NOT be matched.
        (swift_repo / "build").mkdir()
        (swift_repo / "build/release.sh").write_text("#!/bin/sh\n")

        xcode_repo = self.repo("ios-app")
        (xcode_repo / "App.xcodeproj").mkdir()
        (xcode_repo / "App.xcodeproj/project.pbxproj").write_text("// pbxproj\n")
        (xcode_repo / "build/Build/Products").mkdir(parents=True)
        (xcode_repo / "build/Build/Products/App.app").write_text("bin")

        xcode_scripts_repo = self.repo("ios-scripts")
        (xcode_scripts_repo / "App.xcodeproj").mkdir()
        (xcode_scripts_repo / "build").mkdir()
        (xcode_scripts_repo / "build/helper.sh").write_text("#!/bin/sh\n")

        gradle_repo = self.repo("android-app")
        (gradle_repo / "build.gradle.kts").write_text("// gradle\n")
        (gradle_repo / "build/outputs/apk").mkdir(parents=True)
        (gradle_repo / "build/outputs/apk/debug.apk").write_text("apk")

        plain_repo = self.repo("plain-scripts")
        (plain_repo / "build").mkdir()
        (plain_repo / "build/deploy.sh").write_text("#!/bin/sh\n")

        found = set(cleanup.artifacts([self.root / "Develop"]))
        self.assertIn(("swift", swift_repo / ".build"), found)
        self.assertNotIn(("xcode", swift_repo / "build"), found)
        self.assertIn(("xcode", xcode_repo / "build"), found)
        self.assertNotIn(("xcode", xcode_scripts_repo / "build"), found)
        self.assertIn(("gradle", gradle_repo / "build"), found)
        self.assertNotIn(("xcode", plain_repo / "build"), found)
        self.assertNotIn(("gradle", plain_repo / "build"), found)

        # Fresh nested file inside Xcode build keeps it even when top-level dir is aged.
        self.age(xcode_repo / "build", xcode_repo / "App.xcodeproj", *self.git_activity(xcode_repo))
        os.utime(xcode_repo / "build/Build/Products", None)
        cutoff = time.time() - 14 * 86400
        res = stats()
        with patch.object(cleanup.Usage, "read", return_value=self.idle):
            cleanup.clean_build_output("xcode", xcode_repo / "build", True, cutoff, res)
        self.assertEqual(res["skipped"]["recent_project"], 1)
        self.assertTrue((xcode_repo / "build").exists())

        # Aging everything lets untracked idle outputs be cleaned, while tracked ones stay.
        self.age(swift_repo / ".build", swift_repo / "Package.swift", *self.git_activity(swift_repo))
        self.age(xcode_repo / "build", xcode_repo / "App.xcodeproj", *self.git_activity(xcode_repo))
        self.age(gradle_repo / "build", gradle_repo / "build.gradle.kts", *self.git_activity(gradle_repo))
        self.git(gradle_repo, "add", "-f", "build/outputs/apk/debug.apk")
        res = stats()
        with patch.object(cleanup.Usage, "read", return_value=self.idle):
            cleanup.clean_build_output("swift", swift_repo / ".build", True, cutoff, res)
            cleanup.clean_build_output("xcode", xcode_repo / "build", True, cutoff, res)
            cleanup.clean_build_output("gradle", gradle_repo / "build", True, cutoff, res)
        self.assertFalse((swift_repo / ".build").exists())
        self.assertFalse((xcode_repo / "build").exists())
        self.assertTrue((gradle_repo / "build").exists(), "tracked build/ must be preserved")
        self.assertEqual(res["cleaned"], 2)
        self.assertEqual(res["skipped"]["git_tracked_or_unknown"], 1)

    def test_severe_pressure_shortens_retention_especially_for_inactive_linked_worktrees(self):
        main_repo = self.repo("rust-main")
        wt_repo = self.root / "Workspaces/rust-wt"
        wt_repo.parent.mkdir(parents=True, exist_ok=True)
        self.git(main_repo, "worktree", "add", "-qb", "feature/wt", str(wt_repo))
        for repo in (main_repo, wt_repo):
            (repo / "Cargo.toml").write_text('[package]\nname="x"\nversion="0.1.0"\n')
            t = repo / "target"
            t.mkdir()
            (t / ".rustc_info.json").write_text("{}")
            (t / "CACHEDIR.TAG").write_text("Signature: 8a477f597d28d172789f06886806bc55\n")
        now = time.time()
        with patch.object(cleanup.shutil, "disk_usage", return_value=shutil_usage(40)), \
                patch.object(cleanup, "finished_project", return_value=False), \
                patch.object(cleanup, "clean_artifact") as clean, \
                patch.object(cleanup, "prune_target"), \
                patch.object(cleanup.time, "time", return_value=now):
            result = cleanup.cleanup(self.root, True, monitor=True)
        self.assertTrue(result["pressure"])
        self.assertTrue(result["severe_pressure"])
        self.assertEqual(result["retention_days"], 1)
        by_target = {call.args[1]: call.args[3] for call in clean.call_args_list}
        self.assertEqual(by_target[main_repo / "target"], now - 86400)
        self.assertEqual(by_target[wt_repo / "target"], now - 6 * 3600)

    def test_device_lab_rotates_aged_qa_build_artifacts_while_preserving_source_reports_and_recent_runs(self):
        ws = self.root / "Workspaces/MobileAndon"
        ws.mkdir(parents=True)
        self.git(ws, "init", "-q", "-b", "main")
        (ws / "README.md").write_text("protected source\n")
        (ws / "Cargo.toml").write_text('[package]\nname="ma"\nversion="0.1.0"\n')
        (ws / "target").mkdir()
        (ws / "target/.rustc_info.json").write_text("{}")
        (ws / "target/CACHEDIR.TAG").write_text("Signature: 8a477f597d28d172789f06886806bc55\n")
        self.git(ws, "add", "README.md", "Cargo.toml")
        self.git(ws, "commit", "-qm", "init")
        self.age(ws / "target", days=30)

        lab = ws / ".device-lab"
        lab.mkdir()
        # 7 dated runs: 5 newest must stay even if aged; older 2 beyond keep=5 lose only build artifacts.
        runs = []
        for idx in range(7):
            run_dir = lab / f"qa-202611{10 + idx:02d}"
            (run_dir / "DerivedData/Build/Products").mkdir(parents=True)
            (run_dir / "DerivedData/Build/Products/App.app").write_text("big")
            (run_dir / "phone-derived/Build/Intermediates.noindex").mkdir(parents=True)
            (run_dir / "phone-derived/Build/Intermediates.noindex/obj.o").write_text("obj")
            (run_dir / "run.xcresult").mkdir()
            (run_dir / "run.xcresult/Info.plist").write_text("<plist/>")
            (run_dir / "report.md").write_text("keep qa report\n")
            (run_dir / "evidence.json").write_text("{}\n")
            days_old = 40 - idx * 3  # idx=0: 40d, idx=1: 37d, ..., idx=6: 22d
            self.age(run_dir, days=days_old)
            runs.append(run_dir)

        # Extra kept run (older than 40d but marked with KEEP_MARKER).
        kept_run = lab / "qa-20261001-kept"
        (kept_run / "DerivedData").mkdir(parents=True)
        (kept_run / "DerivedData/bin").write_text("keep")
        (kept_run / cleanup.KEEP_MARKER).touch()
        self.age(kept_run, days=60)

        # Extra symlinked run (cloud archive link) must never be followed or deleted.
        external = self.root / "cloud-archive"
        (external / "DerivedData").mkdir(parents=True)
        self.age(external, days=60)
        (lab / "archived-link").symlink_to(external, target_is_directory=True)

        # Nested git repo and symlinked Build marker inside an old run must not be treated as disposable build output.
        nested_git_run = runs[0] / "nested-repo"
        nested_git_run.mkdir()
        self.git(nested_git_run, "init", "-q")
        (nested_git_run / "DerivedData").mkdir()
        symlink_marker_dir = runs[0] / "sneaky-build"
        symlink_marker_dir.mkdir()
        (symlink_marker_dir / "Build").symlink_to(external / "DerivedData", target_is_directory=True)
        self.age(runs[0], days=40)

        with patch.object(cleanup.shutil, "disk_usage", return_value=shutil_usage(120)), \
                patch.object(cleanup.Usage, "read", return_value=self.idle), \
                patch.object(cleanup, "run", return_value=""):
            result = cleanup.cleanup(self.root, True)

        self.assertEqual(result["failures"], 0)
        # Protected MobileAndon repository source and Cargo target remain completely intact.
        self.assertTrue((ws / "README.md").exists())
        self.assertTrue((ws / "target/.rustc_info.json").exists())
        # Nested git repo and symlinked Build marker dir inside old run remain intact.
        self.assertTrue((nested_git_run / "DerivedData").exists())
        self.assertTrue(symlink_marker_dir.exists())
        # Oldest 2 runs beyond newest 5 lose their build artifacts, keep their QA reports.
        for old_run in runs[:2]:
            self.assertFalse((old_run / "DerivedData").exists())
            self.assertFalse((old_run / "phone-derived").exists())
            self.assertFalse((old_run / "run.xcresult").exists())
            self.assertTrue((old_run / "report.md").exists())
            self.assertTrue((old_run / "evidence.json").exists())
        # Newest 5 runs keep everything.
        for recent_run in runs[2:]:
            self.assertTrue((recent_run / "DerivedData").exists())
            self.assertTrue((recent_run / "run.xcresult").exists())
        # Keep-marked run and symlinked archive remain untouched.
        self.assertTrue((kept_run / "DerivedData/bin").exists())
        self.assertTrue((lab / "archived-link").is_symlink())
        self.assertTrue((external / "DerivedData").exists())

    def test_clean_nix_gcroots_removes_stale_direnv_and_leftover_nh_roots_safely(self):
        gcroots = self.root / "gcroots"
        gcroots.mkdir()
        nix_store_target = "/nix/store/00000000000000000000000000000000-fixture-env"

        # Two sibling roots in the same stale .direnv must BOTH be removed in one pass
        # (first unlink must not clobber direnv_dir mtime and skip the second root).
        stale_repo = self.repo("stale-direnv")
        (stale_repo / "flake.nix").write_text("{}\n")
        (stale_repo / ".direnv").mkdir()
        stale_link_1 = stale_repo / ".direnv/flake-profile-1"
        stale_link_2 = stale_repo / ".direnv/flake-profile-2"
        non_store_link = stale_repo / ".direnv/user-link"
        stale_link_1.symlink_to(nix_store_target)
        stale_link_2.symlink_to(nix_store_target)
        non_store_link.symlink_to(stale_repo / "flake.nix")
        self.age(stale_repo / "flake.nix", stale_repo / ".direnv", stale_link_1, stale_link_2,
                 non_store_link, *self.git_activity(stale_repo), days=45)
        (gcroots / "root-stale-1").symlink_to(stale_link_1)
        (gcroots / "root-stale-2").symlink_to(stale_link_2)
        (gcroots / "root-non-store").symlink_to(non_store_link)
        # Path traversal target must be rejected.
        (gcroots / "root-traversal").symlink_to(str(stale_repo / ".direnv/../.direnv/flake-profile-1"))

        recent_repo = self.repo("recent-direnv")
        (recent_repo / "flake.nix").write_text("{}\n")
        (recent_repo / ".direnv").mkdir()
        recent_link = recent_repo / ".direnv/flake-profile-2"
        recent_link.symlink_to(nix_store_target)
        self.age(recent_repo / "flake.nix", recent_repo / ".direnv", recent_link, *self.git_activity(recent_repo), days=5)
        (gcroots / "root-recent").symlink_to(recent_link)

        ma_repo = self.repo("MobileAndon")
        (ma_repo / "flake.nix").write_text("{}\n")
        (ma_repo / ".direnv").mkdir()
        ma_link = ma_repo / ".direnv/flake-profile-3"
        ma_link.symlink_to(nix_store_target)
        self.age(ma_repo / "flake.nix", ma_repo / ".direnv", ma_link, *self.git_activity(ma_repo), days=60)
        (gcroots / "root-ma").symlink_to(ma_link)

        old_nh_dir = self.root / "nh-darwin12345"
        old_nh_dir.mkdir()
        old_nh_link = old_nh_dir / "result"
        old_nh_link.symlink_to(nix_store_target)
        self.age(old_nh_link, old_nh_dir, days=3)
        (gcroots / "root-nh-old").symlink_to(old_nh_link)

        new_nh_dir = self.root / "nh-darwin99999"
        new_nh_dir.mkdir()
        new_nh_link = new_nh_dir / "result"
        new_nh_link.symlink_to(nix_store_target)
        (gcroots / "root-nh-new").symlink_to(new_nh_link)

        # Dry-run removes nothing.
        res = stats()
        with patch.object(cleanup.Usage, "read", return_value=self.idle):
            out = cleanup.clean_nix_gcroots(self.root, False, res, gcroots_dir=gcroots)
        self.assertEqual(out, {"direnv_removed": 0, "nh_removed": 0})
        self.assertEqual(res["candidates"], 3)
        self.assertTrue(stale_link_1.is_symlink())
        self.assertTrue(stale_link_2.is_symlink())
        self.assertTrue(old_nh_link.is_symlink())

        # Running nh prevents cleaning even old nh temp roots, while BOTH stale .direnv roots are removed.
        nh_busy = cleanup.Usage({"1": "nh"}, set(), {})
        res = stats()
        with patch.object(cleanup.Usage, "read", return_value=nh_busy):
            out = cleanup.clean_nix_gcroots(self.root, True, res, gcroots_dir=gcroots)
        self.assertEqual(out, {"direnv_removed": 2, "nh_removed": 0})
        self.assertFalse(stale_link_1.is_symlink())
        self.assertFalse(stale_link_2.is_symlink())
        self.assertTrue(non_store_link.is_symlink(), "symlink outside /nix/store must be preserved")
        self.assertTrue(old_nh_link.is_symlink())

        # Idle apply removes leftover nh root and keeps recent / MobileAndon roots.
        res = stats()
        with patch.object(cleanup.Usage, "read", return_value=self.idle):
            out = cleanup.clean_nix_gcroots(self.root, True, res, gcroots_dir=gcroots)
        self.assertEqual(out, {"direnv_removed": 0, "nh_removed": 1})
        self.assertFalse(old_nh_link.is_symlink())
        self.assertFalse(old_nh_dir.exists())
        self.assertTrue(recent_link.is_symlink())
        self.assertTrue(ma_link.is_symlink())
        self.assertTrue(new_nh_link.is_symlink())


def datetime_iso(timestamp):
    from datetime import datetime, timezone
    return datetime.fromtimestamp(timestamp, tz=timezone.utc).isoformat()


def shutil_usage(gib):
    from collections import namedtuple
    return namedtuple("usage", "total used free")(1000 * cleanup.GIB, (1000 - gib) * cleanup.GIB, gib * cleanup.GIB)


if __name__ == "__main__":
    unittest.main()
