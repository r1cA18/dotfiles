"""Bounded developer cache cleanup and repository report. Default: dry-run."""

import argparse
from contextlib import contextmanager
from datetime import datetime
import fcntl
import hashlib
import json
import logging
from logging.handlers import RotatingFileHandler
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit, urlunsplit

LOG = logging.getLogger("developer-cleanup")
GIB = 1024 ** 3
RETENTION = 7 * 86400
PRESSURE_RETENTION = 3 * 86400
SEVERE_PRESSURE_RETENTION = 86400
SEVERE_WORKTREE_RETENTION = 6 * 3600
LOW_FREE = 100 * GIB
SEVERE_LOW_FREE = 50 * GIB
TARGET_FREE = 150 * GIB
REPO_RETENTION = 30 * 86400
# Dependency and framework output is reinstalled in minutes, so it waits longer than Rust output.
BUILD_RETENTION = 14 * 86400
PRESSURE_BUILD_RETENTION = 7 * 86400
SEVERE_BUILD_RETENTION = 3 * 86400
DERIVED_RETENTION = 14 * 86400
DEVICE_LAB_RETENTION = 14 * 86400
PRESSURE_DEVICE_LAB_RETENTION = 7 * 86400
DEVICE_LAB_KEEP = 5
DIRENV_GCROOT_RETENTION = 30 * 86400
NH_TEMP_ROOT_RETENTION = 86400
GCROOTS_AUTO_DIR = Path("/nix/var/nix/gcroots/auto")
DOCKER_CONTAINER_RETENTION = 7 * 86400
DOCKER_VOLUME_RETENTION = 7 * 86400
DOCKER_BUILDKIT_MAX_SPACE = "10GiB"
# A project (or any parent directory) holding this file is never cleaned.
KEEP_MARKER = ".developer-cleanup-keep"
# Edits to these files count as project activity for dependency output.
MANIFESTS = ("package.json", "pnpm-lock.yaml", "bun.lock", "bun.lockb", "package-lock.json",
             "yarn.lock", "pyproject.toml", "uv.lock", "requirements.txt", "next.config.js",
             "next.config.mjs", "next.config.ts", "Package.swift", "Package.resolved",
             "project.yml", "Podfile", "Podfile.lock", "build.gradle", "build.gradle.kts",
             "settings.gradle", "settings.gradle.kts", "gradle.properties")
GRADLE_MANIFESTS = ("build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts")
XCODE_BUILD_MARKERS = ("Build", "Intermediates.noindex", "ModuleCache.noindex", "Index.noindex", "SourcePackages")
DEVICE_LAB_BUILD_MARKERS = ("Build", "Intermediates.noindex", "Products", "ModuleCache.noindex", "Index.noindex",
                            "CACHEDIR.TAG", ".rustc_info.json", "outputs", "intermediates", "generated")
NIX_DIRENV_MANIFESTS = ("flake.nix", "flake.lock", "shell.nix", "default.nix", ".envrc")
DOCKER_CACHE_VOLUME = re.compile(
    r"(?:^|[-_])("
    r"(?:cargo|rust)[-_]target|"
    r"cargo(?:[-_](?:cache|registry|git|home))?|"
    r"rustup|sccache|"
    r"(?:build|buildkit|pip|uv|npm|pnpm|yarn|bun|gradle|go|bazel|nx|turbo|zig)[-_]?cache|"
    r"buildkit|ccache|gomodcache|"
    r"pnpm[-_]store|venv|node[-_]modules|gradle"
    r")$",
    re.IGNORECASE,
)
DOCKER_EPHEMERAL_TOKENS = {"ephemeral", "tmp", "temp", "smoke", "playwright", "fixture", "e2e"}
DOCKER_DB_TOKENS = {"db", "postgres", "postgresql", "pg", "pgdata", "mysql", "mariadb", "mongo", "mongodb", "redis", "sqlite"}
NH_TEMP_DIR = re.compile(r"^nh-(?:darwin|home|os)")
FINISHED_RETENTION = 86400
PRUNE = {".git", "node_modules", ".venv", ".direnv", "target", ".build",
         "DerivedData", "Pods", ".next", "__pycache__", ".local", ".device-lab", ".stversions"}
BUILDERS = {"cargo", ".cargo-wrapped", "rustc", ".rustc-wrapped", "rustdoc", ".rustdoc-wrapped"}
STALE_TEST = 2 * 3600
SIM_IDLE = 2 * 3600
UNIT_RETENTION = 3 * 86400
MERGED_RECHECK = 6 * 3600
XCODE_APP = re.compile(r"^(?:/Users/[^/]+)?/Applications/Xcode[^/]*\.app/Contents/MacOS/Xcode(?:\s|$)")
XCODEBUILD = re.compile(r"(?:^|/)xcodebuild(?:\s|$)")
SIMCTL_BOOTED = re.compile(r"(?:^|/|\s)simctl\s.*\bbooted\b")
SIM_RUNTIME = ("/CoreSimulator/Devices/", "CoreSimulator.framework", "SimulatorRuntime")
TEST_BINARY = re.compile(r"/target/(?:[^/]+/)?[^/]+/deps/[^/]+-[0-9a-f]{16}$")


class Busy(Exception):
    pass


def run(command, cwd=None):
    LOG.info("RUN %s", shlex.join(map(str, command)))
    env = os.environ.copy()
    if command[0] == "docker":
        env = {key: value for key, value in env.items()
               if not key.startswith(("DOCKER_", "BUILDX_"))}
    result = subprocess.run(command, text=True, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, timeout=1800, check=True,
                            env=env, cwd=cwd)
    output = result.stdout
    if output:
        LOG.info("%s", re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", output[-8000:]).strip())
    return output


def inside(path, root):
    return path == root or root in path.parents


def kept(path):
    return any((parent / KEEP_MARKER).exists() for parent in (path, *path.parents))


def protected(path):
    def matches(value):
        return "mobileandon" in re.sub(r"[^a-z0-9]", "", value.lower())
    try:
        return any(matches(part) for part in path.parts + path.resolve().parts)
    except (OSError, RuntimeError):
        return True


def git(path, *args):
    env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
    env.update(GIT_OPTIONAL_LOCKS="0", GIT_TERMINAL_PROMPT="0", GIT_NO_LAZY_FETCH="1")
    return subprocess.run(["git", "-c", "core.fsmonitor=false", "-C", str(path), *args], text=True,
                          capture_output=True, timeout=30, env=env)


def git_output(path, *args):
    result = git(path, *args)
    if result.returncode:
        raise RuntimeError("Cannot verify repository state")
    return result.stdout


def protected_project(path):
    if protected(path):
        return True
    common = git(path, "rev-parse", "--path-format=absolute", "--git-common-dir")
    if common.returncode or protected(Path(common.stdout.strip())):
        return True
    remotes = git(path, "config", "--get-regexp", r"remote\..*\.url")
    if remotes.returncode not in (0, 1):
        return True
    return "mobileandon" in re.sub(r"[^a-z0-9]", "", remotes.stdout.lower())


SCAN_PREFIXES = (str(Path.home()) + "/", "/private/tmp/", "/tmp/", "/private/var/folders/")


def alive(pid):
    """ps and lsof are separate snapshots; a short build process may exit between them."""
    try:
        os.kill(int(pid), 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


class Usage:
    def __init__(self, commands, paths, cwds):
        self.commands, self.paths, self.cwds = commands, paths, cwds
        self.open_parents = {parent for path in paths for parent in (path, *path.parents)}

    @classmethod
    def read(cls):
        ps = subprocess.run(["/bin/ps", "-U", str(os.getuid()), "-o", "pid=,comm="],
                            text=True, capture_output=True, check=True, timeout=15)
        commands = {}
        for line in ps.stdout.splitlines():
            pid, name = line.strip().split(None, 1)
            commands[pid] = Path(name).name
        lsof = "/usr/sbin/lsof" if sys.platform == "darwin" else "lsof"
        opened = subprocess.run([lsof, "-nP", "-a", "-u", str(os.getuid()),
                                 "-Fpcfn0"], capture_output=True, check=True, timeout=30)
        paths, cwds = set(), {}
        pid, descriptor = None, None
        for field in opened.stdout.split(b"\0"):
            field = field.lstrip(b"\n")
            if field.startswith(b"p"):
                pid, descriptor = field[1:].decode(), None
            elif field.startswith(b"f"):
                descriptor = field[1:].decode()
            elif field.startswith(b"n/"):
                name = os.fsdecode(field[1:]).removesuffix(" (deleted)")
                # Only user and temporary trees can contain cleanup candidates; resolving every system path is slow.
                if not name.startswith(SCAN_PREFIXES):
                    continue
                path = Path(name).resolve()
                paths.add(path)
                if descriptor == "cwd":
                    cwds[pid] = path
        for pid, name in commands.items():
            if name in BUILDERS and pid not in cwds and alive(pid):
                raise Busy("Cannot locate the working directory of a Rust build")
        return cls(commands, paths, cwds)

    def busy(self, path):
        path = path.resolve()
        return (path in self.open_parents
                or any(self.commands.get(pid) in BUILDERS and inside(path, cwd)
                       for pid, cwd in self.cwds.items()))

    def running(self, command):
        return command in self.commands.values()


def elapsed_seconds(value):
    days, _, clock = value.rpartition("-")
    seconds = 0
    for part in clock.split(":"):
        seconds = seconds * 60 + int(part)
    return seconds + int(days or 0) * 86400


def build_load():
    """Sample load and Rust build processes so the effect of build limits can be measured."""
    ps = subprocess.run(["/bin/ps", "-U", str(os.getuid()), "-o", "pid=,etime=,comm="],
                        text=True, capture_output=True, check=True, timeout=15)
    load = {"load": [round(value, 2) for value in os.getloadavg()], "cargo": 0, "rustc": 0, "stale_tests": []}
    for line in ps.stdout.splitlines():
        pid, elapsed, command = line.strip().split(None, 2)
        name = Path(command).name
        if name in {"cargo", ".cargo-wrapped"}:
            load["cargo"] += 1
        elif name in {"rustc", ".rustc-wrapped"}:
            load["rustc"] += 1
        elif TEST_BINARY.search(command) and elapsed_seconds(elapsed) >= STALE_TEST:
            load["stale_tests"].append({"pid": int(pid), "hours": round(elapsed_seconds(elapsed) / 3600, 1),
                                        "binary": command})
    for test in load["stale_tests"]:
        LOG.warning("STALE test running for %sh: pid=%s %s", test["hours"], test["pid"], test["binary"])
    return load


def simulator_usage(udids):
    """Return simulators that a tool is driving, or None when that cannot be told apart."""
    ps = subprocess.run(["/bin/ps", "-U", str(os.getuid()), "-o", "command="],
                        text=True, capture_output=True, check=True, timeout=15)
    known = {udid.upper(): udid for udid in udids}
    used = set()
    for command in ps.stdout.splitlines():
        if XCODE_APP.match(command) or SIMCTL_BOOTED.search(command):
            return None
        executable = command.split(" ", 1)[0]
        if Path(executable).name == "launchd_sim" or any(part in executable for part in SIM_RUNTIME):
            continue
        upper = command.upper()
        mentioned = {udid for key, udid in known.items() if key in upper}
        used |= mentioned
        if (XCODEBUILD.search(command) and not mentioned
                and "simulator" in command.lower() and "generic/platform" not in command):
            return None
    return used


def simulators_available():
    selected = subprocess.run(["/usr/bin/xcode-select", "-p"], text=True, capture_output=True, timeout=15)
    return selected.returncode == 0 and (Path(selected.stdout.strip()) / "usr/bin/simctl").exists()


def reap_simulators(apply, state, stats):
    """Shut down simulators no tool has driven for two hours. Devices and their data are kept."""
    if not simulators_available():
        return
    listing = subprocess.run(["/usr/bin/xcrun", "simctl", "list", "devices", "booted", "-j"],
                             text=True, capture_output=True, check=True, timeout=60)
    booted = {device["udid"]: device["name"] for devices in json.loads(listing.stdout)["devices"].values()
              for device in devices if device.get("state") == "Booted"}
    stats["simulators"] = {"booted": len(booted), "shutdown": 0}
    record = state / "simulators.json"
    try:
        idle = json.loads(record.read_text())
    except (OSError, ValueError):
        idle = {}
    used = simulator_usage(set(booted))
    if used is None:
        LOG.info("SKIP simulators: Xcode or a simulator command without a device id is running")
        idle = {}
    else:
        now = time.time()
        idle = {udid: idle.get(udid, now) for udid in booted if udid not in used}
        for udid, since in idle.items():
            name = booted[udid]
            if now - since < SIM_IDLE or protected(Path(name)):
                continue
            if not apply:
                LOG.info("PLAN shutdown idle simulator %s %s", name, udid)
                continue
            try:
                run(["/usr/bin/xcrun", "simctl", "shutdown", udid])
                stats["simulators"]["shutdown"] += 1
            except (OSError, subprocess.SubprocessError) as error:
                stats["failures"] += 1
                LOG.error("FAILED simulator shutdown %s: %s", udid, error)
    write_json(record, idle)


def old_tree(path, cutoff, renamed_root=None):
    """Fail closed on symlinks, unreadable entries, or recent file/directory writes."""
    def check(entry):
        info = entry.lstat()
        # Use tracking re-arms fingerprint atimes, which changes their ctime but not their content.
        changed = info.st_mtime if entry.parent.parent.name == ".fingerprint" else max(info.st_mtime, info.st_ctime)
        return not entry.is_symlink() and changed < cutoff

    if renamed_root is None:
        if not check(path):
            return False
    else:
        # Our rename updates only the root ctime. Identity and mtime must stay unchanged.
        info = path.lstat()
        identity = lambda stat: (stat.st_dev, stat.st_ino, stat.st_mtime_ns)
        if path.is_symlink() or info.st_mtime >= cutoff or identity(info) != identity(renamed_root):
            return False
    def fail(error):
        raise error
    for current, dirs, files in os.walk(path, followlinks=False, onerror=fail):
        if not all(check(Path(current) / name) for name in dirs + files):
            return False
    return True


def tracked(path):
    result = git(path.parent, "ls-files", "-z", "--", path.name)
    if result.returncode:
        LOG.warning("SKIP cannot verify Git tracking: %s", path)
        return True
    return bool(result.stdout)


def artifacts(roots, include_repos=False):
    for root in roots:
        if not root.is_dir() or root.is_symlink() or protected(root):
            continue
        def fail(error):
            LOG.warning("SCAN %s", error)
        for current, dirs, _ in os.walk(root, followlinks=False, onerror=fail):
            parent = Path(current)
            if protected(parent) or parent == root / "developer-cleanup":
                dirs[:] = []
                continue
            if include_repos and (parent / ".git").exists():
                yield "repo", parent
            path = parent / "target"
            tag = path / "CACHEDIR.TAG"
            if ("target" in dirs and not path.is_symlink()
                    and (parent / "Cargo.toml").is_file()
                    and not (parent / "Cargo.toml").is_symlink()
                    and (path / ".rustc_info.json").is_file()):
                try:
                    if tag.is_file() and not tag.is_symlink():
                        with tag.open("rb") as marker:
                            recognized = marker.read(64).startswith(b"Signature: 8a477f597d28d172789f06886806bc55")
                    else:
                        # Some tools drop the tag; Cargo's fingerprint directory still identifies the output.
                        recognized = not tag.exists() and not tag.is_symlink() and bool(profiles(path))
                    if recognized:
                        yield "rust", path
                except OSError as error:
                    LOG.warning("SCAN %s", error)
            outputs = list(build_outputs(parent, dirs))
            yield from outputs
            recognized_names = {entry.name for _, entry in outputs}
            dirs[:] = [name for name in dirs
                       if name not in PRUNE and name not in recognized_names
                       and not (parent / name).is_symlink()
                       and not protected(parent / name)]


def build_outputs(parent, dirs):
    """Dependency and framework output next to the manifest that recreates it."""
    package = parent / "package.json"
    has_package = package.is_file() and not package.is_symlink()
    swift_pkg = parent / "Package.swift"
    has_swift = swift_pkg.is_file() and not swift_pkg.is_symlink()
    has_gradle = any((parent / name).is_file() and not (parent / name).is_symlink()
                     for name in GRADLE_MANIFESTS)
    has_xcode_manifest = (has_swift
                          or any(name.endswith((".xcodeproj", ".xcworkspace"))
                                 and not (parent / name).is_symlink() for name in dirs)
                          or ((parent / "project.yml").is_file()
                              and not (parent / "project.yml").is_symlink()))
    has_xcode_markers = ("build" in dirs
                         and not (parent / "build").is_symlink()
                         and any((parent / "build" / marker).exists()
                                 and not (parent / "build" / marker).is_symlink()
                                 for marker in XCODE_BUILD_MARKERS))
    for name, kind, recognized in (("node_modules", "node", has_package),
                                   (".next", "next", has_package),
                                   (".venv", "venv", (parent / ".venv/pyvenv.cfg").is_file()),
                                   (".build", "swift", has_swift)):
        path = parent / name
        if name in dirs and recognized and not path.is_symlink():
            yield kind, path
    if "build" in dirs and not (parent / "build").is_symlink():
        if has_gradle:
            yield "gradle", parent / "build"
        elif has_xcode_manifest and has_xcode_markers:
            yield "xcode", parent / "build"


def shallow_old(paths, cutoff):
    """True when every given path and its direct children were last modified before cutoff."""
    for path in paths:
        if path.lstat().st_mtime >= cutoff:
            return False
        if path.is_dir() and not path.is_symlink():
            if any(child.lstat().st_mtime >= cutoff for child in path.iterdir()):
                return False
    return True


def idle_project(project, path, cutoff, deep_children=False):
    """Recent installs, manifest edits, commits or checkouts in the worktree keep the output.
    The Git index is not used: any `git status` from scanners or prompts rewrites it."""
    activity = [project / name for name in MANIFESTS]
    for entry in project.iterdir():
        if entry.name.endswith(".xcodeproj") and entry.is_dir() and not entry.is_symlink():
            activity.append(entry / "project.pbxproj")
    result = git(project, "rev-parse", "--path-format=absolute", "--git-path", "logs/HEAD")
    if result.returncode:
        raise RuntimeError("Cannot verify repository activity")
    activity.append(Path(result.stdout.strip()))
    present = [entry for entry in activity if entry.exists() or entry.is_symlink()]
    targets = [path]
    if deep_children and path.is_dir() and not path.is_symlink():
        targets.extend(child for child in path.iterdir() if child.is_dir() and not child.is_symlink())
    return shallow_old(targets, cutoff) and all(entry.lstat().st_mtime < cutoff for entry in present)


def remove_detached(path, holding_parent, stats, still_safe):
    """Move output aside, recheck that nothing started using it, then delete it."""
    holding = Path(tempfile.mkdtemp(prefix=".developer-cleanup-", dir=holding_parent))
    detached = holding / path.name
    deleting = False
    try:
        path.rename(detached)
        if not still_safe():
            raise Busy("Output became active after detaching it: " + str(path))
        deleting = True
        shutil.rmtree(detached)
    finally:
        # Partly deleted output is never put back where a build would trust it.
        if detached.exists():
            if not path.exists() and not deleting:
                detached.rename(path)
            else:
                LOG.warning("PRESERVED detached output: %s", detached)
        if holding.exists() and not any(holding.iterdir()):
            holding.rmdir()
    stats["cleaned"] += 1


def clean_build_output(kind, path, apply, cutoff, stats):
    project = path.parent
    if protected(path) or kept(project) or protected_project(project):
        skip(stats, "protected_or_kept")
        return
    if tracked(path):
        skip(stats, "git_tracked_or_unknown")
        return
    if not idle_project(project, path, cutoff, deep_children=kind in {"swift", "xcode", "gradle"}):
        skip(stats, "recent_project")
        return
    if Usage.read().busy(project):
        skip(stats, "active_project")
        LOG.info("SKIP active project %s", project)
        return
    stats["candidates"] += 1
    LOG.info("CANDIDATE %s %s", kind, path)
    if apply:
        remove_detached(path, project, stats, lambda: not Usage.read().busy(project))


def device_lab_roots(roots, max_depth=5):
    """Find .device-lab directories even inside protected workspaces while leaving source untouched."""
    skip_dirs = PRUNE - {".device-lab"}
    for root in roots:
        if not root.is_dir() or root.is_symlink():
            continue
        base_depth = len(root.parts)
        def fail(error):
            LOG.warning("SCAN %s", error)
        for current, dirs, _ in os.walk(root, followlinks=False, onerror=fail):
            parent = Path(current)
            if parent == root / "developer-cleanup":
                dirs[:] = []
                continue
            if ".device-lab" in dirs:
                lab = parent / ".device-lab"
                if lab.is_dir() and not lab.is_symlink():
                    yield lab
            if len(parent.parts) - base_depth >= max_depth:
                dirs[:] = []
                continue
            dirs[:] = [name for name in dirs
                       if name != ".device-lab" and name not in skip_dirs
                       and not (parent / name).is_symlink()]


def is_device_lab_build_dir(path):
    """Identify disposable QA build artifacts inside .device-lab runs, never logs or evidence."""
    if path.is_symlink() or not path.is_dir() or path.name.startswith(".developer-cleanup-"):
        return False
    if (path / ".git").exists():
        return False
    if path.name == "DerivedData" or path.name.endswith((".xcresult", ".xcarchive")):
        return True
    build_sub = path / "Build"
    if build_sub.is_dir() and not build_sub.is_symlink():
        if any((build_sub / sub).is_dir() and not (build_sub / sub).is_symlink()
               for sub in ("Intermediates.noindex", "Products")):
            return True
    if any((path / marker).is_dir() and not (path / marker).is_symlink()
           for marker in ("ModuleCache.noindex", "Index.noindex")):
        return True
    if path.name in {"build", ".build", "target"}:
        return any((path / marker).exists() and not (path / marker).is_symlink()
                   for marker in DEVICE_LAB_BUILD_MARKERS)
    return False


def device_lab_build_artifacts(run_dir, max_depth=3):
    """Yield disposable QA build artifact directories inside a single .device-lab run."""
    base_depth = len(run_dir.parts)
    for current, dirs, _ in os.walk(run_dir, followlinks=False):
        parent = Path(current)
        depth = len(parent.parts) - base_depth
        matched = []
        next_dirs = []
        for name in sorted(dirs):
            child = parent / name
            if child.is_symlink() or name.startswith(".developer-cleanup-") or name == ".git":
                continue
            if (child / ".git").exists():
                continue
            if is_device_lab_build_dir(child):
                matched.append(child)
            elif depth + 1 < max_depth:
                next_dirs.append(name)
        yield from matched
        dirs[:] = next_dirs


def run_latest_mtime(run_dir):
    latest = run_dir.lstat().st_mtime
    for child in run_dir.iterdir():
        try:
            latest = max(latest, child.lstat().st_mtime)
        except OSError:
            pass
    return latest


def clean_device_lab(lab_dir, apply, cutoff, stats, keep_recent=DEVICE_LAB_KEEP):
    """Rotate aged disposable QA build artifacts inside .device-lab/* while keeping reports and recent runs."""
    if not lab_dir.is_dir() or lab_dir.is_symlink() or kept(lab_dir):
        skip(stats, "protected_or_kept")
        return
    in_git = git(lab_dir.parent, "rev-parse", "--git-dir").returncode == 0
    runs = []
    for entry in sorted(lab_dir.iterdir()):
        if entry.is_symlink() or not entry.is_dir() or entry.name.startswith(".developer-cleanup-"):
            continue
        run_artifacts = list(device_lab_build_artifacts(entry))
        if run_artifacts:
            runs.append((run_latest_mtime(entry), entry, run_artifacts))
    runs.sort(key=lambda item: item[0], reverse=True)
    candidates = runs[keep_recent:]
    if not candidates:
        return
    usage = Usage.read()
    for mtime, run_dir, run_artifacts in candidates:
        if mtime >= cutoff:
            skip(stats, "recent_device_lab")
            continue
        if kept(run_dir):
            skip(stats, "protected_or_kept")
            continue
        if in_git and tracked(run_dir):
            skip(stats, "git_tracked_or_unknown")
            continue
        if usage.busy(run_dir):
            skip(stats, "active_device_lab")
            continue
        for artifact in run_artifacts:
            if artifact.is_symlink() or kept(artifact):
                skip(stats, "protected_or_kept")
                continue
            if in_git and tracked(artifact):
                skip(stats, "git_tracked_or_unknown")
                continue
            targets = [artifact, *(child for child in artifact.iterdir()
                                   if child.is_dir() and not child.is_symlink())]
            if not shallow_old(targets, cutoff):
                skip(stats, "recent_device_lab")
                continue
            if usage.busy(artifact):
                skip(stats, "active_device_lab")
                continue
            stats["candidates"] += 1
            LOG.info("CANDIDATE device_lab %s", artifact)
            if apply:
                remove_detached(artifact, artifact.parent, stats,
                                lambda target=artifact: not Usage.read().busy(target))


def direnv_idle(project, direnv_dir, cutoff):
    """True when a .direnv directory and its project manifests/HEAD have been idle since cutoff."""
    if not shallow_old([direnv_dir], cutoff):
        return False
    activity = [project / name for name in NIX_DIRENV_MANIFESTS]
    head_log = git(project, "rev-parse", "--path-format=absolute", "--git-path", "logs/HEAD")
    if head_log.returncode == 0:
        activity.append(Path(head_log.stdout.strip()))
    present = [entry for entry in activity if entry.exists() or entry.is_symlink()]
    return all(entry.lstat().st_mtime < cutoff for entry in present)


def is_temp_nh_root(target):
    if target.name != "result" or not NH_TEMP_DIR.match(target.parent.name):
        return False
    raw = str(target)
    if any(raw.startswith(prefix) for prefix in ("/var/folders/", "/private/var/folders/", "/tmp/", "/private/tmp/")):
        return True
    try:
        return inside(target.parent, Path(tempfile.gettempdir()).resolve())
    except OSError:
        return False


def valid_nix_gcroot_target(target, uid):
    """Validate that a GC root target is a safe, user-owned symlink directly into /nix/store."""
    if not target.is_absolute() or ".." in target.parts:
        return None
    if target.parent.is_symlink():
        return None
    try:
        info = target.lstat()
        if not target.is_symlink() or info.st_uid != uid:
            return None
        dest = os.readlink(target)
    except OSError:
        return None
    if not dest.startswith("/nix/store/"):
        return None
    return info


def clean_nix_gcroots(home, apply, stats, gcroots_dir=GCROOTS_AUTO_DIR, direnv_cutoff=None, nh_cutoff=None):
    """Unlink stale user-owned .direnv (>30d idle) and leftover nh-darwin* temporary GC root targets."""
    now = time.time()
    direnv_cutoff = now - DIRENV_GCROOT_RETENTION if direnv_cutoff is None else direnv_cutoff
    nh_cutoff = now - NH_TEMP_ROOT_RETENTION if nh_cutoff is None else nh_cutoff
    result = {"direnv_removed": 0, "nh_removed": 0}
    if not gcroots_dir.is_dir():
        return result
    uid = os.getuid()
    usage = Usage.read()
    seen = set()
    nh_candidates = []
    direnv_groups = {}
    for entry in sorted(gcroots_dir.iterdir()):
        if not entry.is_symlink():
            continue
        try:
            target = Path(os.readlink(entry))
        except OSError:
            continue
        if target in seen:
            continue
        seen.add(target)
        info = valid_nix_gcroot_target(target, uid)
        if info is None:
            continue
        if is_temp_nh_root(target):
            nh_candidates.append((target, info))
            continue
        if ".direnv" in target.parts and inside(target, home):
            idx = target.parts.index(".direnv")
            direnv_dir = Path(*target.parts[:idx + 1])
            if direnv_dir.is_symlink():
                continue
            # Ensure no intermediate path component inside .direnv is a symlink.
            parent = target.parent
            symlink_parent = False
            while parent != direnv_dir and inside(parent, direnv_dir):
                if parent.is_symlink():
                    symlink_parent = True
                    break
                parent = parent.parent
            if symlink_parent:
                continue
            direnv_groups.setdefault(direnv_dir, []).append((target, info))

    for target, info in nh_candidates:
        if info.st_mtime >= nh_cutoff:
            skip(stats, "recent_nix_gcroot")
            continue
        if usage.running("nh") or usage.busy(target.parent):
            skip(stats, "active_nix_gcroot")
            continue
        stats["candidates"] += 1
        LOG.info("CANDIDATE nix_nh_gcroot %s", target)
        if apply:
            target.unlink()
            try:
                if target.parent.is_dir() and not any(target.parent.iterdir()):
                    target.parent.rmdir()
            except OSError:
                pass
            stats["cleaned"] += 1
            result["nh_removed"] += 1

    # Evaluate each .direnv directory once before unlinking so the first unlink
    # does not update direnv_dir mtime and hide sibling GC roots.
    for direnv_dir, items in sorted(direnv_groups.items()):
        project = direnv_dir.parent
        if protected(direnv_dir) or kept(project) or protected_project(project):
            skip(stats, "protected_or_kept")
            continue
        if usage.running("direnv") or usage.busy(project):
            skip(stats, "active_nix_gcroot")
            continue
        if (any(info.st_mtime >= direnv_cutoff for _, info in items)
                or not direnv_idle(project, direnv_dir, direnv_cutoff)):
            skip(stats, "recent_nix_gcroot")
            continue
        for target, _ in items:
            stats["candidates"] += 1
            LOG.info("CANDIDATE nix_direnv_gcroot %s", target)
            if apply:
                target.unlink()
                stats["cleaned"] += 1
                result["direnv_removed"] += 1
    stats["nix_gcroots"] = result
    return result


def parse_docker_time(value):
    if not value or not isinstance(value, str) or value.startswith("0001-01-01"):
        return None
    normalized = re.sub(r"\.(\d{6})\d+", r".\1", value.strip())
    if normalized.endswith("Z"):
        normalized = normalized[:-1] + "+00:00"
    try:
        return datetime.fromisoformat(normalized).timestamp()
    except ValueError:
        return None


def docker_protected(name, labels=None):
    labels = labels or {}
    if str(labels.get("developer-cleanup.keep", "")).lower() in {"1", "true", "yes"}:
        return True
    values = [name or "", *labels.keys(), *labels.values()]
    return any("mobileandon" in re.sub(r"[^a-z0-9]", "", str(value).lower()) for value in values)


def disposable_docker_volume(name, labels=None):
    """Allowlist explicit build-cache and ephemeral DB volumes; preserve persistent data volumes."""
    labels = labels or {}
    candidates = [name or ""]
    compose_volume = labels.get("com.docker.compose.volume")
    if compose_volume:
        candidates.append(str(compose_volume))
    if any(DOCKER_CACHE_VOLUME.search(candidate) for candidate in candidates):
        return True
    combined = " ".join(filter(None, candidates))
    tokens = set(re.findall(r"[a-z0-9]+", combined.lower()))
    return bool(tokens & DOCKER_EPHEMERAL_TOKENS) and bool(tokens & DOCKER_DB_TOKENS)


def clean_docker(home, apply, container_cutoff, volume_cutoff, stats, attempt, state=None):
    """Reclaim aged stopped containers, cap BuildKit cache, and prune disposable unreferenced volumes."""
    socket = home / ".orbstack/run/docker.sock"
    if not socket.exists():
        LOG.info("SKIP Docker: local OrbStack socket unavailable")
        return
    docker_stats = {"containers_removed": 0, "volumes_removed": 0, "volumes_preserved": 0}
    # Isolate the selected buildx builder as well as Docker's context.
    with tempfile.TemporaryDirectory(prefix="developer-cleanup-docker-") as docker_config:
        docker = ["docker", "--config", docker_config, "--host", f"unix://{socket}"]

        ids_out = attempt(lambda: run(docker + ["container", "ls", "--all", "--filter", "status=exited",
                                                "--filter", "status=dead", "--format", "{{.ID}}"]))
        container_ids = [line.strip() for line in (ids_out or "").splitlines() if line.strip()]
        stale_containers = []
        if container_ids:
            inspect_out = attempt(lambda: run(docker + ["container", "inspect", "--format", "{{json .}}",
                                                        *container_ids]))
            for line in (inspect_out or "").splitlines():
                line = line.strip()
                if not line:
                    continue
                try:
                    info = json.loads(line)
                except ValueError:
                    continue
                cstate = info.get("State") or {}
                if (cstate.get("Running") or cstate.get("Paused") or cstate.get("Restarting")
                        or cstate.get("Status") not in {"exited", "dead"}):
                    continue
                name = str(info.get("Name") or "").lstrip("/")
                labels = (info.get("Config") or {}).get("Labels") or {}
                if docker_protected(name, labels):
                    continue
                finished = parse_docker_time(cstate.get("FinishedAt")) or parse_docker_time(info.get("Created"))
                if finished is None or finished >= container_cutoff:
                    continue
                cid = info.get("Id")
                if cid:
                    stale_containers.append(cid)
        if stale_containers:
            if apply:
                if attempt(lambda: run(docker + ["container", "rm", *stale_containers])) is not None:
                    docker_stats["containers_removed"] = len(stale_containers)
            else:
                LOG.info("PLAN remove %s stopped Docker containers", len(stale_containers))

        if apply:
            attempt(lambda: run(docker + ["builder", "prune", "--force", "--filter", "until=168h"]))
            attempt(lambda: run(docker + ["builder", "prune", "--force",
                                          "--max-used-space", DOCKER_BUILDKIT_MAX_SPACE]))
            attempt(lambda: run(docker + ["image", "prune", "--force", "--filter", "until=720h"]))
        else:
            attempt(lambda: run(docker + ["system", "df"]))
            LOG.info("PLAN prune BuildKit cache >7d and cap total BuildKit cache at %s; dangling images >30d",
                     DOCKER_BUILDKIT_MAX_SPACE)

        vols_out = attempt(lambda: run(docker + ["volume", "ls", "--filter", "dangling=true",
                                                 "--format", "{{.Name}}"]))
        if vols_out is not None:
            record = state / "docker-volumes.json" if state is not None else None
            seen_dangling = read_json(record) if record is not None else {}
            now = time.time()
            volume_names = [line.strip() for line in vols_out.splitlines() if line.strip()]
            updated_dangling = {name: seen_dangling.get(name, now) for name in volume_names}
            stale_volumes = []
            if volume_names:
                inspect_out = attempt(lambda: run(docker + ["volume", "inspect", "--format", "{{json .}}",
                                                            *volume_names]))
                for line in (inspect_out or "").splitlines():
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        info = json.loads(line)
                    except ValueError:
                        continue
                    name = str(info.get("Name") or "")
                    labels = info.get("Labels") or {}
                    if not name:
                        continue
                    if docker_protected(name, labels) or not disposable_docker_volume(name, labels):
                        docker_stats["volumes_preserved"] += 1
                        continue
                    created = parse_docker_time(info.get("CreatedAt"))
                    first_dangling = updated_dangling.get(name, now)
                    # Require both old creation time and continuous dangling observation across runs.
                    if (record is None or first_dangling >= volume_cutoff
                            or created is None or created >= volume_cutoff):
                        continue
                    stale_volumes.append(name)
            if stale_volumes:
                if apply:
                    if attempt(lambda: run(docker + ["volume", "rm", *stale_volumes])) is not None:
                        docker_stats["volumes_removed"] = len(stale_volumes)
                        for name in stale_volumes:
                            updated_dangling.pop(name, None)
                else:
                    LOG.info("PLAN remove %s unreferenced disposable Docker volumes: %s",
                             len(stale_volumes), ", ".join(stale_volumes[:10]))
            if record is not None:
                attempt(lambda: write_json(record, updated_dangling))
        if docker_stats["volumes_preserved"]:
            LOG.info("PRESERVED %s unreferenced persistent/protected Docker volumes",
                     docker_stats["volumes_preserved"])
    stats["docker"] = docker_stats


def derived_data(home):
    root = home / "Library/Developer/Xcode/DerivedData"
    if not root.is_dir() or root.is_symlink():
        return []
    return sorted(path for path in root.iterdir()
                  if path.is_dir() and not path.is_symlink() and not path.name.startswith(".developer-cleanup-"))


def clean_derived_data(path, apply, cutoff, stats):
    """Xcode recreates per-project DerivedData; recent or open entries stay."""
    if protected(path) or kept(path):
        skip(stats, "protected_or_kept")
        return
    if not shallow_old([path, *(child for child in path.iterdir() if child.is_dir() and not child.is_symlink())], cutoff):
        skip(stats, "recent_derived_data")
        return
    if Usage.read().busy(path):
        skip(stats, "active_derived_data")
        return
    stats["candidates"] += 1
    LOG.info("CANDIDATE xcode %s", path)
    if apply:
        remove_detached(path, path.parent, stats, lambda: not Usage.read().busy(path))


def clean_artifact(kind, path, apply, cutoff, stats, last_use=None):
    if kind != "rust" or protected(path) or kept(path.parent) or protected_project(path.parent):
        skip(stats, "protected_project")
        return
    # Fresh builds read fingerprints without writing, so recorded reads count as use too.
    if (last_use is not None and last_use >= cutoff) or not old_tree(path, cutoff):
        skip(stats, "recent_or_symlink")
        return
    if tracked(path):
        skip(stats, "git_tracked_or_unknown")
        return
    stats["candidates"] += 1
    LOG.info("CANDIDATE %s %s", kind, path)
    if not apply:
        return
    if Usage.read().busy(path.parent) or protected_project(path.parent):
        skip(stats, "active_project")
        LOG.info("SKIP active project %s", path.parent)
        return
    original = path.lstat()
    holding = Path(tempfile.mkdtemp(prefix=".developer-cleanup-", dir=path.parent))
    detached = holding / "target"
    try:
        # New builds use a new target; never delete through their original output path.
        # The Cargo locks keep a build from starting in the old target until it has moved.
        with cargo_locks(path):
            path.rename(detached)
        if Usage.read().busy(path.parent) or protected_project(path.parent):
            raise Busy("Project became active after detaching its old target")
        if not old_tree(detached, cutoff, renamed_root=original):
            raise Busy("Output changed after detaching its old target")
        # A neutral cwd avoids loading project Cargo configuration. Both output paths are explicit.
        with tempfile.TemporaryDirectory(prefix="developer-cleanup-cargo-") as cwd:
            run(["cargo", "clean", "--offline", "--frozen", "--manifest-path", str(path.parent / "Cargo.toml"),
                 "--target-dir", str(detached), "--config", "build.build-dir=" + json.dumps(str(detached))], cwd=cwd)
    finally:
        # Never overwrite a new build or discard remaining output after an error.
        if detached.exists():
            if not path.exists():
                detached.rename(path)
            else:
                LOG.warning("PRESERVED detached output: %s", detached)
        if holding.exists() and not any(holding.iterdir()):
            holding.rmdir()
    stats["cleaned"] += 1


def profiles(target):
    """Cargo profile directories: target/<profile> and target/<triple>/<profile>."""
    found = []
    for first in target.iterdir():
        if first.is_symlink() or not first.is_dir():
            continue
        for candidate in (first, *(child for child in first.iterdir() if child.is_dir() and not child.is_symlink())):
            fingerprint = candidate / ".fingerprint"
            if fingerprint.is_dir() and not fingerprint.is_symlink():
                found.append(candidate)
    return found


@contextmanager
def cargo_locks(target):
    """Hold every profile's Cargo build lock so no build can run while we inspect or delete."""
    handles = []
    try:
        for profile in profiles(target):
            lock = profile / ".cargo-lock"
            if lock.is_symlink():
                raise Busy(f"Cargo lock is a symlink: {lock}")
            if not lock.exists():
                continue
            # Open without creating so the profile directory keeps its mtime.
            handle = lock.open("rb")
            handles.append(handle)
            try:
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise Busy(f"Cargo build running in {profile}") from None
        yield
    finally:
        for handle in handles:
            handle.close()


def observe_units(target, now, seen):
    """Record which build units Cargo read since the last scan, then re-arm their atimes.

    APFS only updates atime when it is older than mtime, so a read is visible once.
    Setting atime just below mtime after each scan makes the next read visible again.
    A unit seen for the first time has no read history yet. Must run under cargo_locks.
    Returns {unit: [first_seen, last_read or None]}.
    """
    units = {}
    for profile in profiles(target):
        for unit in (profile / ".fingerprint").iterdir():
            if not re.fullmatch(r".+-[0-9a-f]{16}", unit.name) or unit.is_symlink() or not unit.is_dir():
                continue
            key = str(unit.relative_to(target))
            files = [entry for entry in unit.iterdir() if entry.is_file() and not entry.is_symlink()]
            if key in seen:
                first, last = seen[key]
                if any(entry.lstat().st_atime_ns >= entry.lstat().st_mtime_ns for entry in files):
                    last = now
            else:
                first, last = now, None
            units[key] = [first, last]
            for entry in files:
                info = entry.lstat()
                os.utime(entry, ns=(info.st_mtime_ns - 1_000_000_000, info.st_mtime_ns), follow_symlinks=False)
    return units


def last_read(units):
    return max((last for _, last in units.values() if last is not None), default=None)


def newest_write(path):
    newest = path.lstat().st_mtime
    for current, dirs, files in os.walk(path, followlinks=False):
        for name in dirs + files:
            newest = max(newest, (Path(current) / name).lstat().st_mtime)
    return newest


def unit_outputs(target, key):
    unit = target / key
    profile = unit.parent.parent
    digest = unit.name.rsplit("-", 1)[1]
    output = re.compile(r".*-" + digest + r"(?:\..*)?")
    paths = [unit]
    if (profile / "build" / unit.name).exists():
        paths.append(profile / "build" / unit.name)
    for folder in ("deps", "examples"):
        if (profile / folder).is_dir() and not (profile / folder).is_symlink():
            paths += sorted(entry for entry in (profile / folder).iterdir() if output.fullmatch(entry.name))
    return paths


def freed_bytes(path):
    """Blocks freed by deleting path; files still hardlinked elsewhere free nothing."""
    entries = [path] if path.is_symlink() or not path.is_dir() else [
        Path(current) / name for current, _, files in os.walk(path, followlinks=False) for name in files]
    total = 0
    for entry in entries:
        info = entry.lstat()
        if info.st_nlink == 1:
            total += info.st_blocks * 512
    return total


def remove(path):
    if path.is_dir() and not path.is_symlink():
        shutil.rmtree(path)
    else:
        path.unlink()


def prune_units(target, apply, units, cutoff, stats):
    """Delete build units Cargo has not read since cutoff and stale incremental sessions. Must run under cargo_locks."""
    stale = [key for key, (first, last) in units.items()
             if first < cutoff and (last is None or last < cutoff)]
    groups = [unit_outputs(target, key) for key in stale]
    for profile in profiles(target):
        incremental = profile / "incremental"
        if incremental.is_dir() and not incremental.is_symlink():
            groups += [[session] for session in incremental.iterdir()
                       if not session.is_symlink() and newest_write(session) < cutoff]
    if not groups:
        return
    size = sum(freed_bytes(entry) for group in groups for entry in group if entry.exists())
    if not apply:
        LOG.info("PLAN prune %s unused build units %.1fGiB in %s", len(groups), size / GIB, target)
        return
    for group in groups:
        # The fingerprint goes first so an interrupted prune leaves units that Cargo rebuilds.
        for entry in group:
            if entry.exists() or entry.is_symlink():
                remove(entry)
    for key in stale:
        del units[key]
    stats["pruned_units"] += len(groups)
    stats["pruned_bytes"] += size
    LOG.info("PRUNED %s unused build units %.1fGiB in %s", len(groups), size / GIB, target)


def scan_roots(home):
    roots = [home / "Develop", home / "Workspaces", home / "orca/workspaces"]
    if home == Path.home():
        # Agent scratchpads hold copied projects that agents built outside their checkout.
        roots.append(Path(f"/private/tmp/claude-{os.getuid()}"))
    return roots


def read_json(path):
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return {}


def report_leftovers(project, stats):
    for holding in project.glob(".developer-cleanup-*"):
        if holding.is_dir() and not holding.is_symlink():
            stats["leftover_bytes"] += freed_bytes(holding)
            LOG.warning("LEFTOVER detached output needs review: %s", holding)


def observe_target(path, seen, stats):
    try:
        with cargo_locks(path):
            return observe_units(path, time.time(), seen)
    except Busy as error:
        skip(stats, "cargo_building")
        LOG.info("SKIP %s", error)
        return None


def prune_target(path, apply, units, cutoff, stats):
    with cargo_locks(path):
        prune_units(path, apply, units, cutoff, stats)


def merged_pr(path, branch, head, cache=None):
    key = f"{path}|{branch}|{head}"
    if cache is not None and key in cache:
        merged, checked = cache[key]
        if merged or time.time() - checked < MERGED_RECHECK:
            return merged
    merged = query_merged_pr(path, branch, head)
    if cache is not None:
        cache[key] = (merged, time.time())
    return merged


def query_merged_pr(path, branch, head):
    env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
    env.update(GH_PROMPT_DISABLED="1", GH_NO_UPDATE_NOTIFIER="1", NO_COLOR="1")
    try:
        result = subprocess.run(["gh", "pr", "list", "--head", branch, "--state", "merged",
                                 "--json", "headRefOid", "--limit", "20"],
                                cwd=path, text=True, capture_output=True, timeout=30, env=env)
        if result.returncode:
            return False
        return any(pr.get("headRefOid") == head for pr in json.loads(result.stdout or "[]"))
    except (OSError, ValueError, AttributeError, subprocess.SubprocessError):
        return False


def finished_project(path, cache=None):
    """A clean feature checkout whose exact HEAD was merged through a pull request."""
    if protected(path):
        return False
    try:
        if git_output(path, "status", "--porcelain", "--untracked-files=normal").strip():
            return False
        branch = git_output(path, "branch", "--show-current").strip()
        head = git_output(path, "rev-parse", "HEAD").strip()
        default = git(path, "symbolic-ref", "--short", "refs/remotes/origin/HEAD").stdout.strip()
    except (OSError, RuntimeError, subprocess.SubprocessError):
        return False
    if not branch or branch in {"main", "master", default.removeprefix("origin/")}:
        return False
    return merged_pr(path, branch, head, cache)


def linked_worktree(path):
    common = git(path, "rev-parse", "--path-format=absolute", "--git-common-dir")
    git_dir = git(path, "rev-parse", "--absolute-git-dir")
    if common.returncode or git_dir.returncode:
        return False
    return common.stdout.strip() != git_dir.stdout.strip()


def project_cutoff(path, cutoff, stats, cache=None, severe_pressure=False):
    effective = cutoff
    finished = time.time() - FINISHED_RETENTION
    if finished > effective and finished_project(path.parent, cache):
        stats["finished_projects"] += 1
        LOG.info("FINISHED merged pull request: %s", path.parent)
        effective = finished
    if severe_pressure and linked_worktree(path.parent):
        worktree_cutoff = time.time() - SEVERE_WORKTREE_RETENTION
        if worktree_cutoff > effective:
            effective = worktree_cutoff
    return effective


def skip(stats, reason):
    stats["skipped"][reason] = stats["skipped"].get(reason, 0) + 1


def write_text(path, value):
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as output:
        temporary = Path(output.name)
        try:
            output.write(value)
            output.flush()
            os.fsync(output.fileno())
            output.close()
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)


def write_json(path, value):
    write_text(path, json.dumps(value, ensure_ascii=False, indent=2) + "\n")


def safe_origin(value):
    """Keep a restoration location without URL passwords, tokens, queries or fragments."""
    value = value.strip()
    if not value or any(ord(char) < 32 for char in value):
        return None
    if "://" in value:
        try:
            parsed = urlsplit(value)
            if parsed.scheme not in {"http", "https", "ssh", "git", "git+ssh", "file"}:
                return None
            host = parsed.hostname or ""
            if ":" in host:
                host = "[" + host + "]"
            if parsed.port:
                host += ":" + str(parsed.port)
            if parsed.scheme in {"ssh", "git+ssh"} and parsed.username == "git":
                host = "git@" + host
            return urlunsplit((parsed.scheme, host, parsed.path, "", ""))
        except ValueError:
            return None
    scp = re.fullmatch(r"(?:(?P<user>[A-Za-z0-9_.-]+)@)?(?P<location>[A-Za-z0-9_.-]+:[^?#]+)(?:[?#].*)?", value)
    if scp:
        return ("git@" if scp["user"] == "git" else "") + scp["location"]
    if value.startswith(("/", "./", "../", "~/")):
        return value
    return None


def repo_identity(info):
    return [info.st_dev, info.st_ino, getattr(info, "st_birthtime", None)]


def repository_details(path):
    before = path.lstat()
    if path.is_symlink():
        raise RuntimeError("Repository path is a symlink")
    head, committed_at = git_output(path, "log", "-1", "--format=%H%x00%cI").strip().split("\0")
    refs = git_output(path, "for-each-ref", "--format=%(refname) %(objectname)",
                      "refs/heads", "refs/remotes")
    origin = safe_origin(git_output(path, "remote", "get-url", "origin"))
    files = git_output(path, "ls-files", "-z").split("\0")
    digest = hashlib.sha256()
    modified, changed, count = 0, 0, 0
    for relative in filter(None, files):
        name = Path(relative)
        if name.is_absolute() or ".." in name.parts:
            raise RuntimeError("Invalid tracked path")
        info = (path / name).lstat()
        # lstat records symlinks without reading their destinations or file contents.
        digest.update(json.dumps([relative, info.st_ino, info.st_mode, info.st_size,
                                  info.st_mtime_ns, info.st_ctime_ns]).encode())
        modified, changed = max(modified, info.st_mtime), max(changed, info.st_ctime)
        count += 1
    after = path.lstat()
    if repo_identity(before) != repo_identity(after) or head != git_output(path, "rev-parse", "HEAD").strip():
        raise RuntimeError("Repository changed during observation")
    digest.update(json.dumps([head, refs, origin, after.st_mtime_ns, after.st_ctime_ns]).encode())
    return {"filesystem_identity": repo_identity(after), "directory_created_at": getattr(after, "st_birthtime", None),
            "directory_changed_at": after.st_ctime, "last_tracked_file_modified_at": modified or None,
            "last_tracked_file_changed_at": changed or None, "tracked_files": count,
            "head": head, "head_committed_at": committed_at, "refs": refs.splitlines(),
            "origin_url": origin, "fingerprint": digest.hexdigest()}


def inventory_path(home, relative):
    path = Path(relative)
    if path.is_absolute() or ".." in path.parts or not path.parts or path.parts[0] not in {"Develop", "Workspaces"}:
        raise RuntimeError("Inventory path is outside workspace roots")
    return home / path


def render_inventory(records):
    def date(value):
        return datetime.fromtimestamp(value).astimezone().isoformat(timespec="seconds") if value else "unknown"

    def cell(value):
        return str(value).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("|", "\\|").replace("\n", " ").replace("\r", " ").replace("`", "'")

    lines = ["# Repository inventory", "", "Clone deletion is disabled. Missing paths have an unverified cause.", "",
             "Created = filesystem birthtime. File modified = tracked file mtime. These are not last-use times.", "",
             "| Path | Status | Created | File modified | First observed | Unchanged since | 30-day review |",
             "| --- | --- | --- | --- | --- | --- | --- |"]
    for record in sorted(records.values(), key=lambda item: (item["path"], item["first_seen_at"])):
        lines.append("| " + " | ".join(map(cell, [record["path"], record["status"],
                     date(record.get("directory_created_at")), date(record.get("last_tracked_file_modified_at")),
                     date(record["first_seen_at"]), date(record["unchanged_since"]), record["age_review_candidate"]])) + " |")
    lines += ["", "## Restoration references", ""]
    for record in sorted(records.values(), key=lambda item: item["path"]):
        lines += ["- " + cell(record["path"]) + " [" + record["status"] + "]",
                  "  - Origin: " + cell(record.get("origin_url") or "unknown"),
                  "  - HEAD: " + cell(record.get("head") or "unknown"),
                  "  - Last present: " + date(record["last_seen_at"])]
    return "\n".join(lines) + "\n"


def update_inventory(report, home, store=None):
    """Retain past clones independently of the rotating runtime logs. Never remove a clone."""
    store = store or home / "Develop/developer-cleanup"
    if store.is_symlink():
        raise RuntimeError("Inventory directory is a symlink")
    if not store.parent.is_dir():
        raise RuntimeError("Inventory parent directory is unavailable")
    store.mkdir(exist_ok=True, mode=0o700)
    store.chmod(0o700)
    registry = store / "repositories.json"
    previous = json.loads(registry.read_text())["repositories"] if registry.exists() else {}
    records = {key: dict(value) for key, value in previous.items()}
    known_paths = {value["path"] for value in records.values()}
    now, events, observed = time.time(), [], set()
    for entry in report["repositories"]:
        if not entry["review_candidate"] and entry["path"] not in known_paths:
            continue
        path = inventory_path(home, entry["path"])
        try:
            if protected_project(path):
                continue
            details = repository_details(path)
        except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
            entry["observation_error"] = "unverifiable"
            LOG.warning("INVENTORY cannot observe %s: %s", path, error)
            continue
        key = hashlib.sha256(json.dumps([entry["path"], details["filesystem_identity"]]).encode()).hexdigest()
        old = records.get(key)
        same = (old is not None and old["status"] == "present" and old.get("fingerprint") == details["fingerprint"]
                and old.get("reasons") == entry["reasons"] and 0 <= now - old["last_seen_at"] <= 2 * 86400)
        record = dict(details, path=entry["path"], status="present", first_seen_at=old["first_seen_at"] if old else now,
                      last_seen_at=now, last_checked_at=now, unchanged_since=old["unchanged_since"] if same else now,
                      review_candidate=entry["review_candidate"], reasons=list(entry["reasons"]))
        anchors = [record["unchanged_since"], record["directory_changed_at"],
                   record["last_tracked_file_modified_at"], record["last_tracked_file_changed_at"], record["directory_created_at"]]
        record["age_review_candidate"] = bool(entry["review_candidate"] and record["origin_url"]
                                               and all(value is not None and now - value >= REPO_RETENTION for value in anchors))
        records[key] = record
        observed.add(key)
        entry["observation"] = record
        if not same:
            events.append({"type": "first_seen" if old is None else "changed", "at": now, "id": key, "record": record})
    for key, record in records.items():
        if key in observed:
            continue
        path = inventory_path(home, record["path"])
        try:
            if not (home / Path(record["path"]).parts[0]).is_dir():
                status = "unverifiable"
            else:
                status = "present" if repo_identity(path.lstat()) == record["filesystem_identity"] else "replaced"
        except FileNotFoundError:
            status = "missing"
        except OSError:
            status = "unverifiable"
        changed = record["status"] != status
        record["status"] = status
        record.update(last_checked_at=now, age_review_candidate=False, review_candidate=False,
                      reasons=["not_observed_in_current_report"], unchanged_since=now)
        if changed:
            events.append({"type": status, "at": now, "id": key, "record": dict(record)})
    if events:
        with (store / "repository-events.jsonl").open("a", encoding="utf-8") as output:
            os.fchmod(output.fileno(), 0o600)
            for event in events:
                output.write(json.dumps(event, ensure_ascii=False) + "\n")
            output.flush()
            os.fsync(output.fileno())
    write_json(registry, {"version": 1, "updated_at": now, "deletion_enabled": False, "repositories": records})
    write_text(store / "repositories.md", render_inventory(records))
    report["inventory"] = {"recorded": len(records), "age_review_candidates": sum(row["age_review_candidate"] for row in records.values()),
                           "store": str(store.relative_to(home))}
    return report


def refresh_inventory(home, state):
    """Refresh known candidates without cache cleanup or replacing the full daily report."""
    cached = state / "repo-report.json"
    registry = home / "Develop/developer-cleanup/repositories.json"
    paths = set()
    if cached.exists():
        paths.update(row["path"] for row in json.loads(cached.read_text())["repositories"] if row["review_candidate"])
    if registry.exists():
        paths.update(row["path"] for row in json.loads(registry.read_text())["repositories"].values())
    repos = [inventory_path(home, relative) for relative in sorted(paths)]
    # Keep the daily report's complete topology when checking nested repositories.
    topology = [inventory_path(home, row["path"]) for row in json.loads(cached.read_text())["repositories"]] if cached.exists() else repos
    report = repository_report(repos, home, topology=topology)
    report["scope"] = "previous_candidates_and_inventory"
    update_inventory(report, home)
    write_json(state / "inventory-report.json", report)
    return {"mode": "inventory", "failures": 0, **report["inventory"]}


def active_r1hn_cwds(home, max_age=7 * 86400):
    """Read-only scan of r1hn session metadata to protect active/recent session directories."""
    root = home / ".local/state/r1hn/sessions"
    if not root.is_dir():
        return set()
    now = time.time()
    protected_dirs = set()
    for meta_file in root.glob("*/meta.json"):
        try:
            data = json.loads(meta_file.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        state = str(data.get("state", ""))
        cwd = data.get("cwd")
        if not isinstance(cwd, str) or not cwd:
            continue
        recent = False
        try:
            recent = (now - meta_file.stat().st_mtime) < max_age
        except OSError:
            pass
        if state in {"running", "moving"} or recent:
            try:
                protected_dirs.add(Path(cwd).resolve())
            except OSError:
                protected_dirs.add(Path(cwd))
    return protected_dirs


def workspace_referenced_paths(paths):
    """Return resolved target paths of sub-repositories linked from any repos.json workspace."""
    referenced = set()
    for candidate in paths:
        if not (candidate / "repos.json").is_file():
            continue
        repos_dir = candidate / "repos"
        if not repos_dir.is_dir():
            continue
        try:
            for item in repos_dir.iterdir():
                if item.is_symlink():
                    try:
                        referenced.add(item.resolve())
                    except OSError:
                        pass
        except OSError:
            continue
    return referenced


def directory_size(path):
    total = 0
    for root, dirs, files in os.walk(path, followlinks=False):
        for name in files:
            try:
                st = (Path(root) / name).lstat()
                total += st.st_size
            except OSError:
                pass
    return total


def load_archive_log(log_path):
    entries = []
    if not log_path.is_file():
        return entries
    for line in log_path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            entries.append(json.loads(line))
        except ValueError:
            continue
    return entries


def detect_reclone_churn(home, entries, churn_window_days=14):
    """Flag repositories that were archived and re-cloned within `churn_window_days`."""
    now = time.time()
    churn = []
    seen = set()
    for entry in reversed(entries):
        rel = entry.get("path")
        archived_at = entry.get("archived_at")
        if not rel or not isinstance(archived_at, (int, float)) or rel in seen:
            continue
        seen.add(rel)
        try:
            target = inventory_path(home, rel)
        except RuntimeError:
            continue
        if target.exists():
            age_days = max(0.0, (now - archived_at) / 86400.0)
            if age_days <= churn_window_days:
                churn.append({
                    "code": "reclone_churn",
                    "path": rel,
                    "origin_url": entry.get("origin_url"),
                    "archived_at": archived_at,
                    "reappeared_within_days": round(age_days, 1),
                    "detail": f"{rel} was archived and re-cloned within {age_days:.1f}d; consider increasing repo retention",
                })
    return churn


def render_archived_markdown(entries, churn):
    def date(value):
        return datetime.fromtimestamp(value).astimezone().isoformat(timespec="seconds") if value else "unknown"

    def cell(value):
        return str(value).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("|", "\\|").replace("\n", " ").replace("\r", " ").replace("`", "'")

    lines = ["# Archived workspaces and repositories", "",
             "Automatic archive removes only clean, pushed, idle checkouts with no ignored local files, active processes, or r1hn sessions.",
             ""]
    if churn:
        lines += ["## Regression warnings (re-clone churn)", ""]
        for item in churn:
            lines.append("- " + cell(item["detail"]))
        lines.append("")
    lines += [
        "| Archived at | Host | Kind | Path | Freed | Reason | Restore |",
        "| --- | --- | --- | --- | --- | --- | --- |",
    ]
    for entry in sorted(entries, key=lambda item: item.get("archived_at", 0), reverse=True):
        freed_mb = entry.get("freed_bytes", 0) / (1024 * 1024)
        lines.append("| " + " | ".join(map(cell, [
            date(entry.get("archived_at")),
            entry.get("host", "unknown"),
            entry.get("kind", "repo"),
            entry.get("path", ""),
            f"{freed_mb:.1f}MiB",
            entry.get("reason", ""),
            entry.get("restore_command", ""),
        ])) + " |")
    return "\n".join(lines) + "\n"


def archive_repositories(report, home, state, apply, retention_days=30, store=None):
    """Safely archive idle, clean, pushed repositories and workspaces and log why each was removed."""
    store = store or home / "Develop/developer-cleanup"
    if not store.parent.is_dir() or store.is_symlink():
        return {"archived": 0, "archive_candidates": 0, "freed_bytes": 0, "reclone_churn": []}
    store.mkdir(exist_ok=True, mode=0o700)
    now = time.time()
    threshold = max(1, int(retention_days)) * 86400
    host = os.uname().nodename.split(".")[0]
    archived_records = []
    candidates = 0
    freed_total = 0

    for entry in report.get("repositories", []):
        obs = entry.get("observation")
        if not entry.get("review_candidate") or not obs or not obs.get("origin_url"):
            continue
        anchors = [obs.get("unchanged_since"), obs.get("directory_changed_at"),
                   obs.get("last_tracked_file_modified_at"), obs.get("last_tracked_file_changed_at"),
                   obs.get("directory_created_at")]
        if not all(value is not None and now - value >= threshold for value in anchors):
            continue
        path = inventory_path(home, entry["path"])
        if not path.is_dir() or path.is_symlink() or kept(path) or protected(path) or protected_project(path):
            continue
        candidates += 1
        origin_url = obs["origin_url"]
        kind = "workspace" if (path / "repos.json").is_file() else "repo"
        restore_cmd = (f"workspace clone {origin_url} ~/{entry['path']}" if kind == "workspace"
                       else f"ghq get {origin_url}")
        idle_days = int(min(now - value for value in anchors) // 86400)
        branch = git(path, "symbolic-ref", "--short", "-q", "HEAD").stdout.strip() or "detached"
        free_gib = shutil.disk_usage(home).free / GIB
        reason = f"idle_days={idle_days}>={retention_days}, clean, pushed_to_origin, no_ignored_data, no_active_sessions, disk_free={free_gib:.1f}GiB"
        if not apply:
            LOG.info("PLAN archive %s %s (%s) restore=%s", kind, entry["path"], reason, restore_cmd)
            continue
        # Final pre-removal verification.
        usage = Usage.read()
        if usage.busy(path) or git(path, "status", "--porcelain=v1", "-z").stdout:
            LOG.info("SKIP archive %s: became active or dirty", entry["path"])
            continue
        freed = directory_size(path)
        staging = path.parent / f".developer-cleanup-archive-{os.getpid()}-{int(now)}"
        try:
            path.rename(staging)
            if Usage.read().busy(staging):
                staging.rename(path)
                LOG.info("SKIP archive %s: became active after detach", entry["path"])
                continue
            shutil.rmtree(staging)
        except OSError as error:
            LOG.error("FAILED archive %s: %s", entry["path"], error)
            if staging.exists() and not path.exists():
                try:
                    staging.rename(path)
                except OSError:
                    pass
            continue
        record = {
            "archived_at": now,
            "host": host,
            "path": entry["path"],
            "kind": kind,
            "reason": reason,
            "origin_url": origin_url,
            "branch": branch,
            "head": obs.get("head"),
            "freed_bytes": freed,
            "restore_command": restore_cmd,
        }
        archived_records.append(record)
        freed_total += freed
        LOG.info("ARCHIVED %s %s (%.1fMiB): %s | restore: %s",
                 kind, entry["path"], freed / (1024 * 1024), reason, restore_cmd)

    log_paths = [store / "archive-log.jsonl"]
    if state is not None:
        log_paths.append(state / "archive-log.jsonl")
    if archived_records:
        for lp in log_paths:
            with lp.open("a", encoding="utf-8") as output:
                os.fchmod(output.fileno(), 0o600)
                for rec in archived_records:
                    output.write(json.dumps(rec, ensure_ascii=False) + "\n")
                output.flush()
                os.fsync(output.fileno())
    all_entries = load_archive_log(store / "archive-log.jsonl")
    churn = detect_reclone_churn(home, all_entries)
    if all_entries or churn:
        write_text(store / "archived.md", render_archived_markdown(all_entries, churn))
    for item in churn:
        LOG.warning("REGRESSION %s: %s", item["code"], item["detail"])
    return {
        "archived": len(archived_records),
        "archive_candidates": candidates,
        "freed_bytes": freed_total,
        "reclone_churn": churn,
    }


def ecosystem_report(home, state):
    """Unified observability summary: cleanup, archived repos, re-clone churn and r1hn telemetry."""
    store = home / "Develop/developer-cleanup"
    archive_entries = load_archive_log(store / "archive-log.jsonl")
    churn = detect_reclone_churn(home, archive_entries)
    summary = {
        "host": os.uname().nodename.split(".")[0],
        "disk_free_gib": round(shutil.disk_usage(home).free / GIB, 1),
        "latest_cleanup": read_json(state / "latest-summary.json") if (state / "latest-summary.json").is_file() else None,
        "archive": {
            "total_archived": len(archive_entries),
            "total_freed_mib": round(sum(e.get("freed_bytes", 0) for e in archive_entries) / (1024 * 1024), 1),
            "recent": archive_entries[-5:],
            "reclone_churn": churn,
        },
        "r1hn_telemetry": None,
    }
    if shutil.which("r1hn"):
        try:
            proc = subprocess.run(["r1hn", "telemetry", "--since", "7d", "--json"],
                                  text=True, capture_output=True, timeout=10, check=False)
            if proc.returncode == 0 and proc.stdout.strip():
                summary["r1hn_telemetry"] = json.loads(proc.stdout)
        except (OSError, ValueError, subprocess.SubprocessError):
            pass
    return summary


def repository_report(paths, home, topology=None):
    """Inventory only. Cached remote refs do not prove that a clone can be removed."""
    usage = Usage.read()
    r1hn_cwds = active_r1hn_cwds(home)
    ws_refs = workspace_referenced_paths(topology if topology is not None else paths)
    common_states, entries = {}, []

    checked = git_output

    for path in paths:
        entry = {"path": str(path.relative_to(home)), "review_candidate": False}
        try:
            if protected_project(path):
                entry["reasons"] = ["protected_project"]
                entries.append(entry)
                continue
            resolved_path = path.resolve()
            common = checked(path, "rev-parse", "--path-format=absolute", "--git-common-dir").strip()
            git_dir = checked(path, "rev-parse", "--absolute-git-dir").strip()
            if common not in common_states:
                branches = checked(path, "rev-list", "--count", "--branches", "--not", "--remotes")
                stash = checked(path, "stash", "list", "--format=%H")
                worktrees = checked(path, "worktree", "list", "--porcelain", "-z")
                common_states[common] = (int(branches), bool(stash),
                                         sum(field.startswith("worktree ") for field in worktrees.split("\0")))
            ahead, stash, worktrees = common_states[common]
            status = checked(path, "status", "--porcelain=v1", "-z", "--untracked-files=normal",
                             "--ignore-submodules=none")
            ignored = checked(path, "ls-files", "--others", "--ignored", "--exclude-standard",
                              "--directory", "-z")
            head_ahead = int(checked(path, "rev-list", "--count", "HEAD", "--not", "--remotes"))
            origin = git(path, "remote", "get-url", "origin")
            conditions = {
                "linked_worktree": common != git_dir,
                "dirty": bool(status), "ignored_data": bool(ignored),
                "local_commits": bool(ahead or head_ahead), "stash": stash,
                "other_worktrees": worktrees != 1,
                "no_origin": origin.returncode != 0 or not origin.stdout.strip(),
                "active_project": usage.busy(path),
                "r1hn_session_active": any(inside(cwd, resolved_path) or inside(resolved_path, cwd) for cwd in r1hn_cwds),
                "workspace_referenced": resolved_path in ws_refs,
                "nested_repository": any(other != path and (inside(other, path) or inside(path, other))
                                         for other in (topology if topology is not None else paths)),
            }
            entry["reasons"] = [name for name, present in conditions.items() if present]
            entry["review_candidate"] = not entry["reasons"]
        except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
            entry["reasons"] = ["unverifiable"]
            LOG.warning("REPORT cannot verify %s: %s", path, error)
        entries.append(entry)
    report = {"generated_at": time.time(), "remote_refs": "cached; not fetched",
              "deletion_enabled": False, "repositories": entries,
              "review_candidates": sum(entry["review_candidate"] for entry in entries)}
    LOG.info("REPOSITORIES checked=%s review_candidates=%s deletion_enabled=false",
             len(entries), report["review_candidates"])
    return report


def cleanup(home, apply, monitor=False, state=None, archive_repos=False, repo_retention_days=30,
            gcroots_dir=None):
    free_before = shutil.disk_usage(home).free
    pressure = free_before < LOW_FREE
    severe_pressure = free_before < SEVERE_LOW_FREE
    retention = SEVERE_PRESSURE_RETENTION if severe_pressure else (PRESSURE_RETENTION if pressure else RETENTION)
    build_retention = (SEVERE_BUILD_RETENTION if severe_pressure
                       else (PRESSURE_BUILD_RETENTION if pressure else BUILD_RETENTION))
    stats = {"mode": "monitor" if monitor else "daily", "apply": apply,
             "started_at": time.time(), "free_before": free_before,
             "pressure": pressure, "severe_pressure": severe_pressure,
             "retention_days": retention // 86400,
             "candidates": 0, "cleaned": 0, "finished_projects": 0, "pruned_units": 0, "pruned_bytes": 0, "leftover_bytes": 0,
             "skipped": {}, "failures": 0}
    try:
        stats["build_load"] = build_load()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        LOG.warning("SKIP build load sample: %s", error)
    if state is not None and shutil.which("/usr/bin/xcrun"):
        try:
            reap_simulators(apply, state, stats)
        except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
            stats["failures"] += 1
            LOG.error("FAILED simulator check: %s", error)
    if monitor and not pressure:
        stats["free_after"] = free_before
        LOG.info("SKIP monitor: free space >=100GiB")
        return stats
    now = time.time()
    cutoff = now - retention
    build_cutoff = now - build_retention

    def attempt(action):
        try:
            return action()
        except Busy as error:
            skip(stats, "busy_or_usage_unknown")
            LOG.info("SKIP %s", error)
        except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
            stats["failures"] += 1
            LOG.error("FAILED %s", error)
            if isinstance(error, subprocess.CalledProcessError) and error.stdout:
                LOG.error("%s", error.stdout[-8000:])

    if not monitor:
        # User generations only: privileged store GC stays with nix-darwin's existing job.
        command = ["nh", "clean", "user", "--keep", "5", "--keep-since", "14d",
                   "--no-gc", "--no-gcroots", "--no-direnv"]
        attempt(lambda: run(command + ([] if apply else ["--dry"])))
        effective_gcroots = gcroots_dir if gcroots_dir is not None else (
            GCROOTS_AUTO_DIR if home == Path.home() else None)
        if effective_gcroots is not None:
            attempt(lambda: clean_nix_gcroots(home, apply, stats, gcroots_dir=effective_gcroots))

    repos = []
    roots = scan_roots(home)
    record = state / "units.json" if state is not None else None
    seen = read_json(record) if record is not None else {}
    observed, merged = {}, read_json(state / "merged.json") if state is not None else {}
    for kind, path in artifacts(roots, include_repos=not monitor):
        if kind == "repo":
            # Clone reports cover the owner's checkouts, not copies in agent scratchpads.
            if inside(path, home):
                repos.append(path)
            continue
        if kind != "rust":
            if pressure and apply and shutil.disk_usage(home).free >= TARGET_FREE:
                skip(stats, "free_space_target_reached")
            elif not monitor or severe_pressure:
                item_cutoff = (max(build_cutoff, time.time() - SEVERE_WORKTREE_RETENTION)
                               if severe_pressure and linked_worktree(path.parent) else build_cutoff)
                attempt(lambda: clean_build_output(kind, path, apply, item_cutoff, stats))
            continue
        attempt(lambda: report_leftovers(path.parent, stats))
        if protected(path) or kept(path.parent) or attempt(lambda: protected_project(path.parent)) is not False:
            skip(stats, "protected_project")
            continue
        units = attempt(lambda: observe_target(path, seen.get(str(path), {}), stats))
        if units is None:
            # Building or unreadable: keep the previous history instead of losing it.
            observed[str(path)] = seen.get(str(path), {})
            continue
        observed[str(path)] = units
        if pressure and apply and shutil.disk_usage(home).free >= TARGET_FREE:
            skip(stats, "free_space_target_reached")
            continue
        unit_cutoff = attempt(lambda: project_cutoff(path, cutoff, stats, merged, severe_pressure=severe_pressure)) or cutoff
        attempt(lambda: clean_artifact(kind, path, apply, unit_cutoff, stats, last_read(units)))
        if path.exists():
            # Variants inside a live target are cheap to rebuild, so they get the short retention.
            attempt(lambda: prune_target(path, apply, units, max(unit_cutoff, time.time() - UNIT_RETENTION), stats))
    if record is not None:
        attempt(lambda: write_json(record, observed))
        attempt(lambda: write_json(state / "merged.json", merged))

    if not monitor or severe_pressure:
        lab_cutoff = time.time() - (PRESSURE_DEVICE_LAB_RETENTION if pressure else DEVICE_LAB_RETENTION)
        for lab_dir in device_lab_roots(roots):
            if pressure and apply and shutil.disk_usage(home).free >= TARGET_FREE:
                skip(stats, "free_space_target_reached")
                break
            attempt(lambda d=lab_dir: clean_device_lab(d, apply, lab_cutoff, stats))

    if not monitor:
        derived_cutoff = time.time() - DERIVED_RETENTION
        for path in derived_data(home):
            attempt(lambda: clean_derived_data(path, apply, derived_cutoff, stats))

        # Each tool removes only cache entries that no project or install references.
        def prune(name, command, busy_names):
            def action():
                usage = Usage.read()
                if any(usage.running(busy) for busy in busy_names):
                    skip(stats, name + "_running")
                elif apply:
                    with tempfile.TemporaryDirectory(prefix="developer-cleanup-" + name + "-") as cwd:
                        run(command, cwd=cwd)
                else:
                    LOG.info("PLAN %s (unused cache only)", shlex.join(command))
            attempt(action)
        prune("uv", ["uv", "cache", "prune"], {"uv"})
        prune("pnpm", ["pnpm", "store", "prune"], {"pnpm"})
        # Extracted crate sources and Git checkouts; Cargo recreates them from the kept archives.
        prune("cargo", ["cargo-cache", "--autoclean"], BUILDERS)
        report = attempt(lambda: repository_report(repos, home))
        if report is not None and state is not None:
            attempt(lambda: update_inventory(report, home))
            if archive_repos:
                archive_stats = attempt(lambda: archive_repositories(
                    report, home, state, apply, retention_days=repo_retention_days))
                if archive_stats is not None:
                    stats["archive"] = archive_stats
            attempt(lambda: write_json(state / "repo-report.json", report))

    # Never start a VM or follow a remote Docker context during scheduled cleanup.
    if not monitor:
        docker_retention = min(DOCKER_CONTAINER_RETENTION, retention)
        docker_vol_retention = min(DOCKER_VOLUME_RETENTION, retention)
        clean_docker(home, apply, time.time() - docker_retention, time.time() - docker_vol_retention,
                     stats, attempt, state=state)
    stats["free_after"] = shutil.disk_usage(home).free
    if apply and state is not None and stats["free_after"] < LOW_FREE and sys.platform == "darwin":
        stamp = state / "last-notification"
        if not stamp.exists() or time.time() - stamp.stat().st_mtime >= 86400:
            message = f'空き容量は{stats["free_after"] / GIB:.1f}GiBです。developer-cleanupのログを確認してください。'
            result = attempt(lambda: run(["/usr/bin/osascript", "-e",
                                         f'display notification {json.dumps(message, ensure_ascii=False)} '
                                         'with title "ストレージ容量不足"']))
            if result is not None:
                stamp.touch(mode=0o600)
    return stats


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true", help="Perform cleanup (default: dry-run)")
    parser.add_argument("--archive-repos", action="store_true",
                        help="Archive clean, pushed, idle repositories/workspaces and write audit log")
    parser.add_argument("--repo-retention-days", type=int, default=30,
                        help="Idle days before a clean pushed repository becomes eligible for archive (default: 30)")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--monitor", action="store_true", help="Only check capacity and reclaim aged Rust output below 100GiB")
    modes.add_argument("--inventory-only", action="store_true", help="Update the durable inventory of known clone candidates without cleanup")
    modes.add_argument("--report", action="store_true", help="Print unified ecosystem storage, archive, churn and r1hn telemetry report as JSON")
    args = parser.parse_args()
    home = Path.home()
    state = home / ".local/state/developer-cleanup"
    state.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.umask(0o077)
    if args.report:
        print(json.dumps(ecosystem_report(home, state), ensure_ascii=False, indent=2))
        return 0
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s",
                        handlers=[logging.StreamHandler(sys.stdout), RotatingFileHandler(
                            state / "cleanup.log", maxBytes=2_000_000, backupCount=3)])
    with (state / "run.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            LOG.info("SKIP another cleanup is running")
            return 0
        LOG.info("START mode=%s monitor=%s inventory=%s archive_repos=%s retention_days=%s",
                 "apply" if args.apply else "dry-run", args.monitor, args.inventory_only,
                 args.archive_repos, args.repo_retention_days)
        try:
            stats = (refresh_inventory(home, state) if args.inventory_only else
                     cleanup(home, args.apply, args.monitor, state,
                             archive_repos=args.archive_repos,
                             repo_retention_days=args.repo_retention_days))
        except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
            LOG.error("FAILED %s", error)
            return 1
        write_json(state / "latest-summary.json", stats)
        write_json(state / (stats["mode"] + "-summary.json"), stats)
        LOG.info("SUMMARY %s", json.dumps(stats))
        LOG.info("END failures=%s", stats["failures"])
        return bool(stats["failures"])


if __name__ == "__main__":
    raise SystemExit(main())
