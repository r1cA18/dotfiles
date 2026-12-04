import { afterEach, expect, test } from "bun:test";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  readlinkSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

// r1code-deploy.sh against a temporary root: a local origin repository, fake
// pnpm/node/sqlite3/ssh, and a fake systemctl that starts a small Bun server
// answering the environment descriptor (or nothing, for a broken release).
const script = resolve("nix/home-manager/programs/r1code-deploy.sh");
const roots: string[] = [];

afterEach(() => {
  for (const root of roots.splice(0)) {
    const pidFile = join(root, "server.pid");
    if (existsSync(pidFile)) {
      try {
        process.kill(Number(readFileSync(pidFile, "utf8")));
      } catch {}
    }
    rmSync(root, { recursive: true, force: true });
  }
});

function sh(path: string, body: string) {
  writeFileSync(path, `#!/usr/bin/env bash\n${body}\n`);
  chmodSync(path, 0o755);
}

function fixture() {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "r1code-deploy-test-")));
  roots.push(root);
  const bin = join(root, "bin");
  const origin = join(root, "origin");
  const deployRoot = join(root, "share");
  const state = join(root, "state");
  mkdirSync(bin);
  mkdirSync(join(state, "userdata"), { recursive: true });
  writeFileSync(join(state, "userdata", "statev2.sqlite"), "db");

  const env: Record<string, string> = {
    ...process.env,
    HOME: root,
    GIT_CONFIG_GLOBAL: "/dev/null",
    GIT_CONFIG_NOSYSTEM: "1",
    GIT_AUTHOR_NAME: "t",
    GIT_AUTHOR_EMAIL: "t@example.com",
    GIT_COMMITTER_NAME: "t",
    GIT_COMMITTER_EMAIL: "t@example.com",
    PATH: `${bin}:${process.env.PATH}`,
    R1CODE_DEPLOY_ROOT: deployRoot,
    R1CODE_DEPLOY_STATE_HOME: state,
    R1CODE_DEPLOY_REPO: origin,
    R1CODE_DEPLOY_PIN: "0000000000000000000000000000000000000000",
    R1CODE_DEPLOY_SERVICE: "systemd:r1code",
    R1CODE_DEPLOY_PEERS: "homelab",
    R1CODE_DEPLOY_KEEP: "1",
    R1CODE_DEPLOY_HEALTH_TIMEOUT: "5",
  };

  sh(join(bin, "pnpm"), 'if [ "$1" = exec ]; then mkdir -p apps/server/dist && echo > apps/server/dist/bin.mjs; fi');
  sh(join(bin, "node"), "echo 0.1.10");
  sh(join(bin, "sqlite3"), `dest=\${2#.backup \\'}; cp "$1" "\${dest%\\'}"`);
  sh(join(bin, "ssh"), `echo "$*" >> ${root}/ssh.log`);
  writeFileSync(
    join(root, "server.ts"),
    `const server = Bun.serve({ hostname: "127.0.0.1", port: 0, fetch(req) {
      return new URL(req.url).pathname === "/.well-known/r1code/environment"
        ? Response.json({ serverVersion: "0.1.10" }) : new Response("no", { status: 404 });
    } });
    await Bun.write(${JSON.stringify(join(state, "userdata", "server-runtime.json"))},
      JSON.stringify({ pid: process.pid, origin: "http://127.0.0.1:" + server.port }));`,
  );
  sh(
    join(bin, "systemctl"),
    `[ "$1 $2 $3" = "--user restart r1code" ] || exit 2
echo restart >> ${root}/restarts.log
[ -f ${root}/server.pid ] && kill "$(cat ${root}/server.pid)" 2>/dev/null
rm -f ${root}/server.pid
[ -f ${deployRoot}/current/broken ] && exit 0
nohup ${process.execPath} ${root}/server.ts >/dev/null 2>&1 &
echo $! > ${root}/server.pid`,
  );
  // GNU mv -T renames over the symlink; the BSD equivalent is -h.
  if (Bun.spawnSync(["mv", "--version"]).exitCode !== 0) {
    sh(join(bin, "mv"), 'if [ "$1" = -T ]; then shift; exec /bin/mv -fh "$@"; fi\nexec /bin/mv "$@"');
  }

  const git = (...args: string[]) => {
    const result = Bun.spawnSync(["git", "-C", origin, ...args], { env });
    if (result.exitCode !== 0) throw new Error(result.stderr.toString());
    return result.stdout.toString().trim();
  };
  mkdirSync(join(origin, "apps/server/src/persistence/Migrations"), { recursive: true });
  git("init", "--quiet");
  const commit = (file: string, content: string) => {
    mkdirSync(join(origin, file, ".."), { recursive: true });
    writeFileSync(join(origin, file), content);
    git("add", "-A");
    git("commit", "--quiet", "-m", file);
    return git("rev-parse", "HEAD");
  };

  const run = (...args: string[]) => {
    const result = Bun.spawnSync(["bash", "-o", "errexit", "-o", "nounset", "-o", "pipefail", script, ...args], {
      env,
      stdout: "pipe",
      stderr: "pipe",
    });
    return { code: result.exitCode, out: result.stdout.toString(), err: result.stderr.toString() };
  };
  const link = (name: string) => {
    try {
      return readlinkSync(join(deployRoot, name));
    } catch {
      return null;
    }
  };
  const count = (file: string) =>
    existsSync(join(root, file)) ? readFileSync(join(root, file), "utf8").trim().split("\n").length : 0;
  const backups = () =>
    existsSync(join(deployRoot, "backups")) ? readdirSync(join(deployRoot, "backups")) : [];
  return { root, origin, deployRoot, env, commit, run, link, count, backups };
}

const rel = (rev: string) => `releases/${rev.slice(0, 12)}`;

test(
  "deploys releases, backs up before migrations, prunes, rolls back and survives a broken release",
  () => {
    const f = fixture();
    const a = f.commit("apps/server/src/persistence/Migrations/001.ts", "1");
    const b = f.commit("apps/server/src/persistence/Migrations/002.ts", "2");
    const c = f.commit("README.md", "no migration");
    const d = f.commit("broken", "the server does not start");

    let r = f.run("--rev", a);
    expect(r.code).toBe(0);
    expect(f.link("current")).toBe(rel(a));
    expect(f.link("previous")).toBeNull();
    expect(f.backups().length).toBe(1);

    expect(f.run("--rev", b).code).toBe(0);
    expect(f.backups().length).toBe(2);
    expect(f.run("--rev", c).code).toBe(0);
    expect(f.backups().length).toBe(2);
    expect(f.link("current")).toBe(rel(c));
    expect(f.link("previous")).toBe(rel(b));
    // KEEP=1: the previous release stays, the older one goes.
    expect(existsSync(join(f.deployRoot, rel(a)))).toBe(false);
    expect(f.count("restarts.log")).toBe(3);

    r = f.run("--rev", c);
    expect(r.err).toContain("already current");
    expect(f.count("restarts.log")).toBe(3);

    r = f.run("--rollback");
    expect(r.code).toBe(0);
    expect(f.link("current")).toBe(rel(b));
    expect(f.link("previous")).toBe(rel(c));

    r = f.run("--rev", d);
    expect(r.code).toBe(1);
    expect(r.err).toContain("rolled back to " + rel(b));
    expect(f.link("current")).toBe(rel(b));
    expect(f.link("previous")).toBe(rel(c));
    expect(existsSync(join(f.deployRoot, rel(d), ".r1code-deploy-built"))).toBe(true);

    r = f.run("--status");
    expect(r.out).toContain(`current:  ${b.slice(0, 12)} (${rel(b)})`);
    expect(r.out).toContain("serving:  0.1.10");
  },
  60_000,
);

test("a checkout deploys its committed HEAD, refuses uncommitted changes and peers get the same rev", () => {
  const f = fixture();
  f.commit("apps/server/src/persistence/Migrations/001.ts", "1");
  const checkout = join(f.root, "checkout");
  Bun.spawnSync(["git", "clone", "--quiet", f.origin, checkout], { env: f.env });
  writeFileSync(join(checkout, "local.txt"), "x");
  let r = f.run(checkout);
  expect(r.code).toBe(1);
  expect(r.err).toContain("uncommitted changes");

  Bun.spawnSync(["git", "-C", checkout, "add", "-A"], { env: f.env });
  Bun.spawnSync(["git", "-C", checkout, "commit", "--quiet", "-m", "local"], { env: f.env });
  const head = Bun.spawnSync(["git", "-C", checkout, "rev-parse", "HEAD"], { env: f.env }).stdout.toString().trim();
  r = f.run("--all", checkout);
  expect(r.code).toBe(0);
  expect(f.link("current")).toBe(rel(head));
  expect(readFileSync(join(f.root, "ssh.log"), "utf8")).toBe(`homelab r1code-deploy --rev ${head} \n`);

  r = f.run("--host", "homelab", "--rollback");
  expect(r.code).toBe(0);
  expect(f.link("current")).toBe(rel(head));
  expect(f.count("ssh.log")).toBe(2);
}, 30_000);

test("the first deploy keeps the older in-place build as previous", () => {
  const f = fixture();
  const a = f.commit("apps/server/src/persistence/Migrations/001.ts", "1");
  const src = join(f.deployRoot, "src");
  mkdirSync(f.deployRoot, { recursive: true });
  Bun.spawnSync(["git", "clone", "--quiet", f.origin, src], { env: f.env });
  Bun.spawnSync(["ln", "-s", src, join(f.deployRoot, "current")]);
  const b = f.commit("README.md", "no migration");

  expect(f.run("--rev", b).code).toBe(0);
  expect(f.link("previous")).toBe(src);
  // Only the README differs from the in-place build: no backup.
  expect(f.backups()).toEqual([]);
  expect(f.run("--rollback").code).toBe(0);
  expect(f.link("current")).toBe(src);
  expect(f.run("--status").out).toContain(`current:  ${a.slice(0, 12)} (${src})`);
}, 30_000);
