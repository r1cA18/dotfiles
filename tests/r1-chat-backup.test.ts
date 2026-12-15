import { afterEach, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, rmSync, statSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const backupScript = resolve("nix/home-manager/programs/r1-chat-backup.sh");
const pullScript = resolve("nix/home-manager/programs/r1-chat-backup-pull.sh");
const roots: string[] = [];

afterEach(() => {
  for (const root of roots.splice(0)) rmSync(root, { recursive: true, force: true });
});

function makeBin(dir: string, name: string, content: string) {
  const path = join(dir, name);
  writeFileSync(path, `#!/usr/bin/env bash\nset -euo pipefail\n${content}\n`);
  chmodSync(path, 0o755);
  return path;
}

test("r1-chat-backup stages on disk (not /dev/shm) and keeps configured retention", () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "r1-chat-backup-test-")));
  roots.push(root);
  const home = join(root, "home");
  const bin = join(root, "bin");
  const deploy = join(root, "deploy");
  const customTmp = join(root, "staging");
  mkdirSync(join(home, ".config/r1-chat"), { recursive: true });
  mkdirSync(bin, { recursive: true });
  mkdirSync(join(deploy, "data/postgres"), { recursive: true });
  mkdirSync(join(deploy, "data/media"), { recursive: true });
  mkdirSync(join(deploy, "backups"), { recursive: true });
  mkdirSync(customTmp, { recursive: true });
  chmodSync(customTmp, 0o755);
  writeFileSync(join(deploy, "data/media/sample.txt"), "hello\n");
  writeFileSync(join(deploy, "data/postgres/skip.dat"), "db-live\n");
  writeFileSync(join(home, ".config/r1-chat/backup-recipient"), "age1fixturepublickey\n");

  // Seed 4 old archives; with R1CHAT_BACKUP_KEEP=3, 2 old archives should be pruned after adding 1 new.
  for (const ts of ["20261201T040000Z", "20261202T040000Z", "20261203T040000Z", "20261204T040000Z"]) {
    writeFileSync(join(deploy, "backups", `${ts}.tar.age`), "old");
  }

  writeFileSync(
    join(home, ".config/r1-chat/backup.env"),
    `R1CHAT_BACKUP_DEPLOY=${JSON.stringify(deploy)}\nR1CHAT_BACKUP_KEEP=3\nR1CHAT_BACKUP_TMPDIR=${JSON.stringify(customTmp)}\n`,
  );

  // Mock docker and age.
  makeBin(
    bin,
    "docker",
    `if [ "$1" = compose ] && [ "$2" = exec ] && [ "$5" = psql ]; then
       printf 'synapse\\nmautrix_discord\\n'
     elif [ "$1" = compose ] && [ "$2" = exec ] && [ "$5" = pg_dump ]; then
       printf 'DUMP:%s\\n' "$8"
     else
       exit 1
     fi`,
  );
  // age mock copies stdin directly to -o <out> so tar output is inspectable.
  makeBin(
    bin,
    "age",
    `out=""
     while [ "$#" -gt 0 ]; do
       if [ "$1" = -o ]; then out="$2"; shift 2; else shift; fi
     done
     cat > "$out"`,
  );

  const result = Bun.spawnSync(["bash", backupScript], {
    env: { ...process.env, HOME: home, PATH: `${bin}:${process.env.PATH}` },
    stdout: "pipe",
    stderr: "pipe",
  });
  expect(result.exitCode, result.stderr.toString()).toBe(0);
  const outRel = result.stdout.toString().trim();
  expect(outRel.startsWith("backups/")).toBe(true);
  expect(existsSync(join(deploy, outRel))).toBe(true);
  // Staging directory must have been created on disk and cleaned up completely,
  // without altering the permissions of R1CHAT_BACKUP_TMPDIR itself (e.g. /tmp).
  expect(readdirSync(customTmp)).toEqual([]);
  expect(statSync(customTmp).mode & 0o777).toBe(0o755);
  // Exactly 3 encrypted archives remain.
  const remaining = readdirSync(join(deploy, "backups")).filter((f) => f.endsWith(".tar.age")).sort();
  expect(remaining).toHaveLength(3);
  expect(remaining).not.toContain("20261201T040000Z.tar.age");
  expect(remaining).not.toContain("20261202T040000Z.tar.age");
});

test("r1-chat-backup fails closed when no databases are returned and preserves existing backups", () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "r1-chat-empty-db-test-")));
  roots.push(root);
  const home = join(root, "home");
  const bin = join(root, "bin");
  const deploy = join(root, "deploy");
  mkdirSync(join(home, ".config/r1-chat"), { recursive: true });
  mkdirSync(bin, { recursive: true });
  mkdirSync(join(deploy, "data"), { recursive: true });
  mkdirSync(join(deploy, "backups"), { recursive: true });
  writeFileSync(join(home, ".config/r1-chat/backup-recipient"), "age1fixturepublickey\n");
  writeFileSync(join(deploy, "backups/20261201T040000Z.tar.age"), "valid-backup");
  writeFileSync(
    join(home, ".config/r1-chat/backup.env"),
    `R1CHAT_BACKUP_DEPLOY=${JSON.stringify(deploy)}\nR1CHAT_BACKUP_KEEP=1\n`,
  );
  makeBin(bin, "docker", `printf ''`);
  makeBin(bin, "age", `cat >/dev/null`);

  const result = Bun.spawnSync(["bash", backupScript], {
    env: { ...process.env, HOME: home, PATH: `${bin}:${process.env.PATH}` },
    stdout: "pipe",
    stderr: "pipe",
  });
  expect(result.exitCode).toBe(1);
  expect(result.stderr.toString()).toContain("no synapse or mautrix databases found");
  expect(readdirSync(join(deploy, "backups")).filter((f) => f.endsWith(".tar.age"))).toEqual([
    "20261201T040000Z.tar.age",
  ]);
});

test("r1-chat-backup-pull uses dedicated unattended SSH key, pulls only local window, and skips fresh remote backup", () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "r1-chat-pull-test-")));
  roots.push(root);
  const home = join(root, "home");
  const bin = join(root, "bin");
  const remoteDeploy = join(root, "remote-deploy");
  const remoteBackups = join(remoteDeploy, "backups");
  const dest = join(home, "Backups/r1-chat");
  mkdirSync(join(home, ".config/r1-chat"), { recursive: true });
  mkdirSync(bin, { recursive: true });
  mkdirSync(remoteBackups, { recursive: true });

  // Create a real tar archive as fixture backup content (mock age passes bytes through).
  const payloadDir = join(root, "payload");
  mkdirSync(payloadDir, { recursive: true });
  writeFileSync(join(payloadDir, "synapse.dump"), "fixture");
  const tarBuf = Bun.spawnSync(["tar", "-C", payloadDir, "-cf", "-", "synapse.dump"], { stdout: "pipe" }).stdout;

  // Seed 6 archives on remote; default local window is 3.
  const names = [
    "20261201T040000Z.tar.age",
    "20261202T040000Z.tar.age",
    "20261203T040000Z.tar.age",
    "20261204T040000Z.tar.age",
    "20261205T040000Z.tar.age",
    "20261206T040000Z.tar.age",
  ];
  for (const name of names) {
    writeFileSync(join(remoteBackups, name), tarBuf);
  }

  // Provision local age key and dedicated unattended SSH key at default path.
  writeFileSync(join(home, ".config/r1-chat/backup-key"), "AGE-SECRET-KEY-FIXTURE\n");
  const sshKey = join(home, ".config/r1-chat/backup-ssh-key");
  writeFileSync(sshKey, "SSH-FIXTURE-KEY\n");
  chmodSync(sshKey, 0o600);

  writeFileSync(
    join(home, ".config/r1-chat/backup-pull.env"),
    `R1CHAT_BACKUP_HOST=homelab\nR1CHAT_BACKUP_DEPLOY=${JSON.stringify(remoteDeploy)}\n`,
  );

  const sshLog = join(root, "ssh.log");
  const rsyncLog = join(root, "rsync.log");

  // Mock ssh: records env/args and executes the remote shell command locally.
  makeBin(
    bin,
    "ssh",
    `printf 'SOCK=%s ARGS=%s\\n' "\${SSH_AUTH_SOCK-UNSET}" "$*" >> ${JSON.stringify(sshLog)}
     while [ "$#" -gt 0 ]; do
       case "$1" in
         -o|-i) shift 2 ;;
         --) shift; break ;;
         *) break ;;
       esac
     done
     shift # host
     bash -c "$1"`,
  );

  // Mock rsync: parses --files-from and copies only requested files from remoteBackups to dest.
  makeBin(
    bin,
    "rsync",
    `files_from=""
     rsh=""
     while [ "$#" -gt 0 ]; do
       case "$1" in
         --files-from=*) files_from="\${1#--files-from=}"; shift ;;
         -e) rsh="$2"; shift 2 ;;
         -*) shift ;;
         *) break ;;
       esac
     done
     src="$1"; dst="$2"
     src_dir="\${src#*:}"
     printf 'RSH=%s FILES=%s\\n' "$rsh" "$(tr '\\n' ',' < "$files_from")" >> ${JSON.stringify(rsyncLog)}
     while IFS= read -r f; do
       [ -n "$f" ] && cp "$src_dir/$f" "$dst/$f"
     done < "$files_from"`,
  );

  makeBin(
    bin,
    "age",
    `# age -d -i <key> <file>
     cat "$4"`,
  );

  // Run with a simulated locked desktop SSH_AUTH_SOCK; unattended key must unset it.
  const freshRun = Bun.spawnSync(["bash", pullScript], {
    env: {
      ...process.env,
      HOME: home,
      SSH_AUTH_SOCK: "/tmp/locked-1password-agent.sock",
      PATH: `${bin}:${process.env.PATH}`,
    },
    stdout: "pipe",
    stderr: "pipe",
  });
  expect(freshRun.exitCode, freshRun.stderr.toString()).toBe(0);
  expect(freshRun.stdout.toString()).toContain("decrypts (1 entries)");

  const sshCalls = readFileSync(sshLog, "utf8");
  expect(sshCalls).toContain("SOCK=UNSET");
  expect(sshCalls).toContain("IdentityAgent=none");
  expect(sshCalls).toContain("IdentitiesOnly=yes");
  expect(sshCalls).toContain(`-i ${sshKey}`);
  // Because the newest remote archive is fresh, auto mode must NOT trigger a duplicate remote backup.
  expect(sshCalls).not.toContain("r1-chat-backup");
  expect(sshCalls).not.toContain("bin/backup");

  // Only the newest 3 archives must have been pulled locally.
  const localFiles = readdirSync(dest).filter((f) => f.endsWith(".tar.age")).sort();
  expect(localFiles).toEqual([
    "20261204T040000Z.tar.age",
    "20261205T040000Z.tar.age",
    "20261206T040000Z.tar.age",
  ]);
  const rsyncCalls = readFileSync(rsyncLog, "utf8");
  expect(rsyncCalls).not.toContain("20261201T040000Z.tar.age");

  // Now age the newest remote archive >24h and verify auto mode triggers remote backup with KEEP=30.
  const staleTime = new Date(Date.now() - 25 * 3600 * 1000);
  for (const name of names) {
    utimesSync(join(remoteBackups, name), staleTime, staleTime);
  }
  const remoteBackupLog = join(root, "remote-backup.log");
  makeBin(
    bin,
    "r1-chat-backup",
    `printf 'KEEP=%s TMPDIR=%s DEPLOY=%s\\n' "$R1CHAT_BACKUP_KEEP" "$R1CHAT_BACKUP_TMPDIR" "$R1CHAT_BACKUP_DEPLOY" >> ${JSON.stringify(remoteBackupLog)}
     cp ${JSON.stringify(join(remoteBackups, names[0]))} "$R1CHAT_BACKUP_DEPLOY/backups/20261207T040000Z.tar.age"`,
  );

  const staleRun = Bun.spawnSync(["bash", pullScript], {
    env: {
      ...process.env,
      HOME: home,
      SSH_AUTH_SOCK: "/tmp/locked-1password-agent.sock",
      PATH: `${bin}:${process.env.PATH}`,
    },
    stdout: "pipe",
    stderr: "pipe",
  });
  expect(staleRun.exitCode, staleRun.stderr.toString()).toBe(0);
  expect(readFileSync(remoteBackupLog, "utf8")).toContain(`KEEP=30 TMPDIR=${remoteBackups} DEPLOY=${remoteDeploy}`);
  // Oldest local archive (20261204) must be pruned so only 3 remain locally.
  expect(readdirSync(dest).filter((f) => f.endsWith(".tar.age")).sort()).toEqual([
    "20261205T040000Z.tar.age",
    "20261206T040000Z.tar.age",
    "20261207T040000Z.tar.age",
  ]);
});
