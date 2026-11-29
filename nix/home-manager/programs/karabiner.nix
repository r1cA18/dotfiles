{
  config,
  username,
  ...
}:
let
  dotfilesDir = "/Users/${username}/dotfiles";
in
{
  # Imported from profiles/darwin.nix only.
  xdg.configFile."karabiner/karabiner.json" = {
    source = config.lib.file.mkOutOfStoreSymlink "${dotfilesDir}/karabiner/karabiner.json";
    force = true;
  };
}
