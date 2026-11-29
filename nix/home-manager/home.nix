{
  username,
  pkgs,
  ...
}:
{
  imports = [
    ./programs/nh.nix
    ./programs/dot.nix
    ./programs/developer-cleanup.nix
    ./programs/cargo.nix
    ./programs/git.nix
    ./programs/ssh.nix
    ./programs/zsh.nix
    ./programs/atuin.nix
    ./programs/zoxide.nix
    ./programs/neovim.nix
    ./programs/packages.nix
    ./programs/syncthing.nix
    ./programs/agent-skills.nix
    ./programs/capabilities.nix
    ./programs/model-profiles.nix
    ./programs/antigravity.nix
    ./programs/aside.nix
    ./programs/r1hn.nix
    ./programs/devin.nix
    ./programs/claude-code.nix
    ./programs/codex.nix
    ./programs/nix-index.nix
    ./programs/ghostty.nix
    ./programs/aerospace.nix
    ./programs/linux-desktop.nix
    ./programs/karabiner.nix
    ./programs/zed.nix
    ./programs/r1-chat-backup.nix
  ];

  home = {
    inherit username;
    homeDirectory =
      if pkgs.stdenv.hostPlatform.isDarwin then "/Users/${username}" else "/home/${username}";
    stateVersion = "25.05";
    enableNixpkgsReleaseCheck = false;
  };

  programs.home-manager.enable = true;
}
