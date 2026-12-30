# browser-tank

Isolated headless Google Chrome Stable container for homelab (Ubuntu Server / headless Ubuntu 26.04) with persistent profile storage, Chrome DevTools Protocol (CDP), and noVNC web view for mobile live viewing and manual 2FA/CAPTCHA intervention.

## Architecture

- Base image: `debian:bookworm-slim` with official Google Chrome Stable (`google-chrome-stable_current_amd64.deb`, so Google Search is default and codecs/site compatibility match desktop Chrome on headless Ubuntu 26.04 Docker hosts)
- Virtual display: `Xvfb` (`:99`, default `1440x900x24`) + `fluxbox`
- Remote inspection/automation: Google Chrome Stable CDP on `127.0.0.1:9222` (forwarded via `socat` on container port `9223`)
- Human intervention UI: `x11vnc` (loopback-only inside the container on `127.0.0.1:5900`) + `websockify` / `noVNC` on port `6080`
- Persistent state: named Docker volume `browser-profile` mounted at `/home/browser/.config/chromium` (stale `SingletonLock`, `SingletonSocket`, and `SingletonCookie` files are cleaned on startup before launching Chrome)

## Quick Start

```bash
cd server/browser-tank
docker compose up -d --build
```

Verify the CDP endpoint locally:

```bash
curl -fsS http://127.0.0.1:9222/json/version
```

Open noVNC for live view or 2FA/CAPTCHA intervention:

- Local: `http://127.0.0.1:6080/vnc.html?resize=scale`
- Over Tailscale (recommended): expose `127.0.0.1:6080` via `tailscale serve` so Tailscale handles TLS and identity:

```bash
tailscale serve --bg --https=8452 http://127.0.0.1:6080
```

Alternatively, bind Docker directly to the host's Tailscale IP:

```bash
BROWSER_TANK_BIND_IP="$(tailscale ip -4)" docker compose up -d
```

## Security Model

- Loopback-by-default port binding (`127.0.0.1`); never set `BROWSER_TANK_BIND_IP=0.0.0.0`
- Runs as non-root user `browser` (`uid=1000`, `gid=1000`)
- Hardened container runtime: `cap_drop: [ALL]`, `no-new-privileges:true`, `init: true`, `pids_limit: 512`, `mem_limit: 4g`, `cpus: "2.0"`, `shm_size: 2gb`
- Container isolation replaces Chrome's internal userns sandbox (`--no-sandbox`) while `cap_drop: [ALL]` is active
- No plaintext secrets in `docker-compose.yml`; to require a VNC password when binding to a Tailscale IP, generate a password file outside Git and mount it read-only:

```bash
mkdir -p secrets && chmod 700 secrets
x11vnc -storepasswd secrets/vnc_passwd
chmod 600 secrets/vnc_passwd
```

Then uncomment the `VNC_PASSWD_FILE` environment variable and volume mount in `docker-compose.yml` and restart the container.
