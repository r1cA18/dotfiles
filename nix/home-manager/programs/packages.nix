{
  pkgs,
  lib,
  ...
}:
let
  inherit (pkgs.stdenv.hostPlatform) isDarwin;
  agentSkillPath = pkgs.writeShellApplication {
    name = "agent-skill-path";
    text = ''
      set -euo pipefail

      if [ "$#" -lt 1 ]; then
        echo "usage: agent-skill-path <skill-name> [relative/path]" >&2
        exit 64
      fi

      skill_name="$1"
      shift
      relative_path="''${1-}"

      declare -a roots=()

      if [ -n "''${AGENT_SKILLS_DIR:-}" ]; then
        roots+=("''${AGENT_SKILLS_DIR}")
      fi
      if [ -n "''${CLAUDE_CONFIG_DIR:-}" ]; then
        roots+=("''${CLAUDE_CONFIG_DIR}/skills")
      fi
      if [ -n "''${CODEX_HOME:-}" ]; then
        roots+=("''${CODEX_HOME}/skills")
      fi

      roots+=(
        "$HOME/.claude/skills"
        "$HOME/.codex/skills"
      )

      for root in "''${roots[@]}"; do
        candidate="$root/$skill_name"
        if [ -e "$candidate" ]; then
          if [ -n "$relative_path" ]; then
            printf '%s\n' "$candidate/$relative_path"
          else
            printf '%s\n' "$candidate"
          fi
          exit 0
        fi
      done

      echo "agent-skill-path: skill not found: $skill_name" >&2
      exit 1
    '';
  };

  # Jev (TypeSafe System One) CLI wrapper.
  # The API key is never embedded; it is injected by 1Password `op run`.
  jev = pkgs.writeShellApplication {
    name = "jev";
    runtimeInputs = [
      pkgs._1password-cli
      pkgs.python3
      agentSkillPath
    ];
    text = ''
      set -euo pipefail
      env_file="''${OP_ENV_FILE:-$HOME/.config/op/env/typesafe.env}"
      if [[ ! -f "$env_file" ]]; then
        echo "error: 1Password env file not found: $env_file" >&2
        echo "Create it with: TYPESAFE_API_KEY=op://<vault>/<item>/<field>" >&2
        exit 1
      fi
      if ! command -v op >/dev/null 2>&1; then
        echo "error: 1Password CLI (op) is not installed" >&2
        exit 1
      fi
      script_path="$(agent-skill-path op-api-keys scripts/jev.py)"
      exec op run --env-file "$env_file" -- python3 "$script_path" "$@"
    '';
  };

  # with-asc CMD...: run CMD with the App Store Connect API key from
  # 1Password. The .p8 is written to a private temporary directory for the
  # command only (altool, fastlane and xcodebuild read a file) and removed
  # when it ends; nothing stays on disk.
  withAsc = pkgs.writeShellApplication {
    name = "with-asc";
    runtimeInputs = [ pkgs._1password-cli ];
    text = ''
      set -euo pipefail
      if [[ $# -eq 0 ]]; then
        echo "usage: with-asc COMMAND [ARG]..." >&2
        exit 2
      fi
      key_id=TS7BN66278
      item="op://Personal/apple-asc-api-personal-$key_id"
      dir="$(mktemp -d)"
      trap 'rm -rf "$dir"' EXIT
      chmod 700 "$dir"
      op read --account my --no-newline --out-file "$dir/AuthKey_$key_id.p8" "$item/AuthKey_$key_id.p8" >/dev/null
      chmod 600 "$dir/AuthKey_$key_id.p8"
      APP_STORE_CONNECT_API_KEY_ISSUER_ID="$(op read --account my --no-newline "$item/Issuer ID")"
      export APP_STORE_CONNECT_API_KEY_ISSUER_ID
      export APP_STORE_CONNECT_API_KEY_KEY_ID="$key_id"
      export APP_STORE_CONNECT_API_KEY_PATH="$dir/AuthKey_$key_id.p8"
      export APP_STORE_CONNECT_API_KEY_KEY_FILEPATH="$dir/AuthKey_$key_id.p8"
      export API_PRIVATE_KEYS_DIR="$dir"
      "$@"
    '';
  };

  # References (never values) for `op run --env-file`. Item names follow
  # <vendor>-<service>-<purpose>[-<id>]; docs/guides/1password.md.
  opEnvFiles = {
    "typesafe.env" = "TYPESAFE_API_KEY=op://Personal/typesafe-api-personal/password";
    "mistral.env" = "MISTRAL_API_KEY=op://Personal/mistral-api-personal/password";
    "firecrawl.env" = "FIRECRAWL_API_KEY=op://Personal/firecrawl-api-personal/credential";
    # Read with --account c-style (the clw alias).
    "claude-cstyle.env" = "ANTHROPIC_API_KEY=op://Employee/anthropic-api-cstyle/credential";
  };

  # GitHub release アプリ (Recordly 等) の version/hash を最新へ更新する。
  # 対象は nix/pkgs/github-apps.json レジストリで管理。ファイル書換のみで
  # commit/rebuild はしない (dot update が呼ぶ -> git diff 確認 -> dr)。
  updateGithubApps = pkgs.writeShellApplication {
    name = "dot-update-github-apps";
    runtimeInputs = with pkgs; [
      gh
      jq
      curl
      gnused
      coreutils
      nix
    ];
    text = ''
      repo_root="''${DOTFILES_DIR:-$HOME/dotfiles}"
      registry="$repo_root/nix/pkgs/github-apps.json"
      [ -f "$registry" ] || {
        echo "registry not found: $registry" >&2
        exit 1
      }

      changed=0
      for app in $(jq -r 'keys[]' "$registry"); do
        owner=$(jq -r --arg a "$app" '.[$a].owner' "$registry")
        repo=$(jq -r --arg a "$app" '.[$a].repo' "$registry")
        tmpl=$(jq -r --arg a "$app" '.[$a].assetTemplate' "$registry")
        strip=$(jq -r --arg a "$app" '.[$a].stripVPrefix' "$registry")
        nixfile="$repo_root/$(jq -r --arg a "$app" '.[$a].nixFile' "$registry")"

        tag=$(gh release view --repo "$owner/$repo" --json tagName -q .tagName 2>/dev/null) \
          || tag=$(curl -fsSL "https://api.github.com/repos/$owner/$repo/releases/latest" | jq -r .tag_name)

        if [ "$strip" = "true" ]; then version="''${tag#v}"; else version="$tag"; fi
        asset="''${tmpl//__VERSION__/$version}"
        url="https://github.com/$owner/$repo/releases/download/$tag/$asset"

        cur=$(sed -nE 's/^[[:space:]]*version = "([^"]+)";/\1/p' "$nixfile" | head -1)
        if [ "$cur" = "$version" ]; then
          echo "$app: up to date ($version)"
          continue
        fi

        echo "$app: $cur -> $version"
        hash=$(nix store prefetch-file --json "$url" | jq -r .hash)

        sed -i.bak -E \
          -e "s|^([[:space:]]*version = \")[^\"]+(\";)|\1$version\2|" \
          -e "s|^([[:space:]]*hash = \")[^\"]+(\";)|\1$hash\2|" \
          "$nixfile"
        rm -f "$nixfile.bak"
        changed=1
      done

      if [ "$changed" = "1" ]; then
        echo "github-apps updated; review 'git diff' then run dr."
      else
        echo "all github apps up to date."
      fi
    '';
  };

  # Claude Code (native) を managed-channel に従い更新する。dot update が呼ぶ。
  # claude-code.nix の activation が ~/.claude/managed-channel を書き出す。
  updateClaudeCode = pkgs.writeShellApplication {
    name = "dot-update-claude-code";
    runtimeInputs = with pkgs; [
      curl
      bash
    ];
    text = ''
      channel=$(cat "$HOME/.claude/managed-channel" 2>/dev/null || echo latest)
      if [ "$channel" = "latest" ]; then
        echo "[claude-code] updating to latest..."
        curl -fsSL https://claude.ai/install.sh | bash
      else
        echo "[claude-code] pinned to $channel; skipping (edit claudeChannel + dr to change)"
      fi
    '';
  };

  # ant (Claude Platform CLI) は Homebrew cask で入れ、login は Claude Code と
  # 分ける。Claude Code は ~/.config/anthropic の profile を、自分の login が
  # 無い config dir の fallback として黙って使い API 課金にするため。
  antCli = pkgs.writeShellApplication {
    name = "ant";
    text = ''
      export ANTHROPIC_CONFIG_DIR="''${ANTHROPIC_CONFIG_DIR:-''${XDG_CONFIG_HOME:-$HOME/.config}/anthropic-cli}"
      exec /opt/homebrew/bin/ant "$@"
    '';
  };

  # Remote power and Sunshine Web UI helper for the Windows gaming PC (rwc).
  # Reads the wired NIC MAC from $RWC_MAC or ~/.config/rwc/mac so hardware
  # addresses stay out of this public repository.
  rwcPower = pkgs.writeShellApplication {
    name = "rwc-power";
    runtimeInputs = [
      pkgs.openssh
      pkgs.wakeonlan
      pkgs.coreutils
    ];
    text = ''
      set -euo pipefail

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
        if [[ -f "$file" ]]; then
          awk '!/^[[:space:]]*(#|$)/ { gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print; exit }' "$file"
        fi
      }

      cmd="''${1:-help}"
      shift || true

      case "$cmd" in
        wake)
          local_only=0
          wait_ready=0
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

          mac="''${RWC_MAC:-$(read_config_value "$HOME/.config/rwc/mac")}"
          if [[ -z "$mac" ]]; then
            echo "rwc-power: MAC address not set. Put it in ~/.config/rwc/mac or set RWC_MAC." >&2
            exit 1
          fi
          broadcast="''${RWC_BROADCAST:-$(read_config_value "$HOME/.config/rwc/broadcast")}"
          broadcast="''${broadcast:-192.168.0.255}"
          host_short="$(hostname -s 2>/dev/null || hostname)"

          if [[ "$local_only" -eq 0 && "$host_short" != "homelab" ]]; then
            if ssh -o ConnectTimeout=5 -o BatchMode=yes homelab -- wakeonlan -i "$broadcast" "$mac"; then
              :
            else
              echo "rwc-power: homelab relay failed; falling back to local LAN broadcast" >&2
              wakeonlan -i "$broadcast" "$mac"
            fi
          else
            wakeonlan -i "$broadcast" "$mac"
          fi

          if [[ "$wait_ready" -eq 1 ]]; then
            for _ in $(seq 1 30); do
              if timeout 4 ssh -o ConnectTimeout=2 -o BatchMode=yes rwc hostname >/dev/null 2>&1; then
                echo "rwc is up"
                exit 0
              fi
              sleep 2
            done
            echo "rwc-power: timed out waiting for SSH on rwc" >&2
            exit 1
          fi
          ;;
        sleep)
          ssh -o ConnectTimeout=5 -o BatchMode=yes rwc \
            'powershell -NoProfile -Command "Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.Application]::SetSuspendState([System.Windows.Forms.PowerState]::Suspend, $false, $false) | Out-Null"'
          ;;
        shutdown)
          ssh -o ConnectTimeout=5 -o BatchMode=yes rwc 'shutdown /s /t 0'
          ;;
        status)
          if command -v tailscale >/dev/null 2>&1; then
            tailscale status 2>/dev/null | grep -E '(^|[[:space:]])rwc([[:space:]]|$)' || true
          fi
          if timeout 4 ssh -o ConnectTimeout=2 -o BatchMode=yes rwc hostname >/dev/null 2>&1; then
            echo "ssh: reachable"
          else
            echo "ssh: unreachable"
            exit 1
          fi
          ;;
        sunshine-ui)
          port="''${1:-47990}"
          echo "Forwarding Sunshine Web UI to https://127.0.0.1:$port (Ctrl-C to stop)" >&2
          exec ssh -N -L "127.0.0.1:$port:127.0.0.1:47990" rwc
          ;;
        help|-h|--help)
          usage
          ;;
        *)
          echo "rwc-power: unknown command: $cmd" >&2
          usage
          exit 2
          ;;
      esac
    '';
  };

  # 共通パッケージ (両OS)
  commonPackages =
    with pkgs;
    [
      # Development
      bun
      nodejs_22
      pnpm
      gemini-cli

      # Typesetting
      typst

      # CLI tools
      ast-grep
      bat
      bottom
      eza
      fzf
      ghq
      jq
      ripgrep
      fd
      cloudflared
      tmux
      ffmpeg
      wakeonlan
      rwcPower
      agent-browser
      agentSkillPath
      _1password-cli
      updateGithubApps
      updateClaudeCode

      # Research / media ingestion
      yt-dlp
      whisper-ctranslate2
      python313Packages.feedparser

      # API-key-wrapped tools (1Password-injected)
      jev
      withAsc
    ]
    ++ pkgs.lib.optionals (pkgs ? indexion) [
      pkgs.indexion
      pkgs.workspace
    ];

  darwinCliPackages = with pkgs; [
    antCli
    # dsh; started through `r1hn run --runtime dsh`
    deepseek-harness
    fastlane
    mas
    xcodegen
    # Expo's `expo run:ios` and `pod install` (r1 code mobile); without it
    # Expo installs CocoaPods through Homebrew on its own.
    cocoapods
    ollama
    tailscale
  ];

  darwinFontPackages = with pkgs; [
    nerd-fonts.jetbrains-mono
    plemoljp-nf
  ];

  darwinGuiPackages = with pkgs; [
    recordly-bin
  ];

  # Linux 専用パッケージ
  linuxPackages = with pkgs; [
    # ターミナル (Ghostty 等) で Nerd Font グリフを使うため
    nerd-fonts.jetbrains-mono
  ];

in
{
  home = {
    packages =
      commonPackages
      ++ (if isDarwin then darwinCliPackages else linuxPackages)
      ++ lib.optionals isDarwin darwinFontPackages
      ++ lib.optionals isDarwin darwinGuiPackages;
    sessionPath = [
      "$HOME/.local/bin"
    ];
    sessionVariables = {
      EDITOR = "nvim";
      # The personal 1Password account unless a command passes --account.
      OP_ACCOUNT = "my";
    };
    file = lib.mapAttrs' (
      name: line:
      lib.nameValuePair ".config/op/env/${name}" {
        text = line + "\n";
        # Replaces the hand-written files these took over.
        force = true;
      }
    ) opEnvFiles;
  };

  # op refuses a config directory others can read; the env files above
  # would otherwise leave it at the default mode.
  home.activation.opConfigMode = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
    if [ -d "$HOME/.config/op" ]; then
      chmod 700 "$HOME/.config/op"
    fi
  '';

  programs.direnv = {
    enable = true;
    nix-direnv.enable = true;
  };
}
