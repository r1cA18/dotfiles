# shellcheck shell=bash
# Remote power and Sunshine Web UI helper for the Windows gaming PC (rwc).
# Reads the wired NIC MAC from $RWC_MAC or ~/.config/rwc/mac so hardware
# addresses stay out of this public repository.

usage() {
  cat >&2 <<'EOF'
usage: rwc-power <command> [options]

commands:
  wake [--local] [--wait]  Send Wake-on-LAN magic packet (via homelab when remote)
  sleep                    Put rwc into S3 sleep over SSH
  shutdown                 Shut down rwc cleanly over SSH
  status                   Check Tailscale and SSH reachability
  sunshine-ui [port]       Forward Sunshine Web UI to https://127.0.0.1:<port> (default 47990)
EOF
}

read_config_value() {
  local file="$1"
  if [[ -f $file ]]; then
    awk '!/^[[:space:]]*(#|$)/ { gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print; exit }' "$file"
  fi
}

send_wol() {
  local local_only="$1"
  local broadcast="$2"
  local mac="$3"
  local host_full host_short

  host_full="$(uname -n)"
  host_short="${host_full%%.*}"

  if [[ $local_only -eq 0 && $host_short != "homelab" ]]; then
    if ssh -o ConnectTimeout=5 -o BatchMode=yes homelab -- wakeonlan -i "$broadcast" "$mac"; then
      return 0
    fi
    echo "rwc-power: homelab relay failed; falling back to local LAN broadcast" >&2
  fi
  wakeonlan -i "$broadcast" "$mac"
}

cmd_wake() {
  local local_only=0
  local wait_ready=0
  local mac broadcast

  while [[ $# -gt 0 ]]; do
    case "$1" in
    --local) local_only=1 ;;
    --wait) wait_ready=1 ;;
    *)
      echo "rwc-power wake: unknown option: $1" >&2
      exit 2
      ;;
    esac
    shift
  done

  mac="${RWC_MAC:-$(read_config_value "$HOME/.config/rwc/mac")}"
  if [[ -z $mac ]]; then
    echo "rwc-power: MAC address not set. Put it in ~/.config/rwc/mac or set RWC_MAC." >&2
    exit 1
  fi
  broadcast="${RWC_BROADCAST:-$(read_config_value "$HOME/.config/rwc/broadcast")}"
  broadcast="${broadcast:-192.168.0.255}"

  send_wol "$local_only" "$broadcast" "$mac"

  if [[ $wait_ready -eq 1 ]]; then
    local _
    for _ in $(seq 1 30); do
      if timeout 4 ssh -o ConnectTimeout=2 -o BatchMode=yes rwc hostname >/dev/null 2>&1; then
        echo "rwc is up"
        return 0
      fi
      sleep 2
    done
    echo "rwc-power: timed out waiting for SSH on rwc" >&2
    exit 1
  fi
}

cmd_sleep() {
  ssh -o ConnectTimeout=5 -o BatchMode=yes rwc \
    'powershell -NoProfile -Command "Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.Application]::SetSuspendState([System.Windows.Forms.PowerState]::Suspend, $false, $false) | Out-Null"'
}

cmd_shutdown() {
  ssh -o ConnectTimeout=5 -o BatchMode=yes rwc 'shutdown /s /t 0'
}

cmd_status() {
  if command -v tailscale >/dev/null 2>&1; then
    tailscale status 2>/dev/null | grep -E '(^|[[:space:]])rwc([[:space:]]|$)' || true
  fi
  if timeout 4 ssh -o ConnectTimeout=2 -o BatchMode=yes rwc hostname >/dev/null 2>&1; then
    echo "ssh: reachable"
  else
    echo "ssh: unreachable"
    exit 1
  fi
}

cmd_sunshine_ui() {
  local port="${1:-47990}"
  echo "Forwarding Sunshine Web UI to https://127.0.0.1:$port (Ctrl-C to stop)" >&2
  exec ssh -N -L "127.0.0.1:$port:127.0.0.1:47990" rwc
}

cmd="${1:-help}"
shift || true

case "$cmd" in
wake) cmd_wake "$@" ;;
sleep) cmd_sleep ;;
shutdown) cmd_shutdown ;;
status) cmd_status ;;
sunshine-ui) cmd_sunshine_ui "$@" ;;
help | -h | --help) usage ;;
*)
  echo "rwc-power: unknown command: $cmd" >&2
  usage
  exit 2
  ;;
esac
