#!/usr/bin/env bun
/**
 * Lightweight read-only / safe MCP server wrapping `dot` for AI agents.
 *
 * Exposes:
 *   - dot_status
 *   - dot_update_diff
 *   - dot_audit_telemetry
 *   - dot_build
 *   - dot_storage
 *
 * Explicitly does NOT expose `dot apply` or other mutating activation commands.
 */

import { homedir } from "node:os";
import { join } from "node:path";

const SERVER_INFO = {
  name: "dotfiles-mcp",
  version: "0.1.0",
};

const DEFAULT_PROTOCOL_VERSION = "2024-11-05";

export interface JsonRpcRequest {
  jsonrpc?: string;
  id?: string | number | null;
  method: string;
  params?: Record<string, unknown>;
}

export interface JsonRpcResponse {
  jsonrpc: "2.0";
  id: string | number | null;
  result?: unknown;
  error?: {
    code: number;
    message: string;
    data?: unknown;
  };
}

export interface ToolResult {
  content: Array<{ type: "text"; text: string }>;
  isError?: boolean;
}

export interface ServerConfig {
  dotBin: string;
  dotfilesDir: string;
}

export const TOOLS = [
  {
    name: "dot_status",
    description:
      "Inspect git status, current branch, and ahead/behind counts relative to origin/main in the dotfiles checkout.",
    inputSchema: {
      type: "object",
      properties: {
        fetch: {
          type: "boolean",
          description:
            "Fetch origin/main before computing ahead/behind counts (default: false).",
        },
      },
      additionalProperties: false,
    },
  },
  {
    name: "dot_update_diff",
    description:
      "Compare flake.lock changes against HEAD (or a specified base ref) and return changed inputs with GitHub compare URLs.",
    inputSchema: {
      type: "object",
      properties: {
        base: {
          type: "string",
          description: "Git ref to compare flake.lock against (default: HEAD).",
        },
      },
      additionalProperties: false,
    },
  },
  {
    name: "dot_audit_telemetry",
    description:
      "Run telemetry guardrails audit (/etc/hosts blocks, T3 Code telemetry config, active telemetry connections).",
    inputSchema: {
      type: "object",
      properties: {},
      additionalProperties: false,
    },
  },
  {
    name: "dot_build",
    description:
      "Build this host's Nix/Home Manager configuration without activating it (verification only; activation remains human-gated via dot apply).",
    inputSchema: {
      type: "object",
      properties: {},
      additionalProperties: false,
    },
  },
  {
    name: "dot_storage",
    description:
      "Report disk usage of the main storage consumers on this host or a named SSH host.",
    inputSchema: {
      type: "object",
      properties: {
        host: {
          type: "string",
          description: "Optional SSH host name to query remotely.",
        },
      },
      additionalProperties: false,
    },
  },
] as const;

export function getConfig(
  env: Record<string, string | undefined> = process.env,
): ServerConfig {
  return {
    dotBin: env.DOT_BIN || "dot",
    dotfilesDir: env.DOTFILES_DIR || join(homedir(), "dotfiles"),
  };
}

function runCommand(
  cmd: string[],
  opts: { cwd?: string; env?: Record<string, string | undefined> } = {},
) {
  const proc = Bun.spawnSync(cmd, {
    cwd: opts.cwd,
    env: opts.env ?? process.env,
    stdout: "pipe",
    stderr: "pipe",
  });
  return {
    exitCode: proc.exitCode,
    stdout: proc.stdout.toString(),
    stderr: proc.stderr.toString(),
  };
}

function validateSafeRef(ref: string): string | null {
  if (!ref || ref.startsWith("-") || !/^[A-Za-z0-9._/@~^-]+$/.test(ref)) {
    return "Invalid git ref: must match [A-Za-z0-9._/@~^-]+ and not start with '-'";
  }
  return null;
}

function validateSafeHost(host: string): string | null {
  if (!host || host.startsWith("-") || !/^[A-Za-z0-9._-]+$/.test(host)) {
    return "Invalid host: must match [A-Za-z0-9._-]+ and not start with '-'";
  }
  return null;
}

function textResult(text: string, isError = false): ToolResult {
  return {
    content: [{ type: "text", text }],
    ...(isError ? { isError: true } : {}),
  };
}

function handleDotStatus(
  args: Record<string, unknown>,
  config: ServerConfig,
): ToolResult {
  const dir = config.dotfilesDir;
  const gitEnv = {
    ...process.env,
    GIT_TERMINAL_PROMPT: "0",
  };

  const check = runCommand(["git", "-C", dir, "rev-parse", "--git-dir"], {
    env: gitEnv,
  });
  if (check.exitCode !== 0) {
    return textResult(
      `Not a git repository: ${dir}\n${check.stderr.trim()}`,
      true,
    );
  }

  let fetchError: string | null = null;
  if (args.fetch === true) {
    const fetched = runCommand(
      ["git", "-C", dir, "fetch", "--quiet", "origin", "main"],
      { env: gitEnv },
    );
    if (fetched.exitCode !== 0) {
      fetchError = fetched.stderr.trim() || "git fetch origin main failed";
    }
  }

  const branchRes = runCommand(
    ["git", "-C", dir, "rev-parse", "--abbrev-ref", "HEAD"],
    { env: gitEnv },
  );
  const headRes = runCommand(
    ["git", "-C", dir, "rev-parse", "--short", "HEAD"],
    { env: gitEnv },
  );
  const porcelainRes = runCommand(
    ["git", "-C", dir, "status", "--porcelain=v1"],
    { env: gitEnv },
  );

  const dirtyFiles = porcelainRes.stdout
    .split("\n")
    .filter((line) => line.length > 0);

  let ahead: number | null = null;
  let behind: number | null = null;
  let upstreamRef: string | null = null;

  const verifyOrigin = runCommand(
    ["git", "-C", dir, "rev-parse", "--verify", "--quiet", "origin/main"],
    { env: gitEnv },
  );
  if (verifyOrigin.exitCode === 0) {
    upstreamRef = "origin/main";
    const counts = runCommand(
      [
        "git",
        "-C",
        dir,
        "rev-list",
        "--left-right",
        "--count",
        "origin/main...HEAD",
      ],
      { env: gitEnv },
    );
    if (counts.exitCode === 0) {
      const parts = counts.stdout.trim().split(/\s+/);
      if (parts.length === 2) {
        behind = Number.parseInt(parts[0], 10);
        ahead = Number.parseInt(parts[1], 10);
      }
    }
  }

  const payload = {
    dotfiles_dir: dir,
    branch: branchRes.stdout.trim() || "HEAD",
    head: headRes.stdout.trim() || null,
    clean: dirtyFiles.length === 0,
    dirty_count: dirtyFiles.length,
    dirty_files: dirtyFiles,
    upstream_ref: upstreamRef,
    ahead,
    behind,
    ...(fetchError ? { fetch_warning: fetchError } : {}),
  };

  return textResult(JSON.stringify(payload, null, 2));
}

export function runTool(
  name: string,
  args: Record<string, unknown> = {},
  config: ServerConfig = getConfig(),
): ToolResult {
  const env = {
    ...process.env,
    DOTFILES_DIR: config.dotfilesDir,
  };

  switch (name) {
    case "dot_status":
      return handleDotStatus(args, config);

    case "dot_update_diff": {
      const cmd = [config.dotBin, "update-diff", "--json"];
      if (args.base !== undefined) {
        if (typeof args.base !== "string") {
          return textResult("Argument 'base' must be a string", true);
        }
        const err = validateSafeRef(args.base);
        if (err) return textResult(err, true);
        cmd.push("--base", args.base);
      }
      const res = runCommand(cmd, { env });
      if (res.exitCode !== 0) {
        return textResult(
          res.stderr.trim() ||
            res.stdout.trim() ||
            `dot update-diff exited with ${res.exitCode}`,
          true,
        );
      }
      return textResult(res.stdout.trim());
    }

    case "dot_audit_telemetry": {
      const res = runCommand([config.dotBin, "audit-telemetry", "--json"], {
        env,
      });
      const out = res.stdout.trim();
      if (out) {
        try {
          JSON.parse(out);
          return textResult(out, false);
        } catch {
          // Fall through to error handling below if stdout is not valid JSON.
        }
      }
      return textResult(
        res.stderr.trim() ||
          out ||
          `dot audit-telemetry exited with ${res.exitCode}`,
        true,
      );
    }

    case "dot_build": {
      const res = runCommand([config.dotBin, "build"], { env });
      const combined = [res.stdout.trim(), res.stderr.trim()]
        .filter(Boolean)
        .join("\n");
      if (res.exitCode !== 0) {
        return textResult(
          combined || `dot build exited with ${res.exitCode}`,
          true,
        );
      }
      return textResult(combined || "dot build succeeded");
    }

    case "dot_storage": {
      const cmd = [config.dotBin, "storage"];
      if (args.host !== undefined) {
        if (typeof args.host !== "string") {
          return textResult("Argument 'host' must be a string", true);
        }
        const err = validateSafeHost(args.host);
        if (err) return textResult(err, true);
        cmd.push(args.host);
      }
      const res = runCommand(cmd, { env });
      const combined = [res.stdout.trim(), res.stderr.trim()]
        .filter(Boolean)
        .join("\n");
      if (res.exitCode !== 0) {
        return textResult(
          combined || `dot storage exited with ${res.exitCode}`,
          true,
        );
      }
      return textResult(combined || "(no output)");
    }

    default:
      return textResult(`Unknown tool: ${name}`, true);
  }
}

export function handleRequest(
  req: JsonRpcRequest,
  config: ServerConfig = getConfig(),
): JsonRpcResponse | null {
  const id = req.id ?? null;

  // Notifications have no id and expect no response.
  if (req.method.startsWith("notifications/")) {
    return null;
  }

  switch (req.method) {
    case "initialize": {
      const requested =
        typeof req.params?.protocolVersion === "string"
          ? req.params.protocolVersion
          : DEFAULT_PROTOCOL_VERSION;
      return {
        jsonrpc: "2.0",
        id,
        result: {
          protocolVersion: requested,
          capabilities: {
            tools: {},
          },
          serverInfo: SERVER_INFO,
        },
      };
    }

    case "ping":
      return { jsonrpc: "2.0", id, result: {} };

    case "tools/list":
      return {
        jsonrpc: "2.0",
        id,
        result: {
          tools: TOOLS,
        },
      };

    case "tools/call": {
      const toolName = req.params?.name;
      const toolArgs = req.params?.arguments;
      if (typeof toolName !== "string") {
        return {
          jsonrpc: "2.0",
          id,
          error: {
            code: -32602,
            message: "Invalid params: 'name' must be a string",
          },
        };
      }
      if (
        toolArgs !== undefined &&
        (typeof toolArgs !== "object" ||
          toolArgs === null ||
          Array.isArray(toolArgs))
      ) {
        return {
          jsonrpc: "2.0",
          id,
          error: {
            code: -32602,
            message: "Invalid params: 'arguments' must be an object",
          },
        };
      }
      const known = TOOLS.some((t) => t.name === toolName);
      if (!known) {
        return {
          jsonrpc: "2.0",
          id,
          error: {
            code: -32602,
            message: `Unknown tool: ${toolName}`,
          },
        };
      }
      const result = runTool(
        toolName,
        (toolArgs as Record<string, unknown>) ?? {},
        config,
      );
      return {
        jsonrpc: "2.0",
        id,
        result,
      };
    }

    default:
      return {
        jsonrpc: "2.0",
        id,
        error: {
          code: -32601,
          message: `Method not found: ${req.method}`,
        },
      };
  }
}

async function serveStdio() {
  const config = getConfig();
  const decoder = new TextDecoder();
  let buffer = "";

  for await (const chunk of Bun.stdin.stream()) {
    buffer += decoder.decode(chunk, { stream: true });
    let newlineIndex = buffer.indexOf("\n");
    while (newlineIndex !== -1) {
      const line = buffer.slice(0, newlineIndex).trim();
      buffer = buffer.slice(newlineIndex + 1);
      if (line.length > 0) {
        try {
          const parsed = JSON.parse(line) as JsonRpcRequest;
          const response = handleRequest(parsed, config);
          if (response !== null) {
            process.stdout.write(`${JSON.stringify(response)}\n`);
          }
        } catch (err) {
          const response: JsonRpcResponse = {
            jsonrpc: "2.0",
            id: null,
            error: {
              code: -32700,
              message: `Parse error: ${err instanceof Error ? err.message : String(err)}`,
            },
          };
          process.stdout.write(`${JSON.stringify(response)}\n`);
        }
      }
      newlineIndex = buffer.indexOf("\n");
    }
  }
}

if (import.meta.main) {
  serveStdio().catch((err) => {
    console.error("dotfiles-mcp fatal error:", err);
    process.exit(1);
  });
}
