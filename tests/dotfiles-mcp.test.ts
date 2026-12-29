import { afterEach, expect, test } from "bun:test";
import { chmodSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { handleRequest, TOOLS } from "../scripts/dotfiles-mcp/index.ts";

const roots: string[] = [];

afterEach(() => {
  for (const root of roots.splice(0)) {
    rmSync(root, { recursive: true, force: true });
  }
});

function git(cwd: string, ...args: string[]) {
  const res = Bun.spawnSync(["git", ...args], {
    cwd,
    env: {
      ...process.env,
      GIT_CONFIG_GLOBAL: "/dev/null",
      GIT_CONFIG_NOSYSTEM: "1",
      GIT_AUTHOR_NAME: "t",
      GIT_AUTHOR_EMAIL: "t@example.com",
      GIT_COMMITTER_NAME: "t",
      GIT_COMMITTER_EMAIL: "t@example.com",
    },
    stdout: "pipe",
    stderr: "pipe",
  });
  if (res.exitCode !== 0) throw new Error(res.stderr.toString());
}

function makeFixture() {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "dotfiles-mcp-test-")));
  roots.push(root);
  const work = join(root, "dotfiles");
  git(root, "init", "--quiet", "--initial-branch=main", work);
  git(
    work,
    "-c",
    "user.name=t",
    "-c",
    "user.email=t@example.com",
    "-c",
    "commit.gpgsign=false",
    "-c",
    "maintenance.auto=false",
    "commit",
    "--quiet",
    "--allow-empty",
    "-m",
    "init",
  );
  git(work, "update-ref", "refs/remotes/origin/main", "HEAD");

  const mockDot = join(root, "mock-dot");
  writeFileSync(
    mockDot,
    `#!/usr/bin/env bash
set -euo pipefail
case "$1" in
  update-diff)
    printf '{"base":"%s","changed_count":0,"changes":[]}\\n' "\${4:-HEAD}"
    ;;
  audit-telemetry)
    printf '{"ok":true,"hosts_blocks":[{"domain":"ingest.t3.codes","blocked":true}],"warnings":[]}\\n'
    ;;
  build)
    echo "built ok for $DOTFILES_DIR"
    ;;
  storage)
    echo "storage ok \${2:-local}"
    ;;
  *)
    echo "unexpected dot subcommand: $*" >&2
    exit 64
    ;;
esac
`,
  );
  chmodSync(mockDot, 0o755);

  return { root, work, mockDot };
}

test("tools/list exposes only safe read-only/build tools and omits dot_apply", () => {
  const names = TOOLS.map((t) => t.name);
  expect(names).toEqual([
    "dot_status",
    "dot_update_diff",
    "dot_audit_telemetry",
    "dot_build",
    "dot_storage",
  ]);
  expect(names).not.toContain("dot_apply");

  const res = handleRequest({ jsonrpc: "2.0", id: 1, method: "tools/list" });
  expect(res?.error).toBeUndefined();
  expect((res?.result as { tools: typeof TOOLS }).tools.length).toBe(5);
});

test("tool handlers execute safely and reject invalid arguments", () => {
  const f = makeFixture();
  const config = { dotBin: f.mockDot, dotfilesDir: f.work };

  // dot_status on clean repo
  const statusRes = handleRequest(
    {
      jsonrpc: "2.0",
      id: 2,
      method: "tools/call",
      params: { name: "dot_status", arguments: {} },
    },
    config,
  );
  const statusPayload = JSON.parse(
    (statusRes?.result as { content: Array<{ text: string }> }).content[0].text,
  );
  expect(statusPayload.branch).toBe("main");
  expect(statusPayload.clean).toBe(true);
  expect(statusPayload.ahead).toBe(0);
  expect(statusPayload.behind).toBe(0);

  // dot_update_diff with custom base
  const diffRes = handleRequest(
    {
      jsonrpc: "2.0",
      id: 3,
      method: "tools/call",
      params: { name: "dot_update_diff", arguments: { base: "origin/main" } },
    },
    config,
  );
  const diffPayload = JSON.parse(
    (diffRes?.result as { content: Array<{ text: string }> }).content[0].text,
  );
  expect(diffPayload.base).toBe("origin/main");

  // dot_update_diff rejects flag injection
  const badBase = handleRequest(
    {
      jsonrpc: "2.0",
      id: 4,
      method: "tools/call",
      params: { name: "dot_update_diff", arguments: { base: "--evil" } },
    },
    config,
  );
  expect((badBase?.result as { isError?: boolean }).isError).toBe(true);

  // dot_audit_telemetry
  const auditRes = handleRequest(
    {
      jsonrpc: "2.0",
      id: 5,
      method: "tools/call",
      params: { name: "dot_audit_telemetry", arguments: {} },
    },
    config,
  );
  const auditPayload = JSON.parse(
    (auditRes?.result as { content: Array<{ text: string }> }).content[0].text,
  );
  expect(auditPayload.ok).toBe(true);

  // dot_build
  const buildRes = handleRequest(
    {
      jsonrpc: "2.0",
      id: 6,
      method: "tools/call",
      params: { name: "dot_build", arguments: {} },
    },
    config,
  );
  expect((buildRes?.result as { content: Array<{ text: string }> }).content[0].text).toContain(
    "built ok",
  );

  // dot_storage rejects flag injection and accepts valid host
  const badHost = handleRequest(
    {
      jsonrpc: "2.0",
      id: 7,
      method: "tools/call",
      params: { name: "dot_storage", arguments: { host: "-oProxyCommand=bad" } },
    },
    config,
  );
  expect((badHost?.result as { isError?: boolean }).isError).toBe(true);

  const storageRes = handleRequest(
    {
      jsonrpc: "2.0",
      id: 8,
      method: "tools/call",
      params: { name: "dot_storage", arguments: { host: "homelab" } },
    },
    config,
  );
  expect((storageRes?.result as { content: Array<{ text: string }> }).content[0].text).toBe(
    "storage ok homelab",
  );

  // Unknown tool (including dot_apply) returns JSON-RPC invalid params error
  const applyRes = handleRequest(
    {
      jsonrpc: "2.0",
      id: 9,
      method: "tools/call",
      params: { name: "dot_apply", arguments: {} },
    },
    config,
  );
  expect(applyRes?.error?.code).toBe(-32602);
});

test("stdio JSON-RPC server handles initialize, notification, tools/list, and tools/call", () => {
  const f = makeFixture();
  const serverPath = resolve("scripts/dotfiles-mcp/index.ts");
  const input =
    [
      JSON.stringify({
        jsonrpc: "2.0",
        id: 1,
        method: "initialize",
        params: { protocolVersion: "2024-11-05" },
      }),
      JSON.stringify({
        jsonrpc: "2.0",
        method: "notifications/initialized",
      }),
      JSON.stringify({
        jsonrpc: "2.0",
        id: 2,
        method: "tools/call",
        params: { name: "dot_audit_telemetry", arguments: {} },
      }),
    ].join("\n") + "\n";

  const proc = Bun.spawnSync(["bun", serverPath], {
    stdin: new TextEncoder().encode(input),
    env: {
      ...process.env,
      DOT_BIN: f.mockDot,
      DOTFILES_DIR: f.work,
    },
    stdout: "pipe",
    stderr: "pipe",
  });

  expect(proc.exitCode, proc.stderr.toString()).toBe(0);
  const lines = proc.stdout
    .toString()
    .trim()
    .split("\n")
    .map((l) => JSON.parse(l));
  expect(lines.length).toBe(2);
  expect(lines[0].id).toBe(1);
  expect(lines[0].result.serverInfo.name).toBe("dotfiles-mcp");
  expect(lines[1].id).toBe(2);
  expect(JSON.parse(lines[1].result.content[0].text).ok).toBe(true);
});
