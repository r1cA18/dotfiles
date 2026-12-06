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
// pnpm/node/sqlite3/ssh/scp, and a fake systemctl that starts a small Bun server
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
    R1CODE_DEPLOY_FEED_HOST: "feedhost",
    R1CODE_DEPLOY_FEED_DIR: "~/feed",
    R1CODE_DEPLOY_FEED_PORT: "8448",
  };

  sh(join(bin, "pnpm"), 'if [ "$1" = exec ]; then mkdir -p apps/server/dist && echo > apps/server/dist/bin.mjs; fi');
  sh(join(bin, "node"), "echo 0.1.10");
  sh(join(bin, "sqlite3"), `dest=\${2#.backup \\'}; cp "$1" "\${dest%\\'}"`);
  // ssh to "feedhost" runs the command in ${root}/feedhost, the feed host's
  // home; scp copies there. Both log to feed.log in the order they ran.
  const feedHome = join(root, "feedhost");
  mkdirSync(feedHome);
  sh(
    join(bin, "ssh"),
    `echo "$*" >> ${root}/ssh.log
while [ "$1" = -o ]; do shift 2; done
host=$1; shift
[ "$host" = feedhost ] || exit 0
echo "ssh $*" >> ${root}/feed.log
cd ${feedHome} && exec bash -c "$*"`,
  );
  sh(
    join(bin, "scp"),
    `while [ "\${1#-}" != "$1" ]; do shift; done
n=$#; dest=\${!n}; path=\${dest#feedhost:}
for src in "\${@:1:n-1}"; do
  echo "scp $(basename "$src") $path" >> ${root}/feed.log
  cp "$src" ${feedHome}/"$path"
done`,
  );
  sh(join(bin, "tailscale"), `echo '{"Self":{"DNSName":"feedhost.example.ts.net."}}'`);
  sh(join(bin, "pgrep"), '[ -n "${FAKE_APP_RUNNING-}" ] && echo 123');
  sh(join(bin, "uname"), `if [ "$1" = -s ]; then echo "\${FAKE_UNAME:-Darwin}"; else exec /usr/bin/uname "$@"; fi`);
  writeFileSync(
    join(root, "server.ts"),
    `const server = Bun.serve({ hostname: "127.0.0.1", port: 0, fetch(req) {
      // Like a real host, report the commit it was built from: the current release's. The
      // older in-place build reports none, as hosts from before serverRevision do.
      const release = require("node:path").basename(
        require("node:fs").readlinkSync(${JSON.stringify(join(deployRoot, "current"))}));
      const serverRevision = Bun.env.FAKE_SERVER_REVISION ??
        (/^[0-9a-f]{12}$/.test(release) ? release : undefined);
      return new URL(req.url).pathname === "/.well-known/r1code/environment"
        ? Response.json({ serverVersion: "0.1.10", serverRevision }) : new Response("no", { status: 404 });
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
  return { root, origin, deployRoot, feedHome, env, commit, run, link, count, backups };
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
    expect(r.out).toContain(`serving:  0.1.10+${b.slice(0, 12)}`);
  },
  60_000,
);

test("a host that reports another commit than the deployed one is rolled back", () => {
  const f = fixture();
  const a = f.commit("apps/server/src/persistence/Migrations/001.ts", "1");
  const b = f.commit("README.md", "no migration");
  expect(f.run("--rev", a).code).toBe(0);

  f.env.FAKE_SERVER_REVISION = "0123456789ab";
  const r = f.run("--rev", b);
  expect(r.code).toBe(1);
  expect(r.err).toContain("the server reports 0.1.10+0123456789ab");
  expect(f.link("current")).toBe(rel(a));
}, 60_000);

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

// A build-desktop-mac.sh that writes the feed files of the version in
// desktop-version and records its arguments.
const fakeDesktopBuild = `#!/usr/bin/env bash
set -eu
out=""
install=true
args="$*"
while [ $# -gt 0 ]; do
  case $1 in
  --out) out=$2; shift ;;
  --feed-url) shift ;;
  --no-install) install=false ;;
  esac
  shift
done
v=$(cat desktop-version)
for f in zip zip.blockmap dmg; do echo "$v" > "$out/r1-code-$v-arm64.$f"; done
printf 'version: %s\\npath: r1-code-%s-arm64.zip\\n' "$v" "$v" > "$out/latest-mac.yml"
echo "$args" >> "$HOME/desktop-build.log"
if [ "$install" = true ]; then echo "$v" > "$HOME/installed"; fi
`;

test("--desktop publishes the feed with latest-mac.yml last and keeps three versions", () => {
  const f = fixture();
  f.commit("scripts/build-desktop-mac.sh", fakeDesktopBuild);
  let rev = "";
  for (const version of ["0.2.9", "0.2.10", "0.2.11", "0.2.12"]) {
    rev = f.commit("desktop-version", version);
    const r = f.run("--desktop", "--rev", rev);
    expect(r.err).toContain("the feed serves " + version);
    expect(r.code).toBe(0);
  }
  const feed = join(f.feedHome, "feed");
  expect(readFileSync(join(feed, "latest-mac.yml"), "utf8")).toContain("version: 0.2.12");
  expect(readdirSync(feed).sort()).toEqual(
    ["0.2.10", "0.2.11", "0.2.12"]
      .flatMap((v) => ["dmg", "zip", "zip.blockmap"].map((ext) => `r1-code-${v}-arm64.${ext}`))
      .concat("latest-mac.yml")
      .sort(),
  );

  // The versioned files go first; latest-mac.yml goes under a temporary name
  // and is renamed into place; the last line reads the version back.
  const log = readFileSync(join(f.root, "feed.log"), "utf8").trim().split("\n").slice(-8);
  expect(log[0]).toBe("ssh tailscale status --json");
  expect(log[1]).toBe("ssh mkdir -p -- feed");
  expect(log.slice(2, 5).every((line) => line.startsWith("scp r1-code-0.2.12-arm64."))).toBe(true);
  expect(log[5]).toBe("scp latest-mac.yml feed/.latest-mac.yml.tmp");
  expect(log[6]).toBe("ssh bash -s -- feed 3");
  expect(log[7]).toStartWith("ssh sed -n");

  const builds = readFileSync(join(f.root, "desktop-build.log"), "utf8").trim().split("\n");
  expect(builds.at(-1)).toContain("--feed-url https://feedhost.example.ts.net:8448/ --out ");
  expect(builds.at(-1)).toContain("--no-install");
  expect(existsSync(join(f.root, "installed"))).toBe(false);

  expect(f.run("--status").out).toContain("feed:     0.2.12 (feedhost)");

  // --install leaves the install to the build script, once the app is quit.
  f.env.R1CODE_DEPLOY_FEED_URL = "https://feed.example/";
  f.env.FAKE_APP_RUNNING = "1";
  const r = f.run("--desktop", "--rev", rev, "--install");
  expect(r.code).toBe(1);
  expect(r.err).toContain("quit r1 code.app");
  delete f.env.FAKE_APP_RUNNING;
  expect(f.run("--desktop", "--rev", rev, "--install").code).toBe(0);
  expect(readFileSync(join(f.root, "desktop-build.log"), "utf8").trim().split("\n").at(-1)).toBe(
    `--feed-url https://feed.example/ --out ${join(f.deployRoot, "desktop-out", rev.slice(0, 12))}`,
  );
  expect(readFileSync(join(f.root, "installed"), "utf8").trim()).toBe("0.2.12");
}, 60_000);

test("--desktop refuses a revision without --out, another OS and other hosts", () => {
  const f = fixture();
  const rev = f.commit("scripts/build-desktop-mac.sh", "#!/usr/bin/env bash\necho old build\n");
  let r = f.run("--desktop", "--rev", rev);
  expect(r.code).toBe(1);
  expect(r.err).toContain("has no scripts/build-desktop-mac.sh with --out");
  expect(existsSync(join(f.deployRoot, "releases"))).toBe(false);

  f.env.FAKE_UNAME = "Linux";
  r = f.run("--desktop", "--rev", rev);
  expect(r.code).toBe(1);
  expect(r.err).toContain("run it on a Mac");
  delete f.env.FAKE_UNAME;

  expect(f.run("--desktop", "--all").code).toBe(2);
  expect(f.run("--install").code).toBe(2);
  f.env.R1CODE_DEPLOY_FEED_HOST = "";
  r = f.run("--desktop");
  expect(r.code).toBe(1);
  expect(r.err).toContain("no feed host");
  expect(f.run("--status").out).toContain("feed:     none");
}, 30_000);
