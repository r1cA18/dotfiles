{
  config,
  lib,
  pkgs,
  ...
}:
# Encrypted r1-chat backups across homelab (Linux) and macOS:
# - homelab (Linux): runs `r1-chat-backup` daily via systemd user timer using
#   on-disk staging (avoiding /dev/shm tmpfs quota overflow) and keeps 30 days
#   of age-encrypted backups on homelab. Configuration lives in
#   ~/.config/r1-chat/backup.env:
#     R1CHAT_BACKUP_DEPLOY=<path of the deploy directory on homelab>
#     R1CHAT_BACKUP_KEEP=30                                        (optional)
#     R1CHAT_BACKUP_RECIPIENT=$HOME/.config/r1-chat/backup-recipient (optional)
#     R1CHAT_BACKUP_TMPDIR=<on-disk staging parent>                (optional)
# - macOS (Darwin): runs `r1-chat-backup-pull` daily via LaunchAgent to pull
#   only a small local verification window (default 3 backups) onto the Mac and
#   verify decryption with the Mac-only private key in ~/.config/r1-chat/backup-key.
#   Configuration lives in ~/.config/r1-chat/backup-pull.env:
#     R1CHAT_BACKUP_HOST=<ssh host alias>
#     R1CHAT_BACKUP_DEPLOY=<path of the deploy directory on that host>
#     R1CHAT_BACKUP_DEST=$HOME/Backups/r1-chat                     (optional)
#     R1CHAT_BACKUP_KEEP_LOCAL=3                                   (optional)
#     R1CHAT_BACKUP_KEEP_REMOTE=30                                 (optional)
#     R1CHAT_BACKUP_TRIGGER_REMOTE=auto                            (optional)
#     R1CHAT_BACKUP_SSH_KEY=$HOME/.config/r1-chat/backup-ssh-key   (optional)
#   Provision a dedicated passphrase-less SSH key at ~/.config/r1-chat/backup-ssh-key
#   (and authorize it on homelab) so unattended 04:30 runs bypass a locked desktop
#   SSH agent via IdentityAgent=none and IdentitiesOnly=yes.
let
  inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
  pullServiceName = "r1-chat-backup-pull";
  backupServiceName = "r1-chat-backup";
  launchdLabel = "com.r1ca18.${pullServiceName}";
  stateDir = "${config.home.homeDirectory}/.local/state/${pullServiceName}";

  backup = pkgs.writeShellApplication {
    name = backupServiceName;
    runtimeInputs = [
      pkgs.age
      pkgs.coreutils
      pkgs.findutils
      pkgs.gnugrep
      pkgs.gnutar
      pkgs.gzip
      pkgs.util-linux
    ];
    text = builtins.readFile ./r1-chat-backup.sh;
  };

  pull = pkgs.writeShellApplication {
    name = pullServiceName;
    runtimeInputs = [
      pkgs.age
      pkgs.coreutils
      pkgs.findutils
      pkgs.gnutar
      pkgs.rsync
    ];
    text = builtins.readFile ./r1-chat-backup-pull.sh;
  };
in
lib.mkMerge [
  (lib.mkIf isLinux {
    home.packages = [ backup ];

    systemd.user = {
      services.${backupServiceName} = {
        Unit.Description = "Create encrypted r1-chat backup and retain 30 days on homelab";
        Service = {
          Type = "oneshot";
          ExecStart = lib.getExe backup;
          Nice = 10;
          IOSchedulingClass = "idle";
        };
      };
      timers.${backupServiceName} = {
        Unit.Description = "Daily encrypted r1-chat backup on homelab";
        Timer = {
          OnCalendar = "*-*-* 04:00:00";
          Persistent = true;
        };
        Install.WantedBy = [ "timers.target" ];
      };
    };
  })

  (lib.mkIf isDarwin {
    home.packages = [ pull ];

    home.activation.prepareR1ChatBackupPullState = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      ${pkgs.coreutils}/bin/install -d -m 700 "${stateDir}"
    '';

    launchd.agents.${pullServiceName} = {
      enable = true;
      config = {
        Label = launchdLabel;
        ProgramArguments = [ (lib.getExe pull) ];
        ProcessType = "Background";
        RunAtLoad = false;
        StartCalendarInterval = [
          {
            Hour = 4;
            Minute = 30;
          }
        ];
        StandardErrorPath = "${stateDir}/service.log";
        StandardOutPath = "${stateDir}/service.log";
      };
    };
  })
]
