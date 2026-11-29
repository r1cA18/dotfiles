# Development Environment

## Nix

- Manage persistent tools through `~/dotfiles/`
- Do not install global packages with npm pip Homebrew Cargo Go or RubyGems
- Prefer `, <cmd>` for temporary CLI use
- Use `nix run` or `nix shell` when comma is not sufficient
- Use Bun for JavaScript and TypeScript unless the project requires another runtime

## Repository Instructions

- Read project-local `AGENTS.md` and `CLAUDE.md` files before editing
- Read required architecture documents before changing a repository
- Treat project-local instructions as higher priority than these global rules

## Builds And Tests

- Build and test in the repository or worktree being changed; do not copy a project into a scratchpad or temporary directory to build it
- Do not point `CARGO_TARGET_DIR` or `--target-dir` at a new directory per task
- Narrow builds and tests to the affected package or test when practical
- Run one heavy build test or simulation at a time; do not start several in the background at once
- Wrap commands that may hang such as tests simulations and servers with `timeout`
- Stop background processes you started before finishing the task and close browser sessions with `agent-browser close`
- Check that Apple platform code compiles with `-destination 'generic/platform=iOS Simulator'` which needs no booted simulator
- Boot a simulator only for tests or UI checks; reuse an existing device instead of creating one and pass its id in `-destination`
- Keep at most one simulator booted per task and pass `-parallel-testing-enabled NO` so tests do not clone more
- Shut down simulators you booted with `xcrun simctl shutdown <udid>` before finishing; do not delete devices
