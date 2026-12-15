# shellcheck shell=bash
# Pull a small local verification window of age-encrypted r1-chat backups onto
# macOS and verify that the newest archive decrypts with the local private key.
# Bulk 30-day archive retention lives on homelab.
#
# Configuration comes from ~/.config/r1-chat/backup-pull.env:
#   R1CHAT_BACKUP_HOST=<ssh host alias>
#   R1CHAT_BACKUP_DEPLOY=<path of the deploy directory on that host>
#   R1CHAT_BACKUP_DEST=$HOME/Backups/r1-chat           (optional)
#   R1CHAT_BACKUP_KEEP_LOCAL=3                         (optional; local Mac window)
#   R1CHAT_BACKUP_KEEP_REMOTE=30                       (optional; homelab retention)
#   R1CHAT_BACKUP_TRIGGER_REMOTE=auto                  (optional; auto|1|0)
#   R1CHAT_BACKUP_FRESH_HOURS=12                       (optional; auto skip threshold)
#   R1CHAT_BACKUP_SSH_KEY=$HOME/.config/r1-chat/backup-ssh-key  (optional unattended key)
#   R1CHAT_BACKUP_KEY=$HOME/.config/r1-chat/backup-key          (optional age private key)
set -euo pipefail

env_file="${R1CHAT_BACKUP_PULL_ENV_FILE:-$HOME/.config/r1-chat/backup-pull.env}"
if [ ! -f "$env_file" ]; then
  echo "r1-chat-backup-pull: $env_file is missing; nothing to do" >&2
  exit 0
fi
# shellcheck disable=SC1090
. "$env_file"

host=${R1CHAT_BACKUP_HOST:?set R1CHAT_BACKUP_HOST in $env_file}
deploy=${R1CHAT_BACKUP_DEPLOY:?set R1CHAT_BACKUP_DEPLOY in $env_file}
dest=${R1CHAT_BACKUP_DEST:-$HOME/Backups/r1-chat}
keep=${R1CHAT_BACKUP_KEEP_LOCAL:-3}
keep_remote=${R1CHAT_BACKUP_KEEP_REMOTE:-30}
trigger_remote=${R1CHAT_BACKUP_TRIGGER_REMOTE:-auto}
fresh_hours=${R1CHAT_BACKUP_FRESH_HOURS:-12}
key=${R1CHAT_BACKUP_KEY:-$HOME/.config/r1-chat/backup-key}
default_ssh_key="$HOME/.config/r1-chat/backup-ssh-key"
ssh_key=""

if ! [[ $keep =~ ^[1-9][0-9]*$ ]]; then
  echo "r1-chat-backup-pull: R1CHAT_BACKUP_KEEP_LOCAL must be a positive integer (got: $keep)" >&2
  exit 1
fi
if ! [[ $keep_remote =~ ^[1-9][0-9]*$ ]]; then
  echo "r1-chat-backup-pull: R1CHAT_BACKUP_KEEP_REMOTE must be a positive integer (got: $keep_remote)" >&2
  exit 1
fi
if ! [[ $fresh_hours =~ ^[0-9]+$ ]]; then
  echo "r1-chat-backup-pull: R1CHAT_BACKUP_FRESH_HOURS must be a non-negative integer (got: $fresh_hours)" >&2
  exit 1
fi

if [ -n "${R1CHAT_BACKUP_SSH_KEY-}" ]; then
  ssh_key="$R1CHAT_BACKUP_SSH_KEY"
  if [ ! -f "$ssh_key" ]; then
    echo "r1-chat-backup-pull: configured R1CHAT_BACKUP_SSH_KEY not found: $ssh_key" >&2
    exit 1
  fi
elif [ -f "$default_ssh_key" ]; then
  ssh_key="$default_ssh_key"
fi

if [ ! -f "$key" ]; then
  echo "r1-chat-backup-pull: no private key at $key" >&2
  exit 1
fi

umask 077
install -d -m 700 "$dest"

work_dir=$(mktemp -d "${TMPDIR:-/tmp}/r1-chat-backup-pull.XXXXXX")
cleanup() {
  rm -rf "$work_dir"
}
trap cleanup EXIT

ssh_opts=(-o BatchMode=yes)
use_unattended_key=0
if [ -n "$ssh_key" ]; then
  # Dedicated unattended key avoids failing when the desktop 1Password SSH agent is locked.
  ssh_opts+=(-o IdentityAgent=none -o IdentitiesOnly=yes -i "$ssh_key")
  use_unattended_key=1
fi

run_ssh() {
  local status=0
  if [ "$use_unattended_key" = 1 ]; then
    env -u SSH_AUTH_SOCK ssh "${ssh_opts[@]}" -- "$@" || status=$?
  else
    ssh "${ssh_opts[@]}" -- "$@" || status=$?
  fi
  if [ "$status" -ne 0 ] && [ "$use_unattended_key" = 0 ]; then
    echo "r1-chat-backup-pull: SSH failed without a dedicated unattended key; configure $default_ssh_key or R1CHAT_BACKUP_SSH_KEY to avoid locked desktop SSH agent failures" >&2
  fi
  return "$status"
}

rsh_wrapper="$work_dir/rsh.sh"
{
  printf '#!%s\n' "${BASH:-/bin/bash}"
  if [ "$use_unattended_key" = 1 ]; then
    printf 'exec env -u SSH_AUTH_SOCK ssh'
  else
    printf 'exec ssh'
  fi
  for opt in "${ssh_opts[@]}"; do
    printf ' %q' "$opt"
  done
  printf ' "$@"\n'
} >"$rsh_wrapper"
chmod 700 "$rsh_wrapper"

should_trigger=0
case "$trigger_remote" in
1 | true | always)
  should_trigger=1
  ;;
0 | false | never)
  should_trigger=0
  ;;
auto)
  # Skip creating a duplicate backup when homelab's scheduled backup already ran recently.
  remote_age=$(run_ssh "$host" \
    "newest=\$(find $(printf '%q' "$deploy/backups") -maxdepth 1 -name '*.tar.age' 2>/dev/null | sort | tail -n 1); if [ -n \"\$newest\" ]; then now=\$(date +%s); ts=\$(stat -c %Y \"\$newest\" 2>/dev/null || stat -f %m \"\$newest\"); echo \$((now - ts)); fi")
  if [[ $remote_age =~ ^[0-9]+$ ]] && [ "$remote_age" -lt $((fresh_hours * 3600)) ]; then
    should_trigger=0
  else
    should_trigger=1
  fi
  ;;
*)
  echo "r1-chat-backup-pull: unknown R1CHAT_BACKUP_TRIGGER_REMOTE: $trigger_remote (expected auto, 1, or 0)" >&2
  exit 1
  ;;
esac

if [ "$should_trigger" = 1 ]; then
  # Prefer homelab's r1-chat-backup (disk-staged, avoids /dev/shm overflow) and
  # keep 30-day retention on homelab even when falling back to deploy/bin/backup.
  deploy_q=$(printf '%q' "$deploy")
  tmpdir_q=$(printf '%q' "$deploy/backups")
  # shellcheck disable=SC2029 # paths and retention are intentionally expanded on this side
  run_ssh "$host" "PATH=\"\$HOME/.nix-profile/bin:/etc/profiles/per-user/\$USER/bin:\$PATH\"; if command -v r1-chat-backup >/dev/null 2>&1; then R1CHAT_BACKUP_DEPLOY=$deploy_q R1CHAT_BACKUP_KEEP=$keep_remote R1CHAT_BACKUP_TMPDIR=$tmpdir_q r1-chat-backup >/dev/null; else cd $deploy_q && R1CHAT_BACKUP_KEEP=$keep_remote R1CHAT_BACKUP_TMPDIR=$tmpdir_q bin/backup >/dev/null; fi"
fi

# Pull only the newest $keep encrypted archives so macOS never downloads all 30
# long-term archives stored on homelab.
files_list="$work_dir/files.txt"
# shellcheck disable=SC2029
run_ssh "$host" "find $(printf '%q' "$deploy/backups") -maxdepth 1 -name '*.tar.age' | sort | tail -n $keep | while IFS= read -r p; do basename -- \"\$p\"; done" >"$files_list"

if [ ! -s "$files_list" ]; then
  echo "r1-chat-backup-pull: no remote backups found in $host:$deploy/backups" >&2
  exit 1
fi

rsync -a --chmod=F600 --files-from="$files_list" -e "$rsh_wrapper" "$host:$deploy/backups/" "$dest/"

# The newest one must decrypt and list as a tar archive.
newest=$(find "$dest" -maxdepth 1 -name '*.tar.age' | sort | tail -n 1)
if [ -z "$newest" ]; then
  echo "r1-chat-backup-pull: no backup in $dest" >&2
  exit 1
fi
entries=$(age -d -i "$key" "$newest" | tar -tf - | wc -l | tr -d '[:space:]')
echo "r1-chat-backup-pull: $newest decrypts ($entries entries)"

mapfile -t local_archives < <(find "$dest" -maxdepth 1 -name '*.tar.age' | sort)
if [ "${#local_archives[@]}" -gt "$keep" ]; then
  remove_count=$((${#local_archives[@]} - keep))
  for file in "${local_archives[@]:0:remove_count}"; do
    rm -f "$file"
  done
fi
