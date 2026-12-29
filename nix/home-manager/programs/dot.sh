# shellcheck shell=bash disable=SC2154 # dot_kind and dot_target come from dot.nix
# dot: single entry point for dotfiles operations.
# dot.nix prepends dot_kind (darwin or home) and dot_target (the nix-darwin
# host name or the Home Manager configuration name) before this text.

flake="${DOTFILES_DIR:-$HOME/dotfiles}"

usage() {
  cat <<'EOF'
Usage: dot <command> [args]

  apply [--force]   Build and activate this host's configuration; refused
                    when the checkout is behind origin/main unless --force
  build             Build this host's configuration without activating it
  rollback          Switch back to the previous generation (macOS only)
  generations       List generations
  update [stage]... Update flake inputs, native tools and Homebrew
  update-diff       Compare flake.lock changes against HEAD (or --base <ref>)
  audit-telemetry   Check telemetry guardrails (/etc/hosts, T3 Code, active connections)
  search <query>    Search nixpkgs
  clean             Delete old generations and unused store paths
  storage [host]    Show disk usage of the main storage consumers
  worktrees         List stale linked Git worktrees (--days N, --remove)
  fmt               Format the dotfiles repository
  server <action>   Run a homelab server workflow (Linux only)
  help              Show this list

Run "dot update help" to list the update stages.
EOF
}

brew_bin() {
  if command -v brew >/dev/null 2>&1; then
    brew "$@"
  else
    /opt/homebrew/bin/brew "$@"
  fi
}

update_stages() {
  echo flake github-apps claude-code codex antigravity
  if [ "$dot_kind" = darwin ]; then
    echo brew
  fi
}

# r1hn is pinned to a commit of a private repository. Leaving it out keeps the
# stage working on hosts that cannot fetch it; bump its rev in flake.nix instead.
update_flake() {
  local -a inputs
  mapfile -t inputs < <(jq -r '.nodes.root.inputs | keys[] | select(. != "r1hn")' "$flake/flake.lock")
  nix flake update --flake "$flake" "${inputs[@]}"
}

run_update_stage() {
  case "$1" in
  flake) update_flake ;;
  brew) brew_bin update && brew_bin upgrade && brew_bin cleanup --prune=14 -s ;;
  *) "dot-update-$1" ;;
  esac
}

cmd_update() {
  local all stage known status=0
  local -a stages=() results=()
  all=$(update_stages | tr '\n' ' ')

  if [ "${1-}" = help ]; then
    echo "Usage: dot update [stage]..."
    echo "Stages (all run in this order when none is given): $all"
    return 0
  fi

  if [ "$#" -eq 0 ]; then
    read -r -a stages <<<"$all"
  else
    for stage in "$@"; do
      known=0
      for candidate in $all; do
        if [ "$stage" = "$candidate" ]; then
          known=1
        fi
      done
      if [ "$known" = 0 ]; then
        echo "dot update: unknown stage: $stage (available: $all)" >&2
        return 64
      fi
      stages+=("$stage")
    done
  fi

  # A failed stage is recorded and the remaining stages still run.
  for stage in "${stages[@]}"; do
    printf '\n==> dot update: %s\n' "$stage"
    if run_update_stage "$stage"; then
      results+=("ok      $stage")
    else
      results+=("FAILED  $stage")
      status=1
    fi
  done

  printf '\n==> dot update: summary\n'
  printf '  %s\n' "${results[@]}"
  if [ "$status" = 0 ]; then
    echo "Review 'git diff' in $flake, then run: dot apply"
  fi
  return "$status"
}

cmd_update_diff() {
  local json=0 base="HEAD"
  while [ "$#" -gt 0 ]; do
    case "$1" in
    --json) json=1 ;;
    --base)
      if [ "$#" -lt 2 ]; then
        echo "usage: dot update-diff [--json] [--base <ref>]" >&2
        return 64
      fi
      base=$2
      shift
      ;;
    -h | --help)
      echo "usage: dot update-diff [--json] [--base <ref>]"
      return 0
      ;;
    *)
      echo "usage: dot update-diff [--json] [--base <ref>]" >&2
      return 64
      ;;
    esac
    shift
  done

  if [ ! -f "$flake/flake.lock" ]; then
    echo "dot update-diff: missing $flake/flake.lock" >&2
    return 1
  fi
  if ! git -C "$flake" rev-parse --git-dir >/dev/null 2>&1; then
    echo "dot update-diff: $flake is not a Git repository" >&2
    return 1
  fi

  local base_lock
  if ! base_lock=$(git -C "$flake" show "$base:flake.lock" 2>/dev/null); then
    echo "dot update-diff: cannot read flake.lock at $base" >&2
    return 1
  fi

  local diff_json
  diff_json=$(jq -n \
    --arg base "$base" \
    --arg flake "$flake" \
    --argjson old "$base_lock" \
    --slurpfile new_arr "$flake/flake.lock" '
    ($new_arr[0].nodes // {}) as $new_nodes |
    ($old.nodes // {}) as $old_nodes |
    ((($old_nodes | keys) + ($new_nodes | keys)) | unique | map(select(. != "root"))) as $names |
    def gh_compare($type; $owner; $repo; $o; $n):
      if $type == "github" and ($owner != null) and ($repo != null) then
        if ($o != null) and ($n != null) then
          "https://github.com/\($owner)/\($repo)/compare/\($o)...\($n)"
        elif $n != null then
          "https://github.com/\($owner)/\($repo)/commit/\($n)"
        elif $o != null then
          "https://github.com/\($owner)/\($repo)/commit/\($o)"
        else null end
      else null end;
    [
      $names[] as $name |
      ($old_nodes[$name].locked // null) as $o |
      ($new_nodes[$name].locked // null) as $n |
      if ($o == null) and ($n != null) then
        {
          name: $name,
          status: "added",
          type: ($n.type // null),
          owner: ($n.owner // null),
          repo: ($n.repo // null),
          old_rev: null,
          new_rev: ($n.rev // null),
          old_last_modified: null,
          new_last_modified: ($n.lastModified // null),
          compare_url: gh_compare($n.type; $n.owner; $n.repo; null; $n.rev)
        }
      elif ($o != null) and ($n == null) then
        {
          name: $name,
          status: "removed",
          type: ($o.type // null),
          owner: ($o.owner // null),
          repo: ($o.repo // null),
          old_rev: ($o.rev // null),
          new_rev: null,
          old_last_modified: ($o.lastModified // null),
          new_last_modified: null,
          compare_url: gh_compare($o.type; $o.owner; $o.repo; $o.rev; null)
        }
      elif ($o != null) and ($n != null) and (($o.rev != $n.rev) or ($o.narHash != $n.narHash)) then
        {
          name: $name,
          status: "updated",
          type: ($n.type // $o.type // null),
          owner: ($n.owner // $o.owner // null),
          repo: ($n.repo // $o.repo // null),
          old_rev: ($o.rev // null),
          new_rev: ($n.rev // null),
          old_last_modified: ($o.lastModified // null),
          new_last_modified: ($n.lastModified // null),
          compare_url: gh_compare(($n.type // $o.type); ($n.owner // $o.owner); ($n.repo // $o.repo); $o.rev; $n.rev)
        }
      else empty end
    ] as $changes |
    {
      base: $base,
      flake: $flake,
      changed_count: ($changes | length),
      changes: $changes
    }
  ')

  if [ "$json" = 1 ]; then
    printf '%s\n' "$diff_json"
    return 0
  fi

  local count
  count=$(printf '%s\n' "$diff_json" | jq -r '.changed_count')
  if [ "$count" = 0 ]; then
    echo "dot update-diff: no flake.lock changes against $base"
    return 0
  fi

  printf '%s\n' "$diff_json" | jq -r '
    .changes[] |
    if .status == "updated" then
      "updated  \(.name)  \((.old_rev // "none")[0:8]) -> \((.new_rev // "none")[0:8])" +
      (if .compare_url then "  \(.compare_url)" else "" end)
    elif .status == "added" then
      "added    \(.name)  \((.new_rev // "none")[0:8])" +
      (if .compare_url then "  \(.compare_url)" else "" end)
    else
      "removed  \(.name)  \((.old_rev // "none")[0:8])" +
      (if .compare_url then "  \(.compare_url)" else "" end)
    end
  '
}

hosts_blocks_domain() {
  local hosts_file=$1 domain=$2
  [ -r "$hosts_file" ] || return 1
  awk -v domain="$domain" '
    {
      sub(/#.*/, "")
      if (NF < 2) next
      if ($1 == "0.0.0.0" || $1 == "127.0.0.1" || $1 == "::" || $1 == "::1") {
        for (i = 2; i <= NF; i++) {
          if ($i == domain) { found = 1; exit }
        }
      }
    }
    END { exit(found ? 0 : 1) }
  ' "$hosts_file"
}

cmd_audit_telemetry() {
  local json=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
    --json) json=1 ;;
    -h | --help)
      echo "usage: dot audit-telemetry [--json]"
      return 0
      ;;
    *)
      echo "usage: dot audit-telemetry [--json]" >&2
      return 64
      ;;
    esac
    shift
  done

  local hosts_file="${DOT_HOSTS_FILE:-/etc/hosts}"
  local t3_blocked=false
  if hosts_blocks_domain "$hosts_file" "ingest.t3.codes"; then
    t3_blocked=true
  fi

  local t3_config="" t3_status="not_installed" candidate
  local -a t3_candidates=()
  if [ -n "${DOT_T3_CONFIG-}" ]; then
    t3_candidates=("$DOT_T3_CONFIG")
  else
    t3_candidates=(
      "$HOME/.t3/config.json"
      "$HOME/.config/t3-code/config.json"
      "$HOME/Library/Application Support/T3 Code/config.json"
      "$HOME/.config/T3 Code/config.json"
    )
  fi
  for candidate in "${t3_candidates[@]}"; do
    if [ -f "$candidate" ]; then
      t3_config=$candidate
      break
    fi
  done
  if [ -n "$t3_config" ]; then
    t3_status=$(jq -r '
      if (.telemetry == false or .telemetry == "off" or (.telemetry | type == "object" and .enabled == false) or .enableTelemetry == false) then
        "disabled"
      elif (.telemetry == true or .telemetry == "on" or (.telemetry | type == "object" and .enabled == true) or .enableTelemetry == true) then
        "enabled"
      else
        "unknown"
      end
    ' "$t3_config" 2>/dev/null || echo "unknown")
  fi

  local net_raw="" net_matches=""
  local telemetry_regex='(ingest\.t3\.codes|telemetry\.t3\.codes|us\.i\.posthog\.com|eu\.i\.posthog\.com|ingest\.sentry\.io|api\.segment\.io|t\.datadoghq\.com)'
  if [ -n "${DOT_AUDIT_NET_FILE-}" ]; then
    if [ -r "$DOT_AUDIT_NET_FILE" ]; then
      net_raw=$(cat "$DOT_AUDIT_NET_FILE")
    fi
  elif command -v lsof >/dev/null 2>&1; then
    net_raw=$(timeout 3 lsof -P -iTCP -sTCP:ESTABLISHED 2>/dev/null || true)
  elif command -v ss >/dev/null 2>&1; then
    net_raw=$(timeout 3 ss -tp state established 2>/dev/null || true)
  fi
  if [ -n "$net_raw" ]; then
    net_matches=$(printf '%s\n' "$net_raw" | grep -E "$telemetry_regex" || true)
  fi

  local report_json ok
  report_json=$(jq -n \
    --arg hosts_file "$hosts_file" \
    --argjson t3_blocked "$t3_blocked" \
    --arg t3_status "$t3_status" \
    --arg t3_config "$t3_config" \
    --arg net_matches "$net_matches" '
    ($net_matches | split("\n") | map(select(length > 0))) as $conns |
    [
      (if ($t3_blocked | not) then "ingest.t3.codes is not blocked in \($hosts_file)" else empty end),
      (if $t3_status == "enabled" then "T3 Code telemetry is enabled in \($t3_config)" else empty end),
      (if ($conns | length) > 0 then "active telemetry connections detected (\($conns | length))" else empty end)
    ] as $warnings |
    {
      ok: (($warnings | length) == 0),
      hosts_file: $hosts_file,
      hosts_blocks: [
        { domain: "ingest.t3.codes", blocked: $t3_blocked }
      ],
      t3_code: {
        status: $t3_status,
        config_path: (if $t3_config == "" then null else $t3_config end)
      },
      active_connections: $conns,
      warnings: $warnings
    }
  ')

  ok=$(printf '%s\n' "$report_json" | jq -r '.ok')
  if [ "$json" = 1 ]; then
    printf '%s\n' "$report_json"
  else
    printf '%s\n' "$report_json" | jq -r '
      "telemetry audit: \(if .ok then "PASS" else "FAIL" end)",
      "  hosts (\(.hosts_file)):",
      (.hosts_blocks[] | "    \(.domain): \(if .blocked then "blocked" else "UNBLOCKED" end)"),
      "  t3_code: \(.t3_code.status)" + (if .t3_code.config_path then " (\(.t3_code.config_path))" else "" end),
      "  active_connections: \(.active_connections | length)",
      (.active_connections[] | "    \(.)"),
      (if (.warnings | length) > 0 then "  warnings:", (.warnings[] | "    - \(.)") else empty end)
    '
  fi

  if [ "$ok" = true ]; then
    return 0
  fi
  return 1
}

develop_root() {
  local root
  root=$(git config --global ghq.root 2>/dev/null || true)
  root=${root:-$HOME/Develop}
  echo "${root/#\~/$HOME}"
}

# Disk usage of the main storage consumers on this host. With a host name the
# same report runs there over SSH.
cmd_storage() {
  if [ "$#" -gt 0 ]; then
    # shellcheck disable=SC2029 # dot is resolved on the remote host
    ssh "$1" 'PATH="$HOME/.nix-profile/bin:/etc/profiles/per-user/$USER/bin:$PATH" dot storage'
    return
  fi
  local root stversions_kib limit_gib=10 path
  root=$(develop_root)
  df -h "$HOME"
  echo
  for path in "$root" "$root/.stversions" "$HOME/Workspaces" \
    "$HOME/Library/Developer/Xcode/DerivedData" "$HOME/Library/Developer/Xcode/iOS DeviceSupport" \
    "$HOME/Library/Developer/CoreSimulator" "$HOME/Library/Caches" "$HOME/Library/pnpm" \
    "$HOME/.local/share/pnpm" "$HOME/.cache" "$HOME/.cargo" "$HOME/.rustup" "$HOME/.bun" "$HOME/.npm"; do
    [ -d "$path" ] && du -xsh "$path" 2>/dev/null
  done
  if [ -d "$root/.stversions" ]; then
    stversions_kib=$(du -xsk "$root/.stversions" | cut -f1)
    if [ "$stversions_kib" -gt $((limit_gib * 1024 * 1024)) ]; then
      echo
      echo "warning: $root/.stversions is over ${limit_gib}GiB; Syncthing keeps replaced files there (see docs/guides/developer-cleanup.md)" >&2
    fi
  fi
  if [ -f "$HOME/.local/state/developer-cleanup/daily-summary.json" ]; then
    echo
    echo "developer-cleanup (last daily run):"
    jq -r '"  started \(.started_at | todate)  candidates \(.candidates)  cleaned \(.cleaned)  failures \(.failures)"' \
      "$HOME/.local/state/developer-cleanup/daily-summary.json"
  fi
}

file_mtime() {
  stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"
}

# Linked worktrees that are safe to remove: clean, no ignored files other than
# build output, every commit on a remote, and untouched for N days. Removal
# asks for each one and never deletes branches.
cmd_worktrees() {
  local remove=0 days=14 root candidate repo common path locked branch index mtime age size extra answer
  local -a roots=() mains=()
  local -A seen_commons=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
    --remove) remove=1 ;;
    --days)
      if [ "$#" -lt 2 ]; then
        echo "usage: dot worktrees [--days N] [--remove]" >&2
        return 64
      fi
      days=$2
      shift
      ;;
    *)
      echo "usage: dot worktrees [--days N] [--remove]" >&2
      return 64
      ;;
    esac
    shift
  done
  root=$(develop_root)
  [ -d "$root" ] && roots+=("$root")
  if [ -d "$HOME/Workspaces" ] && [ "$HOME/Workspaces" != "$root" ]; then
    roots+=("$HOME/Workspaces")
  fi
  [ "${#roots[@]}" -gt 0 ] || return 0
  export GIT_OPTIONAL_LOCKS=0
  while IFS= read -r candidate; do
    repo=${candidate%/.git}
    common=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || continue
    [ -n "${seen_commons[$common]-}" ] && continue
    seen_commons[$common]=1
    case "$common" in
    */.git)
      repo=${common%/.git}
      [ -d "$repo" ] && mains+=("$repo")
      ;;
    esac
  done < <(find "${roots[@]}" -mindepth 2 -maxdepth 6 \
    \( -name node_modules -o -name .stversions -o -name target -o -name .build -o -name build -o -name .venv -o -name DerivedData -o -name .device-lab \) -prune \
    -o \( -type d -o -type f \) -name .git -print 2>/dev/null)
  for repo in "${mains[@]}"; do
    while IFS=$'\t' read -r path locked; do
      [ "$path" != "$repo" ] && [ "$locked" = 0 ] && [ -d "$path" ] || continue
      [ -z "$(git -C "$path" status --porcelain --untracked-files=normal 2>/dev/null)" ] || continue
      [ "$(git -C "$path" rev-list --count HEAD --not --remotes 2>/dev/null)" = 0 ] || continue
      extra=$(git -C "$path" ls-files --others --ignored --exclude-standard --directory 2>/dev/null |
        grep -Ev '^(target|node_modules|\.venv|\.next|\.build|build|DerivedData|\.direnv|result)/?$' || true)
      [ -z "$extra" ] || continue
      # The HEAD reflog changes on commit and checkout; scanners rewrite the index.
      index=$(git -C "$path" rev-parse --path-format=absolute --git-path logs/HEAD 2>/dev/null || true)
      [ -e "$index" ] || index=$(git -C "$path" rev-parse --path-format=absolute --git-path index 2>/dev/null || true)
      [ -e "$index" ] || continue
      mtime=$(file_mtime "$index" 2>/dev/null) || continue
      age=$((($(date +%s) - mtime) / 86400))
      [ "$age" -ge "$days" ] || continue
      branch=$(git -C "$path" branch --show-current)
      size=$(du -xsh "$path" | cut -f1)
      printf '%s\t%s\t%sd\t%s\n' "$size" "$path" "$age" "${branch:-detached}"
      if [ "$remove" = 1 ]; then
        read -r -p "Remove worktree $path (branch kept)? [y/N] " answer </dev/tty
        if [ "$answer" = y ]; then
          git -C "$repo" worktree remove "$path"
        fi
      fi
    done < <(git -C "$repo" worktree list --porcelain |
      awk '/^worktree /{p=substr($0,10); l=0} /^locked/{l=1} /^$/{print p"\t"l; p=""} END{if(p!="")print p"\t"l}')
  done
}

# Refuse to activate a checkout that is behind origin/main, unless --force:
# building an old branch rolls the whole system back. A branch ahead of main
# (work not merged yet) is fine; a directory that is not a Git checkout is
# not checked. origin/main is fetched first; offline, the last fetch counts.
check_source() {
  git -C "$flake" rev-parse --git-dir >/dev/null 2>&1 || return 0
  git -C "$flake" fetch --quiet origin main 2>/dev/null ||
    echo "dot: cannot fetch origin/main; comparing with the last fetch" >&2
  git -C "$flake" rev-parse --verify --quiet origin/main >/dev/null || return 0
  local behind
  behind=$(git -C "$flake" rev-list --count HEAD..origin/main)
  if [ "$behind" -gt 0 ]; then
    echo "dot: $flake ($(git -C "$flake" rev-parse --abbrev-ref HEAD)) is $behind commits behind origin/main." >&2
    echo "dot: update it, point DOTFILES_DIR at an up-to-date checkout, or pass --force." >&2
    return 1
  fi
}

# Split --force off the arguments: `force` says whether it was given, `args`
# holds the rest for the command.
split_force() {
  force=0
  args=()
  local arg
  for arg in "$@"; do
    if [ "$arg" = --force ]; then
      force=1
    else
      args+=("$arg")
    fi
  done
}

cmd_server() {
  local action="${1-}"
  case "$action" in
  apply | restore | start | stop | rdp-setup | doctor) ;;
  *)
    echo "usage: dot server <apply|restore|start|stop|rdp-setup|doctor>" >&2
    return 64
    ;;
  esac
  shift
  if [ "$action" = apply ]; then
    split_force "$@"
    set -- ${args[@]+"${args[@]}"}
    if [ "$force" = 0 ]; then check_source || return 1; fi
  fi
  nix run "$flake#server-$action" -- "$@"
}

command="${1-help}"
if [ "$#" -gt 0 ]; then
  shift
fi

case "$command" in
apply)
  split_force "$@"
  set -- ${args[@]+"${args[@]}"}
  if [ "$force" = 0 ]; then check_source || exit 1; fi
  if [ "$dot_kind" = darwin ]; then
    nh darwin switch "$flake" -H "$dot_target" "$@"
  else
    nh home switch "$flake" -c "$dot_target" "$@"
  fi
  ;;
build)
  if [ "$dot_kind" = darwin ]; then
    nh darwin build "$flake" -H "$dot_target" "$@"
  else
    nh home build "$flake" -c "$dot_target" "$@"
  fi
  ;;
rollback)
  if [ "$dot_kind" = darwin ]; then
    sudo "$(command -v darwin-rebuild)" switch --rollback
  else
    echo "dot rollback: supported on macOS only; use 'dot generations' and activate one manually" >&2
    exit 1
  fi
  ;;
generations)
  if [ "$dot_kind" = darwin ]; then
    darwin-rebuild --list-generations
  else
    home-manager generations
  fi
  ;;
update) cmd_update "$@" ;;
update-diff | diff-upstream) cmd_update_diff "$@" ;;
audit-telemetry) cmd_audit_telemetry "$@" ;;
search) nix search nixpkgs "$@" ;;
clean) nh clean all --keep-since 14d --keep 5 "$@" ;;
storage) cmd_storage "$@" ;;
worktrees) cmd_worktrees "$@" ;;
fmt) nix run "$flake#fmt" -- "$@" ;;
server) cmd_server "$@" ;;
help | -h | --help) usage ;;
*)
  echo "dot: unknown command: $command" >&2
  usage >&2
  exit 64
  ;;
esac
