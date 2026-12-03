---
name: r1hn-workers
description: >-
  Inspect device load and capabilities across all r1hn workers, offload heavy
  builds, tests, compiles or tool-specific commands to another worker without
  spawning a second AI session, or hand off full coding sessions and git
  workspaces bidirectionally between local and cloud workers. Works equally
  across every group.
  Triggers: "run it on the server", "move this to the other machine",
  "dispatch to the worker", "bring it back", "which worker is free",
  "offload build", "check worker load".
  日本語トリガー:「サーバーで回して」「向こうのマシンに移して」「ワーカーに投げて」「戻して」「どのマシンが空いてる」「重いビルドを逃がして」「負荷を確認して」
---

# r1hn workers

Each of the owner's machines runs `r1hnd` (a worker) with its own accounts and
local clones. Every group is equal across workers: work moves inside its own
group, never across groups. Multi-repo workspaces (`repos.json` / `ghq`) and
single git repositories travel with uncommitted changes via `git bundle`
without pushing to remotes.

## Preferred MCP Tools (`r1app`)

When `r1app` MCP tools are available in the session, prefer them over raw CLI:

1. `worker_fleet` (`cwd?`, `need_tools?`):
   - Inspect live load, `pressure` (`idle` | `busy` | `saturated`), available
     memory (macOS and Linux), disk free, OS/arch, detected toolchains, tags,
     and `warm_repos` across all online workers
   - Pass `cwd` and/or `need_tools` (e.g. `["cargo"]`, `["docker"]`,
     `["xcodebuild"]`) to receive an automatic `recommendation` with score and
     reason
2. `worker_exec` (`command`, `cwd?`, `worker?`, `need_tools?`, `collect_patch?`, `apply_patch?`, `artifacts?`):
   - Offload a single build, test, compile, or heavy-package command without
     spawning a second AI session
   - Pass `worker: "auto"` to select the best worker by pressure, required
     tools, and warm repo cache
   - Carries uncommitted git changes into an isolated ephemeral worktree on the
     target worker (never dirties the target's main checkout) and runs under
     `[worker.limits]`
   - Set `apply_patch: true` if the command generates code edits to apply back
     locally, or `artifacts: [...]` to bring back built files
3. `worker_handoff` (`session_id`, `to`, `from?`, `model?`, `prompt?`):
   - Move a full session and its git workspace (including `repos.json` / `ghq`
     sub-repos) bidirectionally between local and cloud workers, optionally
     switching `model` and sending a continuation `prompt`
4. `worker_collect` (`session_id`, `worker?`, `back?`):
   - Read a remote session's status/answer, or pull it and its workspace back
     with `back: true`
5. `ecosystem_metrics` (`since?`):
   - Check aggregated offload timings (`sync_ms` vs `exec_ms`), error rates,
     re-clone frequency, handoff stats, warm-pool hit rate, and regression
     warnings

## Autonomous Offload Policy

- Before running heavy builds, full test suites, or commands requiring heavy
  packages not installed locally, call `worker_fleet` when local load feels
  high or dependencies are missing
- Prefer `worker_exec(worker="auto")` when local `pressure` is `busy` or
  `saturated`, when a remote worker already has `warm_repos` for this repo, or
  when the required tool (such as `docker` or Linux toolchains) lives on a peer
- Keep OS-bound tasks (such as `xcodebuild` or iOS Simulator/device installs)
  on a worker with `macos` / `xcodebuild` capability
- Avoid offloading tiny sub-second commands when local is `idle` (check
  `ecosystem_metrics` if `sync_overhead_high` appears)
- Always report briefly which worker ran the task and why

## Rules

- Every group is equal: work moves between workers inside its own group, never
  across groups. Only respect `[worker] stay_groups` if a worker explicitly
  configures it
- Never move a session another agent is actively using; move only idle
  sessions
- Do not edit `config.toml`, tokens, or another worker's checkout by hand
- Never print tokens; r1hn keeps them in its state directory
- Commit work on a branch; do not push unless the owner asks

## Slash Commands & CLI Fallback

In `r1 code` (ACP), the owner can invoke:

- `/workers` — show live fleet pressure, OS/arch, tools, and warm repos
- `/move <worker> [model]` — hand off the current session bidirectionally
- `/offload <worker|auto> <command>` — offload one command immediately

CLI equivalents when MCP tools are unavailable:

```bash
r1hn worker list
r1hn worker status [NAME]
r1hn exec --to auto --need cargo "cargo test --workspace"
r1hn dispatch --to NAME --wait "<task>"
r1hn session move ID --to NAME
r1hn session collect ID --back
r1hn telemetry --since 7d
```

## Failure Handling

| Message | What to do |
| --- | --- |
| `stay on the worker` / `stay_groups` | Group explicitly pinned in `[worker] stay_groups`: run it there or ask the owner if it should be unpinned |
| `[[dir]] rule` | The directory belongs to another group on the worker: stop and tell the owner |
| `no usable ... account in group` | The worker has no logged-in account for that provider in this group: try another `--model` or ask the owner to run `r1hn account login --group <group>` there |
| `does not exist on worker` (group) | Ask the owner to run `r1hn group sync --from NAME` |
| clone or fetch failed, timed out | The worker cannot reach the remote non-interactively; report to the owner |
| `turn is running` | Wait (`r1hn session watch`) and retry |
| peer offline, 502 | Run the work locally |
