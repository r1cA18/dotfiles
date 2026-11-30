# Home Manager modules that exist only on macOS. Every Mac host file imports
# this next to ../home.nix. Values that differ slightly by OS stay in the
# shared modules as isDarwin branches.
{
  imports = [
    ../programs/aside.nix
    ../programs/aerospace.nix
    ../programs/karabiner.nix
    ../programs/r1-chat-backup.nix
  ];
}
