#!/usr/bin/env bash
# Run repository tests without changing the active user or system configuration.
set -euo pipefail

cd "$(dirname "$0")/.."
suite=${1:-unit}
if [ "$#" -gt 1 ]; then
  printf 'Usage: bash scripts/test.sh [unit|integration|all]\n' >&2
  exit 2
fi

require_commands() {
  local missing=() command
  for command in "$@"; do
    command -v "$command" >/dev/null 2>&1 || missing+=("$command")
  done
  if [ "${#missing[@]}" -gt 0 ]; then
    printf 'Missing test dependencies: %s\n' "${missing[*]}" >&2
    printf 'Use the Nix shell command in docs/guides/testing.md to provide them.\n' >&2
    return 127
  fi
}

unit() {
  bash scripts/lint-doc-paths.sh
  GIT_AUTHOR_NAME="${GIT_AUTHOR_NAME:-test}" \
    GIT_AUTHOR_EMAIL="${GIT_AUTHOR_EMAIL:-test@example.com}" \
    GIT_COMMITTER_NAME="${GIT_COMMITTER_NAME:-test}" \
    GIT_COMMITTER_EMAIL="${GIT_COMMITTER_EMAIL:-test@example.com}" \
    DOTFILES_TEST_NIX=0 WORKSPACE_BIN='' INDEXION_BIN='' R1CODE_DEPLOY_BASH='' \
    bun test tests agents/hooks claude/hooks agents/skills
}

integration() {
  require_commands nix bun git ghq rg jq python3 zsh fzf find awk grep sed
  case "$(uname -s):$(uname -m)" in
  Darwin:arm64 | Linux:x86_64) ;;
  *)
    printf 'Nix integration tests support Apple Silicon macOS and x86_64 Linux only.\n' >&2
    return 2
    ;;
  esac
  local workspace_package indexion_package bash_package
  workspace_package=$(nix build --no-write-lock-file "path:$PWD#workspace" --no-link --print-out-paths)
  indexion_package=$(nix build --no-write-lock-file "path:$PWD#indexion" --no-link --print-out-paths)
  bash_package=$(nix build --no-write-lock-file --inputs-from "path:$PWD" nixpkgs#bashNonInteractive.out --no-link --print-out-paths)
  DOTFILES_TEST_NIX=1 WORKSPACE_BIN="$workspace_package/bin/workspace" \
    INDEXION_BIN="$indexion_package/bin/indexion" \
    R1CODE_DEPLOY_BASH="$bash_package/bin/bash" \
    bun test tests
}

case "$suite" in
unit)
  require_commands bash bun git ghq rg jq python3 zsh fzf find awk grep sed
  unit
  ;;
integration) integration ;;
all)
  require_commands bash bun git ghq rg jq python3 zsh fzf find awk grep sed
  unit
  integration
  ;;
*)
  printf 'Usage: bash scripts/test.sh [unit|integration|all]\n' >&2
  exit 2
  ;;
esac
