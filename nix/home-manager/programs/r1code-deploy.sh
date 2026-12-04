# shellcheck shell=bash
# r1code-deploy: build a revision of r1 code into its own release directory,
# switch the r1code service to it, check that the server answers and go back
# to the previous release when it does not. r1hnd-service.nix wraps this file
# with writeShellApplication and sets the R1CODE_DEPLOY_* variables; the tests
# in tests/r1code-deploy.test.ts run it against a temporary root.
#
# Layout under R1CODE_DEPLOY_ROOT (~/.local/share/r1code):
#   repo/              a clone of r1-code; every release is a worktree of it
#   releases/<rev12>/  one built revision, never rebuilt once built
#   current, previous  symlinks to releases; the service runs `current`
#   backups/           sqlite backups of the server's state database

root=${R1CODE_DEPLOY_ROOT:?}
state_home=${R1CODE_DEPLOY_STATE_HOME:?}
origin_url=${R1CODE_DEPLOY_REPO:?}
pin=${R1CODE_DEPLOY_PIN:?}
service=${R1CODE_DEPLOY_SERVICE:?}
peers=${R1CODE_DEPLOY_PEERS-}
keep=${R1CODE_DEPLOY_KEEP:-3}
keep_backups=3
health_timeout=${R1CODE_DEPLOY_HEALTH_TIMEOUT:-120}

repo=$root/repo
releases=$root/releases
backups=$root/backups
current=$root/current
previous=$root/previous
db=$state_home/userdata/statev2.sqlite
runtime_file=$state_home/userdata/server-runtime.json
migrations=(apps/server/src/persistence/Migrations apps/server/src/persistence/Migrations.ts)
# The server's environment descriptor, after and before the rename from T3.
descriptor_paths=(/.well-known/r1code/environment /.well-known/t3/environment)

say() { echo "r1code-deploy: $*" >&2; }
die() {
  say "$*"
  exit 1
}

usage() {
  cat <<'EOF'
usage: r1code-deploy [--all | --host HOST] [CHECKOUT | --rev REV]
       r1code-deploy [--all | --host HOST] --rollback
       r1code-deploy [--all | --host HOST] --status

Without CHECKOUT or --rev it deploys the revision pinned in dotfiles
(r1codeRev). CHECKOUT deploys the committed HEAD of a clean checkout; REV is
fetched from the r1-code remote.

  --all        this host, then every peer (ssh)
  --host HOST  only HOST, over ssh
  --rollback   switch back to the previous release without building
  --status     show the current and previous releases
EOF
}

# Point the symlink $1 at $2 with one rename, so nothing sees it missing.
link() {
  ln -sfn "$2" "$1.new"
  mv -T "$1.new" "$1"
}

# The full revision a release (or the older in-place build) holds.
rev_of() { git -C "$1/" rev-parse HEAD 2>/dev/null; }

describe() {
  local target
  target=$(readlink "$1" 2>/dev/null) || {
    echo none
    return
  }
  echo "$(git -C "$1/" rev-parse --short=12 HEAD 2>/dev/null || echo '?') ($target)"
}

server_pid() { jq -r '.pid // empty' "$runtime_file" 2>/dev/null || true; }

# serverVersion of the running server, if it answers.
serving_version() {
  local origin path
  origin=$(jq -r '.origin // empty' "$runtime_file" 2>/dev/null) || return 1
  [ -n "$origin" ] || return 1
  for path in "${descriptor_paths[@]}"; do
    if curl -fsS --max-time 5 "$origin$path" 2>/dev/null | jq -er '.serverVersion'; then
      return 0
    fi
  done
  return 1
}

# Wait until a server other than the process $1 answers. When the version
# names a revision (`<version>+<rev>`) it must be the expected revision $2.
wait_healthy() {
  local old_pid=$1 rev=$2 pid version deadline=$((SECONDS + health_timeout))
  while [ "$SECONDS" -lt "$deadline" ]; do
    pid=$(server_pid)
    if [ -n "$pid" ] && [ "$pid" != "$old_pid" ] && version=$(serving_version); then
      case $version in
      *+*)
        if [ -n "$rev" ] && [[ $rev != "${version##*+}"* ]]; then
          say "the server reports $version, not ${rev:0:12}"
          return 1
        fi
        ;;
      esac
      echo "$version"
      return 0
    fi
    sleep 2
  done
  return 1
}

restart_service() {
  case $service in
  launchd:*) launchctl kickstart -k "gui/$(id -u)/${service#launchd:}" ;;
  systemd:*) systemctl --user restart "${service#systemd:}" ;;
  *) die "unknown service $service" ;;
  esac
}

ensure_repo() {
  if [ ! -d "$repo/.git" ]; then
    mkdir -p "$root"
    git clone --quiet --no-checkout "$origin_url" "$repo"
  fi
  git -C "$repo" fetch --quiet origin
}

# The full revision of $1 in the clone, fetching it by name when needed.
resolve_rev() {
  git -C "$repo" rev-parse --verify --quiet "$1^{commit}" && return
  git -C "$repo" fetch --quiet origin "$1" || die "cannot fetch $1"
  git -C "$repo" rev-parse --verify "FETCH_HEAD^{commit}"
}

remove_release() {
  git -C "$repo" worktree remove --force "$1" 2>/dev/null || rm -rf "$1"
}

build_release() {
  local rev=$1 dir=$releases/${1:0:12}
  if [ -f "$dir/.r1code-deploy-built" ]; then
    say "reusing the build of ${rev:0:12}"
    return
  fi
  if [ -e "$dir" ]; then
    say "removing the unfinished build of ${rev:0:12}"
    remove_release "$dir"
  fi
  git -C "$repo" worktree prune
  mkdir -p "$releases"
  git -C "$repo" worktree add --quiet --detach "$dir" "$rev"
  (
    cd "$dir" || exit
    pnpm install --frozen-lockfile
    pnpm exec vp run --filter r1code build
  )
  node "$dir/apps/server/dist/bin.mjs" --version >/dev/null ||
    die "the build of ${rev:0:12} does not run"
  touch "$dir/.r1code-deploy-built"
}

# Back up the state database when the migrations differ between the running
# revision $1 and the new one $2 (or when that cannot be told).
backup_db() {
  local old=$1 new=$2 file
  [ -f "$db" ] || return 0
  if [ -n "$old" ] && git -C "$repo" cat-file -e "$new:${migrations[0]}" 2>/dev/null &&
    git -C "$repo" diff --quiet "$old" "$new" -- "${migrations[@]}" 2>/dev/null; then
    return 0
  fi
  mkdir -p "$backups"
  file=$backups/statev2-$(date +%Y%m%dT%H%M%S)-${old:0:12}.sqlite
  say "backing up the state database to $file"
  sqlite3 "$db" ".backup '$file.tmp'" || die "the backup failed; nothing was switched"
  mv "$file.tmp" "$file"
  find "$backups" -maxdepth 1 -name 'statev2-*.sqlite' | sort -r | tail -n +$((keep_backups + 1)) |
    while IFS= read -r file; do rm -f "$file"; done
}

# Keep the current release, the previous one and the $keep newest others.
prune_releases() {
  local cur prev name count=0
  cur=$(readlink "$current" 2>/dev/null || true)
  prev=$(readlink "$previous" 2>/dev/null || true)
  while IFS= read -r name; do
    [ "releases/$name" = "$cur" ] && continue
    count=$((count + 1))
    if [ "$count" -le "$keep" ] || [ "releases/$name" = "$prev" ]; then
      continue
    fi
    say "removing release $name"
    remove_release "$releases/$name"
  done < <(ls -1t "$releases")
  git -C "$repo" worktree prune
}

deploy() {
  local rev=$1 short=${1:0:12} old_target old_prev old_rev old_pid version
  old_target=$(readlink "$current" 2>/dev/null || true)
  if [ "$old_target" = "releases/$short" ]; then
    say "$short is already current"
    return 0
  fi
  build_release "$rev"
  old_rev=$(rev_of "$current" || true)
  backup_db "$old_rev" "$rev"
  old_prev=$(readlink "$previous" 2>/dev/null || true)
  old_pid=$(server_pid)
  touch "$releases/$short"
  if [ -n "$old_target" ]; then link "$previous" "$old_target"; fi
  link "$current" "releases/$short"
  say "switched to $short; restarting the service"
  if restart_service && version=$(wait_healthy "$old_pid" "$rev"); then
    say "$short is serving ($version)"
    prune_releases
    return 0
  fi
  say "$short did not answer within ${health_timeout}s"
  [ -n "$old_target" ] || die "there is no earlier release to return to"
  link "$current" "$old_target"
  if [ -n "$old_prev" ]; then link "$previous" "$old_prev"; else rm -f "$previous"; fi
  old_pid=$(server_pid)
  restart_service || true
  if version=$(wait_healthy "$old_pid" "$old_rev"); then
    die "rolled back to $old_target ($version); releases/$short is kept for inspection"
  fi
  die "rolled back to $old_target, but it does not answer either; check the service log"
}

rollback() {
  local cur prev old_pid version
  prev=$(readlink "$previous" 2>/dev/null) || die "there is no previous release"
  [ -d "$previous" ] || die "the previous release $prev is gone"
  cur=$(readlink "$current" 2>/dev/null || true)
  old_pid=$(server_pid)
  link "$current" "$prev"
  if [ -n "$cur" ]; then link "$previous" "$cur"; fi
  say "switched to $prev; restarting the service"
  restart_service || true
  if version=$(wait_healthy "$old_pid" "$(rev_of "$current" || true)"); then
    say "$prev is serving ($version)"
    return 0
  fi
  die "$prev does not answer; run r1code-deploy --rollback again to return to $cur"
}

status() {
  echo "host:     $(hostname -s)"
  echo "current:  $(describe "$current")"
  echo "previous: $(describe "$previous")"
  echo "pinned:   ${pin:0:12}"
  # shellcheck disable=SC2012 # release names are revisions
  echo "releases: $(ls -1t "$releases" 2>/dev/null | tr '\n' ' ')"
  echo "serving:  $(serving_version || echo 'not answering')"
}

on_peer() {
  local host=$1
  shift
  say "on $host"
  # shellcheck disable=SC2029 # the arguments are meant for the remote shell
  ssh "$host" "r1code-deploy $(printf '%q ' "$@")"
}

lock() {
  mkdir -p "$root"
  mkdir "$root/.deploy.lock" 2>/dev/null ||
    die "another deploy is running (remove $root/.deploy.lock if it is not)"
  trap 'rmdir "$root/.deploy.lock"' EXIT
}

main() {
  local mode=deploy here=true hosts=() checkout="" rev="" forward=()
  while [ $# -gt 0 ]; do
    case $1 in
    --all)
      read -r -a hosts <<<"$peers"
      here=true
      ;;
    --host)
      hosts=("${2:?--host needs a host}")
      here=false
      shift
      ;;
    --rollback) mode=rollback ;;
    --status) mode=status ;;
    --rev)
      rev=${2:?--rev needs a revision}
      shift
      ;;
    -h | --help)
      usage
      return 0
      ;;
    -*)
      usage >&2
      return 2
      ;;
    *) checkout=$1 ;;
    esac
    shift
  done
  if [ -n "$checkout" ] && [ -n "$rev" ]; then
    usage >&2
    return 2
  fi

  case $mode in
  status) forward=(--status) ;;
  rollback) forward=(--rollback) ;;
  deploy)
    if [ -n "$checkout" ]; then
      checkout=$(cd "$checkout" && pwd)
      [ -z "$(git -C "$checkout" status --porcelain)" ] ||
        die "$checkout has uncommitted changes"
      rev=$(git -C "$checkout" rev-parse HEAD)
    fi
    # Every host deploys the same revision; peers fetch it from the remote.
    forward=(--rev "${rev:-$pin}")
    ;;
  esac

  if [ "$here" = true ]; then
    case $mode in
    status) status ;;
    rollback)
      lock
      rollback
      ;;
    deploy)
      lock
      ensure_repo
      if [ -n "$checkout" ]; then
        git -C "$repo" fetch --quiet "$checkout" HEAD
      fi
      rev=$(resolve_rev "${rev:-$pin}")
      deploy "$rev"
      ;;
    esac
  fi
  local host
  for host in "${hosts[@]}"; do
    on_peer "$host" "${forward[@]}"
  done
}

main "$@"
