# Home Manager modules that exist only on Linux (standalone Home Manager on
# Ubuntu). Every Linux host file imports this next to ../home.nix.
{
  imports = [ ../programs/linux-desktop.nix ];
}
