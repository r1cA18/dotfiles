# shellcheck shell=bash
# Create an age-encrypted r1-chat backup directly on homelab without staging
# plaintext dumps in /dev/shm, and keep 30 days of encrypted archives on disk.
#
# Configuration comes from ~/.config/r1-chat/backup.env (or environment):
#   R1CHAT_BACKUP_DEPLOY=<path of the r1-chat deploy directory>
#   R1CHAT_BACKUP_KEEP=30                              (optional)
#   R1CHAT_BACKUP_RECIPIENT=$HOME/.config/r1-chat/backup-recipient  (optional)
#   R1CHAT_BACKUP_TMPDIR=<on-disk staging parent>      (optional; defaults to $deploy/backups)
set -euo pipefail

env_file="${R1CHAT_BACKUP_ENV_FILE:-$HOME/.config/r1-chat/backup.env}"
if [ -f "$env_file" ]; then
  # Preserve explicit caller overrides while letting backup.env supply defaults.
  caller_deploy="${R1CHAT_BACKUP_DEPLOY-}"
  caller_keep="${R1CHAT_BACKUP_KEEP-}"
  caller_recipient="${R1CHAT_BACKUP_RECIPIENT-}"
  caller_tmpdir="${R1CHAT_BACKUP_TMPDIR-}"
  # shellcheck disable=SC1090
  . "$env_file"
  [ -n "$caller_deploy" ] && R1CHAT_BACKUP_DEPLOY="$caller_deploy"
  [ -n "$caller_keep" ] && R1CHAT_BACKUP_KEEP="$caller_keep"
  [ -n "$caller_recipient" ] && R1CHAT_BACKUP_RECIPIENT="$caller_recipient"
  [ -n "$caller_tmpdir" ] && R1CHAT_BACKUP_TMPDIR="$caller_tmpdir"
elif [ -z "${R1CHAT_BACKUP_DEPLOY-}" ]; then
  echo "r1-chat-backup: $env_file is missing and R1CHAT_BACKUP_DEPLOY is unset; nothing to do" >&2
  exit 0
fi

deploy=${R1CHAT_BACKUP_DEPLOY:?set R1CHAT_BACKUP_DEPLOY in $env_file}
keep=${R1CHAT_BACKUP_KEEP:-30}
recipient=${R1CHAT_BACKUP_RECIPIENT:-$HOME/.config/r1-chat/backup-recipient}
tmp_parent=${R1CHAT_BACKUP_TMPDIR:-$deploy/backups}

if ! [[ $keep =~ ^[1-9][0-9]*$ ]]; then
  echo "r1-chat-backup: R1CHAT_BACKUP_KEEP must be a positive integer (got: $keep)" >&2
  exit 1
fi

if [ ! -d "$deploy" ]; then
  echo "r1-chat-backup: deploy directory not found: $deploy" >&2
  exit 1
fi

cd "$deploy"
umask 077
mkdir -p backups "$tmp_parent"
chmod 700 backups

# Serialize concurrent runs (e.g. homelab 04:00 timer and macOS 04:30 pull).
if command -v flock >/dev/null 2>&1; then
  exec 9>"$deploy/backups/.backup.lock"
  flock -x 9
fi

# Delegate to deploy/bin/backup only when it supports an explicit on-disk
# staging directory (avoiding /dev/shm tmpfs quota overflow on large archives).
if [ -x "$deploy/bin/backup" ] && grep -q 'R1CHAT_BACKUP_TMPDIR' "$deploy/bin/backup" 2>/dev/null; then
  exec env \
    R1CHAT_BACKUP_KEEP="$keep" \
    R1CHAT_BACKUP_RECIPIENT="$recipient" \
    R1CHAT_BACKUP_TMPDIR="$tmp_parent" \
    "$deploy/bin/backup"
fi

if ! grep -q '^age1' "$recipient" 2>/dev/null; then
  echo "r1-chat-backup: no age public key in $recipient" >&2
  exit 1
fi

name=$(date -u +%Y%m%dT%H%M%SZ)
out="backups/$name.tar.age"
tmp=$(mktemp -d "$tmp_parent/.r1chat-backup.XXXXXX")
chmod 700 "$tmp"
cleanup() {
  rm -rf "$tmp" "$out.part"
}
trap cleanup EXIT
mkdir "$tmp/$name"

# Every database: Synapse, Discord and each bridge that has one.
dbs=$(docker compose exec -T postgres psql -U postgres -d postgres -At \
  -c "SELECT datname FROM pg_database WHERE datname = 'synapse' OR datname LIKE 'mautrix\_%' ORDER BY datname")
if [ -z "${dbs//[[:space:]]/}" ]; then
  echo "r1-chat-backup: no synapse or mautrix databases found; refusing to create empty backup" >&2
  exit 1
fi
for db in $dbs; do
  echo "r1-chat-backup: dumping $db" >&2
  docker compose exec -T postgres pg_dump -U postgres -Fc "$db" >"$tmp/$name/$db.dump"
done

echo "r1-chat-backup: archiving data/ without data/postgres" >&2
tar -C data --exclude=./postgres -czf "$tmp/$name/data.tar.gz" .

echo "r1-chat-backup: encrypting to $out" >&2
tar -C "$tmp" -cf - "$name" | age -R "$recipient" -o "$out.part"
mv "$out.part" "$out"
chmod 600 "$out"

# Keep the newest $keep encrypted backups (names sort chronologically).
mapfile -t archives < <(find backups -maxdepth 1 -name '*.tar.age' | sort)
if [ "${#archives[@]}" -gt "$keep" ]; then
  remove_count=$((${#archives[@]} - keep))
  for file in "${archives[@]:0:remove_count}"; do
    echo "r1-chat-backup: removing old $file" >&2
    rm -f "$file"
  done
fi

echo "r1-chat-backup: wrote $out" >&2
echo "$out"
