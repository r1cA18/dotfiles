# dotfiles-mcp

Zero-dependency Bun/TypeScript MCP server (stdio JSON-RPC 2.0) that exposes read-only and verification-only `dot` operations to AI agents.

## Tools

| Tool                  | Underlying command / action                      | Notes                                                 |
| --------------------- | ------------------------------------------------ | ----------------------------------------------------- |
| `dot_status`          | `git status`, branch, ahead/behind `origin/main` | Pass `fetch: true` to fetch `origin/main` first       |
| `dot_update_diff`     | `dot update-diff --json [--base <ref>]`          | Lists changed `flake.lock` inputs with compare URLs   |
| `dot_audit_telemetry` | `dot audit-telemetry --json`                     | Audits `/etc/hosts`, T3 Code config, and active conns |
| `dot_build`           | `dot build`                                      | Verifies Nix/Home Manager build without activating    |
| `dot_storage`         | `dot storage [host]`                             | Reports disk usage of main storage consumers          |

`dot apply`, `dot rollback`, `dot clean`, and `dot server apply` are intentionally omitted so system activation remains human-gated.

## Wiring

Declared as a `catalog`-tier MCP server (`dotfiles`) in `agents/capabilities/catalog.nix`:

```bash
r1hn capability enable dotfiles --project ~/dotfiles
```

Or run directly over stdio for debugging:

```bash
bun scripts/dotfiles-mcp/index.ts
```

Environment variables:

- `DOTFILES_DIR`: path to the dotfiles checkout (default: `~/dotfiles`)
- `DOT_BIN`: path or name of the `dot` executable (default: `dot`)
