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
#   desktop-build/<rev12>/  the worktree of a `--desktop` build, kept only
#                      when the build failed
#   desktop-out/<rev12>/  the feed files of the last `--desktop` build
#
# `--desktop` (macOS) builds the desktop app of a revision in its own worktree
# and publishes it to the update feed on R1CODE_DEPLOY_FEED_HOST: a directory
# that `tailscale serve` publishes over HTTPS on the tailnet and the app's
# electron-updater reads. It holds latest-mac.yml and the files of the newest
# $feed_keep versions, r1-code-<version>-<arch>.{zip,zip.blockmap,dmg}. Only
# Developer ID signed and notarized builds of origin/main that are newer than
# the feed's version are published.

root=${R1CODE_DEPLOY_ROOT:?}
state_home=${R1CODE_DEPLOY_STATE_HOME:?}
origin_url=${R1CODE_DEPLOY_REPO:?}
pin=${R1CODE_DEPLOY_PIN:?}
service=${R1CODE_DEPLOY_SERVICE:?}
peers=${R1CODE_DEPLOY_PEERS-}
keep=${R1CODE_DEPLOY_KEEP:-3}
keep_backups=3
health_timeout=${R1CODE_DEPLOY_HEALTH_TIMEOUT:-120}
feed_host=${R1CODE_DEPLOY_FEED_HOST-}
# Relative to the feed host's home, where ssh and scp start.
feed_dir=${R1CODE_DEPLOY_FEED_DIR:-.local/share/r1code/desktop-feed}
feed_dir=${feed_dir#\~/}
feed_port=${R1CODE_DEPLOY_FEED_PORT:-8448}
feed_url=${R1CODE_DEPLOY_FEED_URL-}
feed_keep=3
app_name="r1 code.app"

repo=$root/repo
releases=$root/releases
backups=$root/backups
desktop_builds=$root/desktop-build
current=$root/current
previous=$root/previous
db=$state_home/userdata/statev2.sqlite
runtime_file=$state_home/userdata/server-runtime.json
migrations=(apps/server/src/persistence/Migrations apps/server/src/persistence/Migrations.ts)
# The server's environment descriptor, after and before the rename from T3.
# The old path is only for rolling back to a release from before the rename.
descriptor_paths=(/.well-known/r1code/environment /.well-known/t3/environment)
# The backup backup_db took in this run, if any.
db_backup=""

say() { echo "r1code-deploy: $*" >&2; }
die() {
  say "$*"
  exit 1
}

usage() {
  cat <<'EOF'
usage: r1code-deploy [--all | --host HOST] [CHECKOUT | --rev REV]
       r1code-deploy [--all | --host HOST] --rollback [--restore-db]
       r1code-deploy [--all | --host HOST] --status
       r1code-deploy --desktop [CHECKOUT | --rev REV] [--install]
                     [--force | --allow-unsigned]

Without CHECKOUT or --rev it deploys the revision pinned in dotfiles
(r1codeRev). CHECKOUT deploys the committed HEAD of a clean checkout; REV is
fetched from the r1-code remote.

  --all        this host, then every peer (ssh)
  --host HOST  only HOST, over ssh
  --rollback   switch back to the previous release without building; the
               database stays as it is and the backup taken when the
               current release came in is shown with what it would discard
  --restore-db with --rollback, also put that backup back in place of the
               database; writes made since are kept aside, not in use
  --status     show the current and previous releases and the version the
               feed serves over HTTPS
  --desktop    build the macOS desktop app of the revision, Developer ID
               signed and notarized, and publish it to the update feed
               (macOS only, this host only)
  --install    with --desktop, also install the app into /Applications
  --force      with --desktop, publish a revision that is not on origin/main
               or a version that is not newer than the feed's
  --allow-unsigned
               with --desktop, build without requiring a Developer ID
               signature and notarization; such a build is never published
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
    # Newer hosts name their commit in serverRevision; older ones may put it after `+`.
    if curl -fsS --max-time 5 "$origin$path" 2>/dev/null |
      jq -er '.serverVersion + (if .serverRevision then "+" + .serverRevision[0:12] else "" end)'; then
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

# Stop and start the service for a database restore. launchd's KeepAlive would
# start a killed server again, so the agent is booted out and back in.
stop_service() {
  case $service in
  launchd:*) launchctl bootout "gui/$(id -u)/${service#launchd:}" ;;
  systemd:*) systemctl --user stop "${service#systemd:}" ;;
  *) die "unknown service $service" ;;
  esac
}

start_service() {
  case $service in
  launchd:*) launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/${service#launchd:}.plist" ;;
  systemd:*) systemctl --user start "${service#systemd:}" ;;
  *) die "unknown service $service" ;;
  esac
}

# Wait up to 30 seconds for the server process $1 to exit.
wait_stopped() {
  local pid=$1 deadline=$((SECONDS + 30))
  [ -n "$pid" ] || return 0
  while kill -0 "$pid" 2>/dev/null; do
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep 1
  done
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

# Whether the migrations differ between the revisions $1 and $2, or that
# cannot be told.
migrations_differ() {
  ! { git -C "$repo" cat-file -e "$2:${migrations[0]}" 2>/dev/null &&
    git -C "$repo" diff --quiet "$1" "$2" -- "${migrations[@]}" 2>/dev/null; }
}

# Back up the state database when the migrations differ between the running
# revision $1 and the new one $2 (or when that cannot be told). The name holds
# both revisions, so a rollback from $2 to $1 finds it; db_backup names it.
backup_db() {
  local old=$1 new=$2 file
  db_backup=""
  [ -f "$db" ] || return 0
  if [ -n "$old" ] && ! migrations_differ "$old" "$new"; then
    return 0
  fi
  mkdir -p "$backups"
  file=$backups/statev2-$(date +%Y%m%dT%H%M%S)-${old:0:12}-${new:0:12}.sqlite
  say "backing up the state database to $file"
  sqlite3 "$db" ".backup '$file.tmp'" || die "the backup failed; nothing was switched"
  mv "$file.tmp" "$file"
  db_backup=$file
  find "$backups" -maxdepth 1 -name 'statev2-*.sqlite' | sort -r | tail -n +$((keep_backups + 1)) |
    while IFS= read -r file; do rm -f "$file"; done
}

# With the service stopped (its server was the process $3), put the backup $1
# in place of the state database. The database it replaces is kept beside it
# with its -wal, -shm and -journal under the suffix .$2-<time>, never deleted.
# Callers run it under ||, where errexit is off, so every step is checked; on a
# failure the database it set aside goes back and the service stays stopped.
restore_db() {
  local backup=$1 aside ext moved=()
  aside=$db.$2-$(date +%Y%m%dT%H%M%S)
  stop_service || true
  wait_stopped "$3" || {
    say "the service did not stop"
    return 1
  }
  for ext in "" -wal -shm -journal; do
    if [ -e "$db$ext" ]; then
      mv "$db$ext" "$aside$ext" || break
      moved+=("$ext")
    fi
  done
  if [ -e "$db" ] || ! cp "$backup" "$db.tmp" || ! mv "$db.tmp" "$db" || [ ! -s "$db" ]; then
    say "could not put $backup in place of the state database"
    rm -f "$db.tmp"
    for ext in "${moved[@]}"; do mv "$aside$ext" "$db$ext" || say "$aside$ext is left aside"; done
    return 1
  fi
  say "restored the state database from $backup; the one it replaced is $aside"
}

# Rows per table of the sqlite database $1, as "table count" lines.
table_rows() {
  local file=$1 tables table sql=""
  tables=$(sqlite3 -readonly "$file" \
    "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name") || return 1
  while IFS= read -r table; do
    [ -n "$table" ] || continue
    sql+="${sql:+ UNION ALL }SELECT '$table', COUNT(*) FROM \"$table\""
  done <<<"$tables"
  [ -z "$sql" ] || sqlite3 -readonly -separator ' ' "$file" "$sql"
}

# Describe the backup $1: when it was taken and the rows of the state database
# that putting it back would take out of use.
describe_backup() {
  local backup=$1 age now_rows then_rows table count
  local -A before=()
  age=$(($(date +%s) - $(date -r "$backup" +%s)))
  say "the database backup $backup was taken $(date -r "$backup" '+%Y-%m-%d %H:%M'), $((age / 86400))d $((age % 86400 / 3600))h $((age % 3600 / 60))m ago"
  [ -f "$db" ] || return 0
  say "the database was last written $(date -r "$db" '+%Y-%m-%d %H:%M'); the backup would take these changes out of use:"
  if ! now_rows=$(table_rows "$db") || ! then_rows=$(table_rows "$backup"); then
    say "  (could not count the rows of the database and the backup)"
    return 0
  fi
  while read -r table count; do
    if [ -n "$table" ]; then before[$table]=$count; fi
  done <<<"$then_rows"
  while read -r table count; do
    [ -n "$table" ] || continue
    if [ "$count" != "${before[$table]-}" ]; then
      say "  $table: $count rows now, ${before[$table]:-no table} in the backup"
    fi
  done <<<"$now_rows"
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
  # The new release may have migrated the database before it failed.
  if [ -n "$db_backup" ]; then
    restore_db "$db_backup" failed "$old_pid" ||
      die "rolled back to $old_target, but the database was not restored, so the service was not started; restore $db_backup by hand"
    start_service || true
  else
    restart_service || true
  fi
  if version=$(wait_healthy "$old_pid" "$old_rev"); then
    die "rolled back to $old_target ($version); releases/$short is kept for inspection"
  fi
  die "rolled back to $old_target, but it does not answer either; check the service log"
}

# Switch back to the previous release. When the current one came in with
# other migrations, the backup taken at that switch is described; with
# $1 = true it goes back in place of the database, and writes made since stay
# in the database kept aside.
rollback() {
  local restore=$1 cur prev cur_rev prev_rev backup="" differ=false old_pid version
  prev=$(readlink "$previous" 2>/dev/null) || die "there is no previous release"
  [ -d "$previous" ] || die "the previous release $prev is gone"
  cur=$(readlink "$current" 2>/dev/null || true)
  cur_rev=$(rev_of "$current" || true)
  prev_rev=$(rev_of "$previous" || true)
  if [ -n "$cur_rev" ] && [ -n "$prev_rev" ] && migrations_differ "$prev_rev" "$cur_rev"; then
    differ=true
    backup=$(find "$backups" -maxdepth 1 -name "statev2-*-${prev_rev:0:12}-${cur_rev:0:12}.sqlite" 2>/dev/null |
      sort | tail -n 1)
    if [ -z "$backup" ]; then
      say "no database backup from when ${cur_rev:0:12} replaced ${prev_rev:0:12}; the database stays as it is"
    else
      describe_backup "$backup"
      if [ "$restore" = false ]; then
        say "the database stays as it is, though ${prev_rev:0:12} may not read what ${cur_rev:0:12} migrated"
        say "run r1code-deploy --rollback --restore-db to put the backup back instead"
        backup=""
      fi
    fi
  elif [ "$restore" = true ]; then
    say "the migrations of the two releases are the same; the database stays as it is"
  fi
  if [ "$restore" = true ] && [ "$differ" = true ] && [ -z "$backup" ]; then
    die "there is no database backup to restore; nothing was switched"
  fi
  old_pid=$(server_pid)
  if [ -n "$backup" ]; then
    restore_db "$backup" rolled-back "$old_pid" ||
      die "the database was not restored, so the service was not started; nothing was switched"
  fi
  link "$current" "$prev"
  if [ -n "$cur" ]; then link "$previous" "$cur"; fi
  if [ -n "$backup" ]; then
    say "switched to $prev; starting the service"
    start_service || true
  else
    say "switched to $prev; restarting the service"
    restart_service || true
  fi
  if version=$(wait_healthy "$old_pid" "$(rev_of "$current" || true)"); then
    say "$prev is serving ($version)"
    return 0
  fi
  die "$prev does not answer; run r1code-deploy --rollback again to return to $cur"
}

feed_ssh() { ssh -o ConnectTimeout=10 "$feed_host" "$@"; }

# The version line of the latest-mac.yml on stdin.
yml_version() { sed -n 's/^version: *//p' | tr -d "\"'"; }

sha256() {
  if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi
}

# The URL the app checks for updates: the feed host's tailnet name, unless
# R1CODE_DEPLOY_FEED_URL names it. Always https.
resolve_feed_url() {
  local name url
  if [ -n "$feed_url" ]; then
    url=${feed_url%/}/
  else
    name=$(feed_ssh tailscale status --json | jq -r '.Self.DNSName // empty') ||
      die "cannot read the tailnet name of $feed_host"
    name=${name%.}
    [ -n "$name" ] || die "$feed_host reports no tailnet name; set R1CODE_DEPLOY_FEED_URL"
    url=https://$name:$feed_port/
  fi
  [[ $url == https://* ]] || die "the feed URL $url is not https; the app reads updates over HTTPS only"
  echo "$url"
}

# The version the feed at the URL $1 serves to the app.
served_version() { curl -fsS --max-time 10 "${1}latest-mac.yml" | yml_version; }

# Stop unless something answers HTTPS at the feed URL $1.
require_served() {
  curl -sS --max-time 10 -o /dev/null "$1" ||
    die "$1 does not answer; publish $feed_dir on $feed_host with tailscale serve (docs/guides/r1hn.md)"
}

# Whether the version $1 is newer than $2, both <major>.<minor>.<patch>.
version_newer() {
  local a b i
  [[ $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $2 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    die "cannot compare the versions $1 and $2 (--force publishes anyway)"
  IFS=. read -r -a a <<<"$1"
  IFS=. read -r -a b <<<"$2"
  for i in 0 1 2; do
    if [ "$((10#${a[i]}))" -ne "$((10#${b[i]}))" ]; then
      [ "$((10#${a[i]}))" -gt "$((10#${b[i]}))" ]
      return
    fi
  done
  return 1
}

# Publish the feed files in $1, of the version $2; $3 = true skips the check
# that $2 is newer than the feed's version. A file the feed already has under
# the same name must have the same content: it is kept and never replaced.
# Every file goes up under a temporary name and is renamed into place, the
# versioned files before latest-mac.yml, so the app never reads a partial file
# or a latest-mac.yml whose files are missing. Then drop all but the newest
# $feed_keep versions (and the one latest-mac.yml names).
publish_feed() {
  local out=$1 version=$2 force=$3 dir listing current name hash names=() send=()
  dir=$(printf '%q' "$feed_dir")
  for name in "$out"/r1-code-*; do names+=("${name##*/}"); done
  feed_ssh mkdir -p -- "$dir"
  listing=$(
    feed_ssh bash -s -- "$dir" "${names[@]}" <<'EOF'
set -eu
cd "$1"
shift
if [ -f latest-mac.yml ]; then
  echo "version $(sed -n 's/^version: *//p' latest-mac.yml | tr -d "\"'")"
fi
for f; do
  [ -f "$f" ] || continue
  if command -v sha256sum >/dev/null; then sha256sum "$f"; else shasum -a 256 "$f"; fi
done
EOF
  ) || die "cannot read the feed on $feed_host"
  current=$(awk '$1 == "version" { print $2 }' <<<"$listing")
  if [ -n "$current" ] && [ "$force" != true ] && ! version_newer "$version" "$current"; then
    die "the feed has $current and $version is not newer (--force publishes it anyway)"
  fi
  for name in "${names[@]}"; do
    hash=$(awk -v name="$name" '$1 != "version" && $2 == name { print $1 }' <<<"$listing")
    if [ -z "$hash" ]; then
      send+=("$name")
    elif [ "$hash" = "$(sha256 "$out/$name" | cut -d ' ' -f 1)" ]; then
      say "the feed already has $name"
    else
      die "$feed_host:$feed_dir/$name has other content; it is never replaced (remove it there to publish this build)"
    fi
  done
  for name in "${send[@]}" latest-mac.yml; do
    scp -q "$out/$name" "$feed_host:$feed_dir/.$name.tmp"
  done
  feed_ssh bash -s -- "$dir" "$feed_keep" "${send[@]}" <<'EOF'
set -eu
cd "$1"
keep=$2
shift 2
for f; do mv -f ".$f.tmp" "$f"; done
mv -f .latest-mac.yml.tmp latest-mac.yml
latest=$(sed -n 's/^version: *//p' latest-mac.yml | tr -d "\"'")
ls -1 | sed -n 's/^r1-code-\([0-9][0-9.]*\)-.*/\1/p' | sort -u -r -V | tail -n +$((keep + 1)) |
  while IFS= read -r version; do
    [ "$version" = "$latest" ] || rm -f -- "r1-code-$version-"*
  done
EOF
}

# The version the feed serves over HTTPS, and the one the feed host keeps
# when they differ, so a missing `tailscale serve` shows.
feed_status() {
  [ -n "$feed_host" ] || {
    echo none
    return
  }
  local url served kept
  kept=$(ssh -o BatchMode=yes -o ConnectTimeout=5 "$feed_host" \
    "cat $(printf '%q' "$feed_dir")/latest-mac.yml" 2>/dev/null | yml_version) || true
  if ! url=$(resolve_feed_url 2>/dev/null); then
    echo "${kept:-unknown} on $feed_host; the feed URL is unknown"
  elif served=$(served_version "$url") && [ -n "$served" ]; then
    if [ -z "$kept" ] || [ "$kept" = "$served" ]; then
      echo "$served ($url)"
    else
      echo "$served ($url), but $feed_host keeps $kept"
    fi
  else
    echo "${kept:-unknown} on $feed_host, but $url does not serve it; see tailscale serve in docs/guides/r1hn.md"
  fi
}

# A clean worktree of the revision $1 for the desktop build, apart from the
# releases the service runs, with its dependencies installed as a release's
# are. Worktrees of earlier builds go first.
desktop_worktree() {
  local dir=$desktop_builds/${1:0:12} old
  for old in "$desktop_builds"/*; do
    if [ -e "$old" ]; then remove_release "$old"; fi
  done
  git -C "$repo" worktree prune
  mkdir -p "$desktop_builds"
  git -C "$repo" worktree add --quiet --detach "$dir" "$1"
  (cd "$dir" && pnpm install --frozen-lockfile)
}

# Build the desktop app of $1 in its own worktree and, with $2 = true,
# install it into /Applications. With $3 = true (no --allow-unsigned) the
# build must be Developer ID signed and notarized and is published to the
# feed; $4 = true (--force) publishes a revision off origin/main or a version
# that is not newer than the feed's.
desktop() {
  local rev=$1 install=$2 publish=$3 force=$4 short=${1:0:12} src out url file version served
  local build_args build_script
  build_script=$(git -C "$repo" show "$rev:scripts/build-desktop-mac.sh" 2>/dev/null) || true
  [[ $build_script == *--out* ]] ||
    die "$short has no scripts/build-desktop-mac.sh with --out; build a newer revision"
  if [ "$publish" = true ]; then
    [[ $build_script == *--require-developer-id* ]] ||
      die "$short's build-desktop-mac.sh cannot require a Developer ID; build a newer revision (--allow-unsigned builds it without publishing)"
    if [ "$force" != true ] && ! git -C "$repo" merge-base --is-ancestor "$rev" origin/main 2>/dev/null; then
      die "$short is not on origin/main; the feed takes main's builds only (--force publishes it anyway)"
    fi
  fi
  url=$(resolve_feed_url)
  if [ "$publish" = true ]; then require_served "$url"; fi
  if [ "$install" = true ] && pgrep -f "/$app_name/Contents/MacOS/" >/dev/null; then
    die "quit $app_name before installing it"
  fi
  src=$desktop_builds/$short
  desktop_worktree "$rev"
  out=$root/desktop-out/$short
  rm -rf "$root/desktop-out"
  mkdir -p "$out"
  build_args=(--feed-url "$url" --out "$out")
  [ "$install" = true ] || build_args+=(--no-install)
  [ "$publish" = false ] || build_args+=(--require-developer-id)
  say "building the desktop app of $short for $url"
  (cd "$src" && bash scripts/build-desktop-mac.sh "${build_args[@]}") ||
    die "the desktop build of $short failed; $src is kept for inspection"
  remove_release "$src"
  git -C "$repo" worktree prune
  for file in latest-mac.yml 'r1-code-*.zip' 'r1-code-*.zip.blockmap' 'r1-code-*.dmg'; do
    [ -n "$(find "$out" -maxdepth 1 -name "$file" -print -quit)" ] ||
      die "the desktop build left no $file in $out"
  done
  if [ "$publish" = false ]; then
    say "built $short without requiring a Developer ID; --allow-unsigned builds are not published"
    return 0
  fi
  version=$(yml_version <"$out/latest-mac.yml")
  [ -n "$version" ] || die "$out/latest-mac.yml names no version"
  say "publishing $version to $feed_host:$feed_dir"
  publish_feed "$out" "$version" "$force"
  served=$(served_version "$url") || true
  [ "$served" = "$version" ] ||
    die "published $version, but ${url}latest-mac.yml serves ${served:-nothing}; check tailscale serve on $feed_host"
  say "the feed serves $version at $url"
}

status() {
  echo "host:     $(hostname -s)"
  echo "current:  $(describe "$current")"
  echo "previous: $(describe "$previous")"
  echo "pinned:   ${pin:0:12}"
  # shellcheck disable=SC2012 # release names are revisions
  echo "releases: $(ls -1t "$releases" 2>/dev/null | tr '\n' ' ')"
  echo "serving:  $(serving_version || echo 'not answering')"
  echo "feed:     $(feed_status)"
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
  local mode=deploy here=true hosts=() checkout="" rev="" forward=() install=false
  local publish=true force=false restore=false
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
    --restore-db) restore=true ;;
    --status) mode=status ;;
    --desktop) mode=desktop ;;
    --install) install=true ;;
    --allow-unsigned) publish=false ;;
    --force) force=true ;;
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
  if { [ -n "$checkout" ] && [ -n "$rev" ]; } ||
    { [ "$mode" != desktop ] && { [ "$install" = true ] || [ "$publish" = false ] || [ "$force" = true ]; }; } ||
    { [ "$publish" = false ] && [ "$force" = true ]; } ||
    { [ "$restore" = true ] && [ "$mode" != rollback ]; } ||
    { [ "$mode" = desktop ] && { [ "$here" = false ] || [ ${#hosts[@]} -gt 0 ]; }; }; then
    usage >&2
    return 2
  fi
  if [ "$mode" = desktop ]; then
    [ "$(uname -s)" = Darwin ] || die "--desktop builds the macOS app; run it on a Mac"
    [ -n "$feed_host" ] || die "no feed host; set dotfiles.r1hn.serve.desktopFeed.host"
  fi

  case $mode in
  status) forward=(--status) ;;
  rollback)
    forward=(--rollback)
    if [ "$restore" = true ]; then forward+=(--restore-db); fi
    ;;
  deploy | desktop)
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
      rollback "$restore"
      ;;
    deploy | desktop)
      lock
      ensure_repo
      if [ -n "$checkout" ]; then
        git -C "$repo" fetch --quiet "$checkout" HEAD
      fi
      rev=$(resolve_rev "${rev:-$pin}")
      if [ "$mode" = desktop ]; then
        desktop "$rev" "$install" "$publish" "$force"
      else
        deploy "$rev"
      fi
      ;;
    esac
  fi
  local host
  for host in "${hosts[@]}"; do
    on_peer "$host" "${forward[@]}"
  done
}

main "$@"
