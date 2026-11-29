import { afterEach, expect, test } from "bun:test";
import { existsSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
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
