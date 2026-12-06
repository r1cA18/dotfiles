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
const bashBin = process.env.R1CODE_DEPLOY_BASH || "bash";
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
  const bashEnv = join(root, "no-progcomp.bash");
  mkdirSync(bin);
  mkdirSync(join(state, "userdata"), { recursive: true });
  writeFileSync(join(state, "userdata", "statev2.sqlite"), "db");
  writeFileSync(
    bashEnv,
    // pkgs.writeShellApplication runs with Nix's non-interactive pkgs.bash
    // (no readline/progcomp builtins); disable them so unit tests catch them.
    'for _b in bind compgen complete compopt; do enable -n "$_b" 2>/dev/null || true; done\nunset _b\n',
  );

  const env: Record<string, string> = {
    ...process.env,
    HOME: root,
    BASH_ENV: bashEnv,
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
  // .backup copies the file; a query lists one table whose row count is the
  // file's size, so databases with other contents differ.
  sh(
    join(bin, "sqlite3"),
    `if [ "$1" = -readonly ]; then
  shift; [ "$1" = -separator ] && shift 2
  case $2 in *sqlite_master*) echo threads ;; *) echo "threads $(wc -c < "$1" | tr -d ' ')" ;; esac
  exit 0
fi
dest=\${2#.backup \\'}; cp "$1" "\${dest%\\'}"`,
  );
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
cd ${feedHome} && exec '${bashBin.replaceAll("'", "'\\''")}' -c "$*"`,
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
  // curl serves https URLs from the feed directory, as tailscale serve does
  // (nothing answers with FAKE_FEED_DOWN); the health check's http goes to
  // the real curl.
  sh(
    join(bin, "curl"),
    `url=""; probe=false
for arg; do case $arg in https://* | http://*) url=$arg ;; -o) probe=true ;; esac; done
case $url in
https://*)
  [ -z "\${FAKE_FEED_DOWN-}" ] || exit 7
  [ "$probe" = false ] || exit 0
  [ -z "\${FAKE_FEED_STALE-}" ] || { echo "version: 0.0.1"; exit 0; }
  file=${feedHome}/feed/\${url#https://*/}
  [ -f "$file" ] || exit 22
  cat "$file" ;;
*) exec ${Bun.which("curl")} "$@" ;;
esac`,
  );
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
  // A broken release does not answer; one with a `migrates` file migrates the
  // database first.
  const db = join(state, "userdata", "statev2.sqlite");
  sh(
    join(bin, "systemctl"),
    `[ "$1 $3" = "--user r1code" ] || exit 2
echo "$2" >> ${root}/restarts.log
[ -f ${root}/server.pid ] && kill "$(cat ${root}/server.pid)" 2>/dev/null
rm -f ${root}/server.pid
[ "$2" = stop ] && exit 0
if [ -f ${deployRoot}/current/broken ]; then
  if [ -f ${deployRoot}/current/migrates ]; then
    echo migrated > ${db}; echo wal > ${db}-wal
  fi
  exit 0
fi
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
  git("init", "--quiet", "--initial-branch=main");
  const commit = (file: string, content: string) => {
    mkdirSync(join(origin, file, ".."), { recursive: true });
    writeFileSync(join(origin, file), content);
    git("add", "-A");
    git("commit", "--quiet", "-m", file);
    return git("rev-parse", "HEAD");
  };

  const run = (...args: string[]) => {
    const result = Bun.spawnSync([bashBin, "-o", "errexit", "-o", "nounset", "-o", "pipefail", script, ...args], {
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
  return { root, origin, deployRoot, feedHome, db, env, git, commit, run, link, count, backups };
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

test("a failed deploy and --rollback put back the database backup of their switch", () => {
  const f = fixture();
  const userdata = join(f.db, "..");
  const aside = (label: string) => readdirSync(userdata).filter((n) => n.startsWith(`statev2.sqlite.${label}-`)).sort();
  const a = f.commit("apps/server/src/persistence/Migrations/001.ts", "1");
  expect(f.run("--rev", a).code).toBe(0);

  // b migrates the database, then does not answer.
  f.commit("apps/server/src/persistence/Migrations/002.ts", "2");
  f.commit("migrates", "");
  const b = f.commit("broken", "");
  let r = f.run("--rev", b);
  expect(r.code).toBe(1);
  expect(r.err).toContain(`backing up the state database to ${join(f.deployRoot, "backups")}`);
  expect(r.err).toContain("restored the state database from");
  expect(r.err).toContain("rolled back to " + rel(a));
  expect(f.link("current")).toBe(rel(a));
  expect(readFileSync(f.db, "utf8")).toBe("db");
  expect(existsSync(f.db + "-wal")).toBe(false);
  const failed = aside("failed");
  expect(failed.length).toBe(2);
  expect(failed[1]).toBe(failed[0] + "-wal");
  expect(readFileSync(join(userdata, failed[0]), "utf8").trim()).toBe("migrated");
  expect(readFileSync(f.root + "/restarts.log", "utf8").trim().split("\n").slice(-3)).toEqual(["restart", "stop", "start"]);

  // c fixes b; --rollback puts back the backup taken when c replaced a and
  // keeps the database c wrote.
  f.git("rm", "--quiet", "broken", "migrates");
  f.git("commit", "--quiet", "-m", "fix");
  const c = f.git("rev-parse", "HEAD");
  expect(f.run("--rev", c).code).toBe(0);
  expect(f.backups().some((n) => n.endsWith(`-${a.slice(0, 12)}-${c.slice(0, 12)}.sqlite`))).toBe(true);
  writeFileSync(f.db, "written by c");
  // Without --restore-db only the code goes back; the backup and what it
  // would discard are shown.
  r = f.run("--rollback");
  expect(r.code).toBe(0);
  expect(r.err).toMatch(/the database backup .*-[0-9a-f]{12}\.sqlite was taken .*, 0d 0h 0m ago/);
  expect(r.err).toContain("threads: 12 rows now, 2 in the backup");
  expect(r.err).toContain("run r1code-deploy --rollback --restore-db");
  expect(f.link("current")).toBe(rel(a));
  expect(readFileSync(f.db, "utf8")).toBe("written by c");
  expect(aside("rolled-back")).toEqual([]);
  expect(f.run("--rollback").code).toBe(0);
  expect(f.link("current")).toBe(rel(c));

  r = f.run("--rollback", "--restore-db");
  expect(r.code).toBe(0);
  expect(r.err).toContain("threads: 12 rows now, 2 in the backup");
  expect(f.link("current")).toBe(rel(a));
  expect(readFileSync(f.db, "utf8")).toBe("db");
  expect(aside("rolled-back").map((n) => readFileSync(join(userdata, n), "utf8"))).toEqual(["written by c"]);

  // Back to c: no backup was taken for that switch, so --restore-db refuses
  // and a plain rollback keeps the database.
  r = f.run("--rollback", "--restore-db");
  expect(r.code).toBe(1);
  expect(r.err).toContain("nothing was switched");
  expect(f.link("current")).toBe(rel(a));
  r = f.run("--rollback");
  expect(r.code).toBe(0);
  expect(r.err).toContain("the database stays as it is");
  expect(f.link("current")).toBe(rel(c));
  expect(readFileSync(f.db, "utf8")).toBe("db");
}, 60_000);

test("a restore that cannot copy the backup keeps the database and leaves the service stopped", () => {
  const f = fixture();
  const a = f.commit("apps/server/src/persistence/Migrations/001.ts", "1");
  expect(f.run("--rev", a).code).toBe(0);
  const b = f.commit("apps/server/src/persistence/Migrations/002.ts", "2");
  expect(f.run("--rev", b).code).toBe(0);
  writeFileSync(f.db, "written by b");
  const backup = f.backups().find((n) => n.endsWith(`-${a.slice(0, 12)}-${b.slice(0, 12)}.sqlite`))!;
  chmodSync(join(f.deployRoot, "backups", backup), 0o000);

  const r = f.run("--rollback", "--restore-db");
  expect(r.code).toBe(1);
  expect(r.err).toContain("could not put");
  expect(r.err).toContain("the service was not started; nothing was switched");
  expect(f.link("current")).toBe(rel(b));
  expect(readFileSync(f.db, "utf8")).toBe("written by b");
  expect(readdirSync(join(f.db, "..")).filter((n) => n.startsWith("statev2.sqlite."))).toEqual([]);
  expect(readFileSync(f.root + "/restarts.log", "utf8").trim().split("\n").at(-1)).toBe("stop");
  expect(f.run("--rev", b, "--restore-db").code).toBe(2);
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
// desktop-version and records its arguments. FAKE_UNSIGNED stands for a Mac
// without a Developer ID: --require-developer-id then fails.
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
  --require-developer-id) [ -z "\${FAKE_UNSIGNED-}" ] || exit 1 ;;
  esac
  shift
done
v=$(cat desktop-version)
for f in zip zip.blockmap dmg; do echo "$v" > "$out/r1-code-$v-arm64.$f"; done
printf 'version: %s\\npath: r1-code-%s-arm64.zip\\n' "$v" "$v" > "$out/latest-mac.yml"
echo "$args" >> "$HOME/desktop-build.log"
if [ "$install" = true ]; then echo "$v" > "$HOME/installed"; fi
`;

const feedFiles = (...versions: string[]) =>
  versions
    .flatMap((v) => ["dmg", "zip", "zip.blockmap"].map((ext) => `r1-code-${v}-arm64.${ext}`))
    .concat("latest-mac.yml")
    .sort();
const feedUrl = "https://feedhost.example.ts.net:8448/";

test("--desktop publishes the feed with latest-mac.yml last and keeps three versions", () => {
  const f = fixture();
  f.commit("scripts/build-desktop-mac.sh", fakeDesktopBuild);
  let rev = "";
  for (const version of ["0.2.9", "0.2.10", "0.2.11", "0.2.12"]) {
    rev = f.commit("desktop-version", version);
    const r = f.run("--desktop", "--rev", rev);
    expect(r.err).toContain(`the feed serves ${version} at ${feedUrl}`);
    expect(r.code).toBe(0);
  }
  const feed = join(f.feedHome, "feed");
  expect(readFileSync(join(feed, "latest-mac.yml"), "utf8")).toContain("version: 0.2.12");
  expect(readdirSync(feed).sort()).toEqual(feedFiles("0.2.10", "0.2.11", "0.2.12"));

  // The feed is read first; every file goes under a temporary name, the
  // versioned ones before latest-mac.yml, and is renamed into place.
  const names = feedFiles("0.2.12").filter((n) => n !== "latest-mac.yml");
  const log = readFileSync(join(f.root, "feed.log"), "utf8").trim().split("\n").slice(-8);
  expect(log).toEqual([
    "ssh tailscale status --json",
    "ssh mkdir -p -- feed",
    `ssh bash -s -- feed ${names.join(" ")}`,
    ...names.map((n) => `scp ${n} feed/.${n}.tmp`),
    "scp latest-mac.yml feed/.latest-mac.yml.tmp",
    `ssh bash -s -- feed 3 ${names.join(" ")}`,
  ]);

  // Built in its own worktree, which goes once the build succeeded.
  const builds = readFileSync(join(f.root, "desktop-build.log"), "utf8").trim().split("\n");
  expect(builds.at(-1)).toBe(
    `--feed-url ${feedUrl} --out ${join(f.deployRoot, "desktop-out", rev.slice(0, 12))} --no-install --require-developer-id`,
  );
  expect(existsSync(join(f.deployRoot, "releases"))).toBe(false);
  expect(readdirSync(join(f.deployRoot, "desktop-build"))).toEqual([]);
  expect(existsSync(join(f.root, "installed"))).toBe(false);

  expect(f.run("--status").out).toContain(`feed:     0.2.12 (${feedUrl})`);

  // --install leaves the install to the build script, once the app is quit.
  f.env.R1CODE_DEPLOY_FEED_URL = "https://feed.example/";
  f.env.FAKE_APP_RUNNING = "1";
  let r = f.run("--desktop", "--rev", rev, "--install", "--force");
  expect(r.code).toBe(1);
  expect(r.err).toContain("quit r1 code.app");
  delete f.env.FAKE_APP_RUNNING;
  r = f.run("--desktop", "--rev", rev, "--install", "--force");
  expect(r.code).toBe(0);
  expect(r.err).toContain("the feed already has r1-code-0.2.12-arm64.zip");
  expect(readFileSync(join(f.root, "desktop-build.log"), "utf8").trim().split("\n").at(-1)).toBe(
    `--feed-url https://feed.example/ --out ${join(f.deployRoot, "desktop-out", rev.slice(0, 12))} --require-developer-id`,
  );
  expect(readFileSync(join(f.root, "installed"), "utf8").trim()).toBe("0.2.12");
}, 60_000);

test("--desktop publishes only Developer ID builds of main that are newer than the feed", () => {
  const f = fixture();
  f.commit("scripts/build-desktop-mac.sh", fakeDesktopBuild);
  const older = f.commit("desktop-version", "0.3.1");
  const rev = f.commit("desktop-version", "0.3.2");
  expect(f.run("--desktop", "--rev", rev).code).toBe(0);
  const feed = join(f.feedHome, "feed");
  const latest = () => readFileSync(join(feed, "latest-mac.yml"), "utf8");
  const lastBuild = () => readFileSync(join(f.root, "desktop-build.log"), "utf8").trim().split("\n").at(-1);

  // Not newer than the feed: the same version, or an older one.
  let r = f.run("--desktop", "--rev", rev);
  expect(r.code).toBe(1);
  expect(r.err).toContain("the feed has 0.3.2 and 0.3.2 is not newer");
  r = f.run("--desktop", "--rev", older);
  expect(r.code).toBe(1);
  expect(r.err).toContain("the feed has 0.3.2 and 0.3.1 is not newer");
  expect(latest()).toContain("version: 0.3.2");

  // A file of the same name with other content is never replaced, --force or not.
  writeFileSync(join(feed, "r1-code-0.3.2-arm64.zip"), "another build");
  r = f.run("--desktop", "--rev", rev, "--force");
  expect(r.code).toBe(1);
  expect(r.err).toContain("feedhost:feed/r1-code-0.3.2-arm64.zip has other content");
  expect(readFileSync(join(feed, "r1-code-0.3.2-arm64.zip"), "utf8")).toBe("another build");
  expect(readdirSync(feed).filter((n) => n.startsWith("."))).toEqual([]);

  // A revision off origin/main.
  f.git("checkout", "--quiet", "-b", "feature");
  const branch = f.commit("desktop-version", "0.3.9");
  f.git("checkout", "--quiet", "main");
  r = f.run("--desktop", "--rev", branch);
  expect(r.code).toBe(1);
  expect(r.err).toContain(`${branch.slice(0, 12)} is not on origin/main`);
  expect(lastBuild()).not.toContain(branch.slice(0, 12));

  // Without a Developer ID the build fails and its worktree stays.
  const next = f.commit("desktop-version", "0.3.3");
  f.env.FAKE_UNSIGNED = "1";
  r = f.run("--desktop", "--rev", next);
  expect(r.code).toBe(1);
  expect(r.err).toContain(`the desktop build of ${next.slice(0, 12)} failed`);
  expect(existsSync(join(f.deployRoot, "desktop-build", next.slice(0, 12)))).toBe(true);
  expect(latest()).toContain("version: 0.3.2");

  // --allow-unsigned builds it (a branch too) but does not publish it.
  r = f.run("--desktop", "--rev", branch, "--allow-unsigned");
  expect(r.code).toBe(0);
  expect(r.err).toContain("--allow-unsigned builds are not published");
  expect(lastBuild()).not.toContain("--require-developer-id");
  expect(latest()).toContain("version: 0.3.2");
  expect(readdirSync(join(f.deployRoot, "desktop-build"))).toEqual([]);
  delete f.env.FAKE_UNSIGNED;
  expect(f.run("--desktop", "--force", "--allow-unsigned").code).toBe(2);
  expect(f.run("--force").code).toBe(2);
  expect(f.run("--allow-unsigned").code).toBe(2);

  // The feed must answer over HTTPS before the build, and serve the new
  // version after the upload.
  f.env.FAKE_FEED_DOWN = "1";
  r = f.run("--desktop", "--rev", next);
  expect(r.code).toBe(1);
  expect(r.err).toContain(`${feedUrl} does not answer; publish feed on feedhost with tailscale serve`);
  expect(f.run("--status").out).toContain(`feed:     0.3.2 on feedhost, but ${feedUrl} does not serve it`);
  delete f.env.FAKE_FEED_DOWN;
  f.env.FAKE_FEED_STALE = "1";
  r = f.run("--desktop", "--rev", next);
  expect(r.code).toBe(1);
  expect(r.err).toContain(`published 0.3.3, but ${feedUrl}latest-mac.yml serves 0.0.1`);
  delete f.env.FAKE_FEED_STALE;

  f.env.R1CODE_DEPLOY_FEED_URL = "http://feed.example/";
  r = f.run("--desktop", "--rev", next);
  expect(r.code).toBe(1);
  expect(r.err).toContain("the feed URL http://feed.example/ is not https");
}, 60_000);

test("--desktop refuses a revision without --out or --require-developer-id, another OS and other hosts", () => {
  const f = fixture();
  let rev = f.commit("scripts/build-desktop-mac.sh", "#!/usr/bin/env bash\necho old build\n");
  let r = f.run("--desktop", "--rev", rev);
  expect(r.code).toBe(1);
  expect(r.err).toContain("has no scripts/build-desktop-mac.sh with --out");
  expect(existsSync(join(f.deployRoot, "desktop-build"))).toBe(false);

  rev = f.commit("scripts/build-desktop-mac.sh", "#!/usr/bin/env bash\n# --out only\n");
  r = f.run("--desktop", "--rev", rev);
  expect(r.code).toBe(1);
  expect(r.err).toContain("cannot require a Developer ID");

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

test("--desktop runs without programmable completion builtins and requires every artifact pattern", () => {
  const f = fixture();
  for (const builtin of ["bind", "compgen", "complete", "compopt"]) {
    const probe = Bun.spawnSync([bashBin, "-c", `command -v ${builtin}`], {
      env: f.env,
      stdout: "pipe",
      stderr: "pipe",
    });
    expect(probe.exitCode).not.toBe(0);
  }

  f.commit("desktop-version", "0.4.0");
  const rev = f.commit(
    "scripts/build-desktop-mac.sh",
    `#!/usr/bin/env bash
set -eu
out=""
while [ $# -gt 0 ]; do
  case $1 in --out) out=$2; shift ;; esac
  shift
done
v=$(cat desktop-version)
for ext in zip zip.blockmap dmg; do
  [ "\${FAKE_OMIT-}" = "$ext" ] && continue
  for arch in \${FAKE_ARCHES:-arm64}; do
    echo "$v" > "$out/r1-code-$v-$arch.$ext"
  done
done
if [ "\${FAKE_OMIT-}" != "latest-mac.yml" ]; then
  printf 'version: %s\\npath: r1-code-%s-arm64.zip\\n' "$v" "$v" > "$out/latest-mac.yml"
fi
`,
  );

  // Omitting any expected artifact (including omitting .zip while keeping .zip.blockmap) fails.
  for (const [omit, expected] of [
    ["latest-mac.yml", "latest-mac.yml"],
    ["zip", "r1-code-*.zip"],
    ["zip.blockmap", "r1-code-*.zip.blockmap"],
    ["dmg", "r1-code-*.dmg"],
  ] as const) {
    f.env.FAKE_OMIT = omit;
    const r = f.run("--desktop", "--rev", rev, "--allow-unsigned");
    expect(r.code).toBe(1);
    expect(r.err).toContain(`the desktop build left no ${expected} in `);
  }
  delete f.env.FAKE_OMIT;

  // Multiple matches for a glob pattern succeed (-print -quit stops on the first).
  f.env.FAKE_ARCHES = "arm64 x64";
  const ok = f.run("--desktop", "--rev", rev, "--allow-unsigned");
  expect(ok.code).toBe(0);
  expect(ok.err).toContain("--allow-unsigned builds are not published");
}, 60_000);
