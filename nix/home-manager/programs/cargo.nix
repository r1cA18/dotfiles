_: {
  # Config profiles override Cargo.toml. Line tables keep backtraces and line breakpoints and
  # shrink the per codegen unit objects that macOS keeps for unpacked debug info.
  home.file.".cargo/config.toml".text = ''
    [profile.dev]
    debug = "line-tables-only"
  '';
}
