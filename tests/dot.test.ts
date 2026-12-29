import { afterEach, expect, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, symlinkSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

// `dot apply` refuses a checkout behind origin/main (it would roll the
// system back) unless --force; a checkout ahead of main applies.
const dot = readFileSync(resolve("nix/home-manager/programs/dot.sh"), "utf8");
const roots: string[] = [];

afterEach(() => {
  for (const root of roots.splice(0)) rmSync(root, { recursive: true, force: true });
});

function git(cwd: string, ...args: string[]) {
  const result = Bun.spawnSync(["git", ...args], {
    cwd,
    env: { ...process.env, GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_NOSYSTEM: "1" },
    stdout: "pipe", stderr: "pipe",
  });
  if (result.exitCode !== 0) throw new Error(result.stderr.toString());
}

function fixture() {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "dot-test-")));
  roots.push(root);
  const origin = join(root, "origin.git");
  const work = join(root, "dotfiles");
  git(root, "init", "--quiet", "--bare", "--initial-branch=main", origin);
  git(root, "clone", "--quiet", origin, work);
  const commit = (message: string) =>
    git(work, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false",
      "commit", "--quiet", "--allow-empty", "-m", message);
  commit("one");
  git(work, "push", "--quiet", "origin", "HEAD:main");
  // nh is a shell function placed before dot.sh, so no executable is written.
  const script = join(root, "dot");
  writeFileSync(script, `dot_kind=home\ndot_target=me\n${withNh(root)}${dot}`);
  const run = (...args: string[]) => {
    const result = Bun.spawnSync(["bash", script, ...args], {
      env: {
        ...process.env,
        DOTFILES_DIR: work,
        GIT_CONFIG_GLOBAL: "/dev/null",
        GIT_CONFIG_NOSYSTEM: "1",
      },
      stdout: "pipe", stderr: "pipe",
    });
    return { code: result.exitCode, err: result.stderr.toString() };
  };
  return { root, origin, work, commit, run };
}

function withNh(root: string) {
  return `nh() { printf '%s\\n' "$*" > ${join(root, "nh-args")}; }\n`;
}

test("a checkout behind origin/main is refused unless --force", () => {
  const f = fixture();
  // Someone else moves main ahead.
  const other = join(f.root, "other");
  git(f.root, "clone", "--quiet", f.origin, other);
  git(other, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false",
    "commit", "--quiet", "--allow-empty", "-m", "two");
  git(other, "push", "--quiet", "origin", "HEAD:main");
  const refused = f.run("apply");
  expect(refused.code).toBe(1);
  expect(refused.err).toContain("1 commits behind origin/main");
  expect(existsSync(join(f.root, "nh-args"))).toBe(false);
  const forced = f.run("apply", "--force", "--dry");
  expect(forced.code).toBe(0);
  expect(readFileSync(join(f.root, "nh-args"), "utf8")).toBe(`home switch ${f.work} -c me --dry\n`);
});

test("a checkout ahead of origin/main applies", () => {
  const f = fixture();
  f.commit("work not merged yet");
  const applied = f.run("apply");
  expect(applied.code).toBe(0);
  expect(readFileSync(join(f.root, "nh-args"), "utf8")).toBe(`home switch ${f.work} -c me\n`);
});

test("dot update brew runs update, upgrade, and cleanup", () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "dot-brew-test-")));
  roots.push(root);
  const log = join(root, "brew-calls.log");
  const script = join(root, "dot");
  writeFileSync(
    script,
    `dot_kind=darwin\ndot_target=RMB\nbrew() { printf '%s\\n' "$*" >> ${JSON.stringify(log)}; }\n${dot}`,
  );
  const result = Bun.spawnSync(["bash", script, "update", "brew"], {
    env: { ...process.env, DOTFILES_DIR: root },
    stdout: "pipe",
    stderr: "pipe",
  });
  expect(result.exitCode, result.stderr.toString()).toBe(0);
  expect(readFileSync(log, "utf8").trim().split("\n")).toEqual([
    "update",
    "upgrade",
    "cleanup --prune=14 -s",
  ]);
});

test("dot worktrees scans both Develop and Workspaces without duplicate entries", () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "dot-worktrees-test-")));
  roots.push(root);
  const home = join(root, "home");
  const develop = join(home, "Develop");
  const workspaces = join(home, "Workspaces");
  mkdirSync(join(develop, "org"), { recursive: true });
  mkdirSync(join(workspaces, "team/repos"), { recursive: true });

  const makeRepoWithStaleWorktree = (mainDir: string, wtDir: string) => {
    const bare = join(root, `${mainDir.replaceAll("/", "_")}.bare.git`);
    git(root, "init", "--quiet", "--bare", "--initial-branch=main", bare);
    git(root, "clone", "--quiet", bare, mainDir);
    git(
      mainDir,
      "-c",
      "user.name=t",
      "-c",
      "user.email=t@example.com",
      "-c",
      "commit.gpgsign=false",
      "commit",
      "--quiet",
      "--allow-empty",
      "-m",
      "init",
    );
    git(mainDir, "push", "--quiet", "origin", "HEAD:main");
    git(mainDir, "worktree", "add", "--quiet", "-b", "feature/stale", wtDir, "origin/main");
    const headLog = Bun.spawnSync(
      ["git", "-C", wtDir, "rev-parse", "--path-format=absolute", "--git-path", "logs/HEAD"],
      { stdout: "pipe", stderr: "pipe" },
    ).stdout.toString().trim();
    const oldDate = new Date(Date.now() - 20 * 86400 * 1000);
    utimesSync(headLog, oldDate, oldDate);
  };

  const devMain = join(develop, "org/dev-repo");
  const devWt = join(develop, "org/dev-repo-wt");
  makeRepoWithStaleWorktree(devMain, devWt);

  // Also link devMain inside Workspaces/team/repos to verify deduplication.
  symlinkSync(devMain, join(workspaces, "team/repos/dev-repo"));

  const wsMain = join(workspaces, "ws-repo");
  const wsWt = join(workspaces, "ws-repo-wt");
  makeRepoWithStaleWorktree(wsMain, wsWt);

  const script = join(root, "dot");
  writeFileSync(script, `dot_kind=darwin\ndot_target=RMB\n${dot}`);
  const result = Bun.spawnSync(["bash", script, "worktrees", "--days", "14"], {
    env: {
      ...process.env,
      HOME: home,
      DOTFILES_DIR: root,
      GIT_CONFIG_GLOBAL: "/dev/null",
      GIT_CONFIG_NOSYSTEM: "1",
    },
    stdout: "pipe",
    stderr: "pipe",
  });
  expect(result.exitCode, result.stderr.toString()).toBe(0);
  const paths = result.stdout
    .toString()
    .trim()
    .split("\n")
    .filter(Boolean)
    .map((line) => line.split("\t")[1]);
  expect(paths.sort()).toEqual([devWt, wsWt].sort());

  // Missing argument to --days returns usage error cleanly.
  const missingDays = Bun.spawnSync(["bash", script, "worktrees", "--days"], {
    env: { ...process.env, HOME: home, DOTFILES_DIR: root },
    stdout: "pipe",
    stderr: "pipe",
  });
  expect(missingDays.exitCode).toBe(64);
});

test("dot update-diff reports updated, added, and removed flake.lock inputs with GitHub compare URLs", () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "dot-update-diff-")));
  roots.push(root);
  const work = join(root, "dotfiles");
  mkdirSync(work, { recursive: true });
  git(work, "init", "--quiet", "--initial-branch=main");

  const baseLock = {
    nodes: {
      root: { inputs: { nixpkgs: "nixpkgs", removedInput: "removedInput" } },
      nixpkgs: {
        locked: {
          type: "github",
          owner: "NixOS",
          repo: "nixpkgs",
          rev: "1111111111111111111111111111111111111111",
          narHash: "sha256-old",
          lastModified: 1700000000,
        },
      },
      removedInput: {
        locked: {
          type: "github",
          owner: "acme",
          repo: "old-tool",
          rev: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
          narHash: "sha256-rm",
          lastModified: 1700000001,
        },
      },
    },
    root: "root",
    version: 7,
  };
  writeFileSync(join(work, "flake.lock"), JSON.stringify(baseLock, null, 2));
  git(work, "add", "flake.lock");
  git(
    work,
    "-c",
    "user.name=t",
    "-c",
    "user.email=t@example.com",
    "-c",
    "commit.gpgsign=false",
    "commit",
    "--quiet",
    "-m",
    "base lock",
  );

  const script = join(root, "dot");
  writeFileSync(script, `dot_kind=home\ndot_target=me\n${dot}`);
  const run = (...args: string[]) =>
    Bun.spawnSync(["bash", script, ...args], {
      env: {
        ...process.env,
        DOTFILES_DIR: work,
        GIT_CONFIG_GLOBAL: "/dev/null",
        GIT_CONFIG_NOSYSTEM: "1",
      },
      stdout: "pipe",
      stderr: "pipe",
    });

  // Clean working tree has zero changes.
  const noDiff = run("update-diff", "--json");
  expect(noDiff.exitCode, noDiff.stderr.toString()).toBe(0);
  expect(JSON.parse(noDiff.stdout.toString()).changed_count).toBe(0);

  // Modify working tree flake.lock: update nixpkgs, remove removedInput, add addedInput.
  const nextLock = {
    nodes: {
      root: { inputs: { nixpkgs: "nixpkgs", addedInput: "addedInput" } },
      nixpkgs: {
        locked: {
          type: "github",
          owner: "NixOS",
          repo: "nixpkgs",
          rev: "2222222222222222222222222222222222222222",
          narHash: "sha256-new",
          lastModified: 1700001000,
        },
      },
      addedInput: {
        locked: {
          type: "github",
          owner: "acme",
          repo: "new-tool",
          rev: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
          narHash: "sha256-add",
          lastModified: 1700002000,
        },
      },
    },
    root: "root",
    version: 7,
  };
  writeFileSync(join(work, "flake.lock"), JSON.stringify(nextLock, null, 2));

  const jsonRes = run("update-diff", "--json");
  expect(jsonRes.exitCode, jsonRes.stderr.toString()).toBe(0);
  const parsed = JSON.parse(jsonRes.stdout.toString());
  expect(parsed.base).toBe("HEAD");
  expect(parsed.changed_count).toBe(3);

  const byName = Object.fromEntries(parsed.changes.map((c: { name: string }) => [c.name, c]));
  expect(byName.nixpkgs.status).toBe("updated");
  expect(byName.nixpkgs.compare_url).toBe(
    "https://github.com/NixOS/nixpkgs/compare/1111111111111111111111111111111111111111...2222222222222222222222222222222222222222",
  );
  expect(byName.addedInput.status).toBe("added");
  expect(byName.addedInput.compare_url).toBe(
    "https://github.com/acme/new-tool/commit/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
  );
  expect(byName.removedInput.status).toBe("removed");

  // Alias diff-upstream and human-readable output work as expected.
  const humanRes = run("diff-upstream", "--base", "HEAD");
  expect(humanRes.exitCode, humanRes.stderr.toString()).toBe(0);
  const humanOut = humanRes.stdout.toString();
  expect(humanOut).toContain("updated  nixpkgs  11111111 -> 22222222");
  expect(humanOut).toContain("https://github.com/NixOS/nixpkgs/compare/");

  // Missing --base argument exits 64.
  expect(run("update-diff", "--base").exitCode).toBe(64);
});

test("dot audit-telemetry checks /etc/hosts, T3 Code config, and active connections", () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "dot-audit-telemetry-")));
  roots.push(root);
  const script = join(root, "dot");
  writeFileSync(script, `dot_kind=home\ndot_target=me\n${dot}`);

  const hostsBlocked = join(root, "hosts-blocked");
  writeFileSync(hostsBlocked, "127.0.0.1 localhost\n0.0.0.0 ingest.t3.codes\n");

  const hostsUnblocked = join(root, "hosts-unblocked");
  writeFileSync(hostsUnblocked, "127.0.0.1 localhost\n# 0.0.0.0 ingest.t3.codes\n");

  const t3Off = join(root, "t3-off.json");
  writeFileSync(t3Off, JSON.stringify({ telemetry: false }));

  const t3On = join(root, "t3-on.json");
  writeFileSync(t3On, JSON.stringify({ telemetry: true }));

  const netClean = join(root, "net-clean");
  writeFileSync(netClean, "node 123 user 10u IPv4 0t0 TCP 127.0.0.1:50000->140.82.112.4:443 (ESTABLISHED)\n");

  const netLeak = join(root, "net-leak");
  writeFileSync(netLeak, "t3 456 user 11u IPv4 0t0 TCP 10.0.0.2:51234->ingest.t3.codes:443 (ESTABLISHED)\n");

  const run = (env: Record<string, string>, ...args: string[]) =>
    Bun.spawnSync(["bash", script, "audit-telemetry", ...args], {
      env: { ...process.env, HOME: root, DOTFILES_DIR: root, ...env },
      stdout: "pipe",
      stderr: "pipe",
    });

  // Passing configuration: hosts blocked, T3 telemetry off, no active telemetry connections.
  const pass = run(
    {
      DOT_HOSTS_FILE: hostsBlocked,
      DOT_T3_CONFIG: t3Off,
      DOT_AUDIT_NET_FILE: netClean,
    },
    "--json",
  );
  expect(pass.exitCode, pass.stderr.toString()).toBe(0);
  const passJson = JSON.parse(pass.stdout.toString());
  expect(passJson.ok).toBe(true);
  expect(passJson.hosts_blocks[0]).toEqual({ domain: "ingest.t3.codes", blocked: true });
  expect(passJson.t3_code.status).toBe("disabled");
  expect(passJson.active_connections).toEqual([]);
  expect(passJson.warnings).toEqual([]);

  // Failing configuration: unblocked hosts + T3 telemetry enabled + active connection.
  const fail = run(
    {
      DOT_HOSTS_FILE: hostsUnblocked,
      DOT_T3_CONFIG: t3On,
      DOT_AUDIT_NET_FILE: netLeak,
    },
    "--json",
  );
  expect(fail.exitCode).toBe(1);
  const failJson = JSON.parse(fail.stdout.toString());
  expect(failJson.ok).toBe(false);
  expect(failJson.hosts_blocks[0].blocked).toBe(false);
  expect(failJson.t3_code.status).toBe("enabled");
  expect(failJson.active_connections.length).toBe(1);
  expect(failJson.warnings.length).toBe(3);

  // Unknown option returns usage error 64.
  expect(run({ DOT_AUDIT_NET_FILE: netClean }, "--bogus").exitCode).toBe(64);
});
