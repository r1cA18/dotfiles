#!/usr/bin/env bash
set -euo pipefail

export DISPLAY=":99"
width="${SCREEN_WIDTH:-1440}"
height="${SCREEN_HEIGHT:-900}"
start_url="${START_URL:-about:blank}"
cdp_allow_origins="${CDP_ALLOW_ORIGINS:-http://127.0.0.1:9222,http://localhost:9222}"

pids=()

cleanup() {
  local pid
  for pid in "${pids[@]}"; do
    kill "$pid" 2>/dev/null || true
  done
  wait 2>/dev/null || true
}
trap cleanup TERM INT EXIT

Xvfb "$DISPLAY" -screen 0 "${width}x${height}x24" -nolisten tcp -ac &
pids+=("$!")

for _ in $(seq 1 50); do
  if [ -S /tmp/.X11-unix/X99 ]; then
    break
  fi
  sleep 0.1
done

if [ ! -S /tmp/.X11-unix/X99 ]; then
  echo "browser-tank: Xvfb failed to start on $DISPLAY" >&2
  exit 1
fi

fluxbox >/dev/null 2>&1 &
pids+=("$!")

vnc_args=(
  -display "$DISPLAY"
  -localhost
  -rfbport 5900
  -forever
  -shared
  -noxdamage
)

if [ -n "${VNC_PASSWD_FILE-}" ]; then
  if [ ! -r "$VNC_PASSWD_FILE" ]; then
    echo "browser-tank: VNC_PASSWD_FILE is not readable: $VNC_PASSWD_FILE" >&2
    exit 1
  fi
  vnc_args+=(-rfbauth "$VNC_PASSWD_FILE")
else
  vnc_args+=(-nopw)
fi

x11vnc "${vnc_args[@]}" >/dev/null 2>&1 &
pids+=("$!")

websockify --web=/usr/share/novnc 0.0.0.0:6080 127.0.0.1:5900 >/dev/null 2>&1 &
pids+=("$!")

# Google Chrome binds CDP to loopback; socat forwards container-network port 9223
# to 127.0.0.1:9222 while Docker publishes 9223 only on loopback/Tailscale.
socat TCP-LISTEN:9223,bind=0.0.0.0,fork,reuseaddr TCP:127.0.0.1:9222 &
pids+=("$!")

profile_dir="/home/browser/.config/chromium"
rm -f \
  "${profile_dir}/SingletonLock" \
  "${profile_dir}/SingletonSocket" \
  "${profile_dir}/SingletonCookie"

google-chrome-stable \
  --no-sandbox \
  --disable-dev-shm-usage \
  --disable-gpu \
  --no-first-run \
  --no-default-browser-check \
  --start-maximized \
  --user-data-dir="$profile_dir" \
  --remote-debugging-address=127.0.0.1 \
  --remote-debugging-port=9222 \
  --remote-allow-origins="$cdp_allow_origins" \
  "$start_url" &
chrome_pid=$!
pids+=("$chrome_pid")

wait "$chrome_pid"
