{
  config,
  pkgs,
  lib,
  username,
  ...
}:
let
  inherit (pkgs.stdenv.hostPlatform) isDarwin;
  # Hosts without r1hn (programs/r1hn.nix) start the official client directly.
  r1hnEnabled = config.dotfiles.r1hn.enable;

  generalAliases = {
    ll = {
      cmd = "eza -la --group-directories-first --icons=auto";
      desc = "List files with eza";
    };
    nv = {
      cmd = "nvim";
      desc = "Open Neovim";
    };
    gacm = {
      cmd = "git add -A && git commit -m";
      desc = "Add all + commit";
    };
  };

  nixCommonAliases = {
    nx = {
      cmd = "cd ~/dotfiles";
      desc = "Go to dotfiles";
    };
    dr = {
      cmd = "dot apply";
      desc = "Apply this host's config";
      help = "まず db でbuildを確認してから dr で適用してください。\n\n  db\n  dr\n\n${
        if isDarwin then "適用前の状態へ戻す場合: dot rollback" else "世代を確認する場合: dot generations"
      }";
    };
    db = {
      cmd = "dot build";
      desc = "Build this host's config";
    };
    ds = {
      cmd = "dot search";
      desc = "Search nixpkgs";
    };
    dg = {
      cmd = "dot clean";
      desc = "Clean old generations and store paths";
    };
    nd = {
      cmd = "nix develop";
      desc = "Enter nix develop shell";
    };
  };

  nixDarwinAliases = {
    dp = {
      cmd = "dot rollback";
      desc = "Rollback Darwin config";
    };
  };

  nixLinuxAliases = {
    dp = {
      cmd = "dot generations";
      desc = "List Home Manager generations";
    };
  };

  dirDarwinAliases = {
    dev = {
      cmd = "cd ~/Develop/";
      desc = "Go to Develop (use devg for picker)";
    };
    drive = {
      cmd = "cd ~/Library/CloudStorage/GoogleDrive-*/My\\ Drive/";
      desc = "Go to Google Drive";
    };
    storage = {
      cmd = "cd ~/Library/CloudStorage/GoogleDrive-*/My\\ Drive/Storage/";
      desc = "Go to Storage";
    };
    vault = {
      cmd = "cd ~/vault/";
      desc = "Go to Vault";
    };
    kosen = {
      cmd = "cd ~/Develop/github.com/r1cA18/kosen/5y/spring_semester/";
      desc = "Go to Kosen";
    };
    downloads = {
      cmd = "cd ~/Downloads/";
      desc = "Go to Downloads";
    };
  };

  dirLinuxAliases = {
    dev = {
      cmd = "cd ~/Develop/";
      desc = "Go to Develop (use devg for picker)";
    };
    vault = {
      cmd = "cd /home/${username}/vault/";
      desc = "Go to Vault";
    };
    downloads = {
      cmd = "cd ~/Downloads/";
      desc = "Go to Downloads";
    };
  };

  # Claude Code abbreviations.
  # All entries are zsh-abbr expansions: type the alias + space and the full
  # command appears inline before Enter. No custom functions, no -s/-w flag
  # interception — each variation gets its own abbr so the resolved command is
  # always visible.
  #
  # Accounts are chosen by r1hn (docs/guides/r1hn.md): cl picks the group from
  # the current directory or a picker and r1hn picks the account inside it.
  # Client arguments go after "--", e.g. `cl -- --resume`. The other entries
  # start the client directly with the default config directory.
  claudeAliases = {
    cl = {
      cmd = if r1hnEnabled then "r1hn run --runtime claude" else "claude";
      desc = "Start Claude Code in an r1hn group";
    };
    clw = {
      cmd = "op run --account c-style --no-masking --env-file ~/.config/op/env/claude-cstyle.env -- claude";
      desc = "Start Claude with work API key";
    };
    # session actions (primary account)
    clc = {
      cmd = "claude --continue";
      desc = "Continue last Claude session";
    };
    clcd = {
      cmd = "claude --continue --dangerously-skip-permissions";
      desc = "Continue Claude session without prompts";
    };
    clr = {
      cmd = "claude --resume";
      desc = "Resume Claude session from picker";
    };
    cld = {
      cmd = "claude --dangerously-skip-permissions";
      desc = "Start Claude without prompts";
    };
    clu = {
      cmd = "claude update";
      desc = "Check Claude updates";
    };
    cls = {
      cmd = "bunx ccusage";
      desc = "Show Claude usage (ccusage)";
    };
  };

  # Research / media ingestion aliases.
  researchAliases = {
    yt-sub = {
      cmd = "yt-dlp --write-subs --sub-langs 'ja.*,en.*' --convert-subs srt --skip-download -o '%(title)s.%(ext)s'";
      desc = "Download YouTube subtitles (manual/auto) to SRT";
      help = "Usage: yt-sub <URL>";
    };
    yt-auto-sub = {
      cmd = "yt-dlp --write-auto-subs --sub-langs 'ja.*,en.*' --convert-subs srt --skip-download -o '%(title)s.%(ext)s'";
      desc = "Download YouTube auto-generated subtitles to SRT";
      help = "Usage: yt-auto-sub <URL>";
    };
    yt-transcribe = {
      cmd = "yt-dlp -x --audio-format mp3 -o - '$1' | whisper-ctranslate2 --model large-v3-turbo --language Japanese -";
      desc = "Transcribe YouTube audio with whisper-ctranslate2";
      help = "Usage: yt-transcribe <URL> [whisper-args]";
    };
    masao-feeds = {
      cmd = "agent-skill-path masao-research scripts/masao-feeds.py";
      desc = "List recent posts from まさお's YouTube/note/Zenn feeds";
      help = "Usage: masao-feeds [--limit N]";
    };
    jev = {
      cmd = "jev";
      desc = "Run Jev (TypeSafe System One) CLI with 1Password-injected API key";
      help = "Usage: jev models | jev ask <state> --noul/--choice/--score ...";
    };
  };

  # Codex abbreviations (primary account). Named model layers are loaded from
  # the default CODEX_HOME as heavy.config.toml / spark.config.toml.
  # cx goes through r1hn like cl; client arguments go after "--".
  codexAliases = {
    cx = {
      cmd = if r1hnEnabled then "r1hn run --runtime codex" else "codex";
      desc = "Start Codex in an r1hn group";
    };
    cxh = {
      cmd = "codex --profile heavy";
      desc = "Start Codex with heavy profile (gpt-5.5 high)";
    };
    cxsp = {
      cmd = "codex --profile spark";
      desc = "Start Codex with spark profile";
    };
    cxc = {
      cmd = "codex resume --last";
      desc = "Continue last Codex session";
    };
    cxcd = {
      cmd = "codex resume --last --dangerously-bypass-approvals-and-sandbox";
      desc = "Continue Codex without prompts";
    };
    cxr = {
      cmd = "codex resume";
      desc = "Resume Codex session from picker";
    };
    cxf = {
      cmd = "codex fork --last";
      desc = "Fork last Codex session";
    };
    cxd = {
      cmd = "codex --dangerously-bypass-approvals-and-sandbox";
      desc = "Start Codex without prompts";
    };
    cxa = {
      cmd = "codex --full-auto";
      desc = "Run Codex full-auto";
    };
    cxe = {
      cmd = "codex exec";
      desc = "Run Codex non-interactively";
    };
    cxrev = {
      cmd = "codex review";
      desc = "Run code review";
    };
    cxap = {
      cmd = "codex apply";
      desc = "Apply latest Codex diff";
    };
  };

  # Antigravity CLI through r1hn like cl and cx; client arguments go after "--".
  agyAliases = {
    ag = {
      cmd = if r1hnEnabled then "r1hn run --runtime agy" else "agy";
      desc = "Start Antigravity (agy) in an r1hn group";
    };
  };

  # Coding loops on r1hn's model gateway: the model is chosen by name,
  # never a provider or an account; loop arguments go after "--".
  loopAliases = lib.optionalAttrs r1hnEnabled {
    oc = {
      cmd = "r1hn loop opencode";
      desc = "Start OpenCode on the r1hn model gateway";
    };
  };

  workspaceAliases = {
    ws = {
      cmd = "workspace";
      desc = "Manage workspaces (init / clone / add / sync / status)";
      help = ''
        GitとBunで利用できます。配布先でNixは必須ではありません。

        作成とrepo追加:
          ws init ~/Workspaces/product
          cd ~/Workspaces/product
          ./ws add <repo-URL> web
          ./ws status
          ./ws codex

        共有workspaceの取得:
          ws clone <workspace-URL> ~/Workspaces/product
        wsがない環境:
          git clone <workspace-URL> product
          cd product
          ./ws sync

        親repoはrepos.jsonと共通指示を管理します。
        子repoのcommit・pullは各repoで行ってください。
        syncは不足repoを取得します。既存repoのpullは行いません。
        workspaceへの移動: wsg

        account groupの選択と保存 (r1hnが必要):
          ws profile codex
          ws profile claude
        設定確認: ws profile
        解除: ws profile codex --clear
        保存先は親repoの.git/configです。以後のws codex・ws claudeに適用します。
      '';
    };
  };

  # Executables do not become abbreviations. Keep them visible in h without
  # adding shell aliases that could shadow the real commands.
  dotCommands = {
    dot = {
      cmd = "dot <command>";
      desc = "Operate dotfiles (apply / build / update / rollback / clean ...)";
      help = "dotfilesの操作をまとめた実行fileです。subcommand一覧: dot help\n\n  dot apply\n  dot build\n  dot update\n  dot update help\n\ndot update は各段階を順に実行し失敗した段階があっても続行します。";
    };
    rwc-power = {
      cmd = "rwc-power <wake|sleep|shutdown|status|sunshine-ui>";
      desc = "Wake, sleep, shut down or open Sunshine UI on rwc";
      help = "Windows PC (rwc) の遠隔電源操作とSunshine Web UI転送。\n\n  rwc-power wake [--local] [--wait]\n  rwc-power sleep\n  rwc-power shutdown\n  rwc-power status\n  rwc-power sunshine-ui\n\nMACアドレスは ~/.config/rwc/mac に1行で保存します。詳細: docs/guides/windows.md";
    };
  };

  canonicalCommands = lib.optionalAttrs r1hnEnabled {
    r1hn = {
      cmd = "r1hn <command>";
      desc = "Run agents by account group and show usage";
      help = ''
        accountをgroupにまとめ、group内のaccountで公式clientを起動します。
          r1hn group list
          r1hn account list
          r1hn usage
          r1hn run --group <group> --runtime claude -- --resume
        cl / cx は r1hn run --runtime claude / codex の短縮形です。
        詳細: docs/guides/r1hn.md
      '';
    };
  };

  aliasOnlyDefs = {
    ".." = {
      cmd = "cd ..";
      desc = "Go up one directory";
    };
    "..." = {
      cmd = "cd ../..";
      desc = "Go up two directories";
    };
  };

  shellTools = {
    h = {
      cmd = "h [pattern]";
      desc = "Browse personal tool help (filter with an argument)";
      help = "h: 対話terminalで検索とpreviewを開きます。\nh workspace: 説明一覧を絞り込みます。\nh | less: 一覧を出力します。\nhp workspace: workspaceを検索した状態でpickerを開きます。\nhv ws: コマンドの展開先を確認します。\n\n選択したコマンドは実行されません。";
    };
    hp = {
      cmd = "hp [query]";
      desc = "Search help with fzf and preview usage examples";
    };
    hv = {
      cmd = "hv [pattern]";
      desc = "List command expansions";
    };
    devg = {
      cmd = "devg";
      desc = "Pick a development repository and change directory";
    };
    wsg = {
      cmd = "wsg [root]";
      desc = "Pick a workspace and change directory";
      help = "既定の探索先は ~/Workspaces です。\n  wsg\n  wsg /path/to/workspaces\n\nrepos.jsonがあるworkspaceを選択できます。\n子repo・.git・node_modulesの内部は探索しません。\nEscで移動を取り消します。";
    };
  };

  helpSections = [
    {
      title = "General";
      defs = generalAliases // aliasOnlyDefs;
    }
    {
      title = "Nix";
      defs = dotCommands // nixCommonAliases // (if isDarwin then nixDarwinAliases else nixLinuxAliases);
    }
    {
      title = "Directory";
      defs = (if isDarwin then dirDarwinAliases else dirLinuxAliases) // {
        inherit (shellTools) devg wsg;
      };
    }
    {
      title = "Research";
      defs = researchAliases;
    }
    {
      title = "Claude Code";
      defs = claudeAliases;
    }
    {
      title = "Codex";
      defs = codexAliases;
    }
    {
      title = "Antigravity";
      defs = agyAliases;
    }
    {
      title = "Coding loops";
      defs = loopAliases;
    }
    {
      title = "Workspace";
      defs = workspaceAliases;
    }
    {
      title = "Agent Commands";
      defs = canonicalCommands;
    }
    {
      title = "Help";
      defs = removeAttrs shellTools [
        "devg"
        "wsg"
      ];
    }
  ];

  abbrDefs =
    generalAliases
    // nixCommonAliases
    // (if isDarwin then nixDarwinAliases else nixLinuxAliases)
    // (if isDarwin then dirDarwinAliases else dirLinuxAliases)
    // researchAliases
    // claudeAliases
    // codexAliases
    // agyAliases
    // loopAliases
    // workspaceAliases;

  managedShellAliases = aliasOnlyDefs // abbrDefs;

  mkAbbrInit =
    defs:
    lib.concatStringsSep "\n" (
      lib.mapAttrsToList (name: value: "abbr -S -qq ${name}=${lib.escapeShellArg value.cmd}") defs
    );

  mkHelpLine =
    mode: name: value:
    if mode == "commands" then "${name} = ${value.cmd}" else "${name} - ${value.desc}";

  mkHelpSection =
    mode: section:
    let
      lines = lib.mapAttrsToList (name: value: mkHelpLine mode name value) section.defs;
    in
    "[${section.title}]\n" + lib.concatStringsSep "\n" lines;

  helpTextDescriptions = lib.concatStringsSep "\n\n" (
    map (mkHelpSection "descriptions") helpSections
  );
  helpTextCommands = lib.concatStringsSep "\n\n" (map (mkHelpSection "commands") helpSections);
  managedAbbrPairs = lib.concatMapStringsSep " " (name: "${lib.escapeShellArg name} 1") (
    builtins.attrNames abbrDefs
  );
  helpEntries = lib.concatMapStringsSep "\n" (
    section:
    lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        name: value:
        lib.escapeShellArg (
          "${name}\t${section.title}\t${value.desc}\t"
          + "${name} — ${value.desc}\n\n${value.cmd}"
          + lib.optionalString (value ? help) "\n\n${value.help}"
        )
      ) section.defs
    )
  ) helpSections;
in
{
  home.file.".p10k.zsh".source = ./p10k.zsh;

  programs.zsh = {
    enable = true;
    enableCompletion = true;
    autosuggestion.enable = true;
    syntaxHighlighting.enable = true;

    oh-my-zsh = {
      enable = true;
      plugins = [
        "git"
        "docker"
        "sudo"
        "extract"
      ];
    };

    plugins = [
      {
        name = "powerlevel10k";
        src = pkgs.zsh-powerlevel10k;
        file = "share/zsh-powerlevel10k/powerlevel10k.zsh-theme";
      }
      {
        name = "zsh-abbr";
        src = pkgs.zsh-abbr;
        file = "share/zsh/zsh-abbr/zsh-abbr.plugin.zsh";
      }
    ];

    shellAliases = lib.mapAttrs (_: value: value.cmd) managedShellAliases;

    # Ensure a UTF-8 locale when started from launchd/systemd or an embedded
    # terminal that inherits no LANG (e.g., r1 code).
    envExtra = ''
      export LANG="''${LANG:-${if isDarwin then "en_US.UTF-8" else "C.UTF-8"}}"
    '';

    initContent = ''
      [[ -f ~/.p10k.zsh ]] && source ~/.p10k.zsh

      ${mkAbbrInit abbrDefs}


      typeset -g _dotfiles_help_descriptions=${lib.escapeShellArg helpTextDescriptions}
      typeset -g _dotfiles_help_commands=${lib.escapeShellArg helpTextCommands}
      typeset -ga _dotfiles_help_entries=( ${helpEntries} )
      typeset -gA _dotfiles_managed_abbrs=( ${managedAbbrPairs} )
      ${builtins.readFile ./zsh-tools.zsh}

    '';
  };
}
