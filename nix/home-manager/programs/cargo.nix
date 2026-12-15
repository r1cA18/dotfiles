_: {
  # Config profiles override Cargo.toml. Line tables keep backtraces and line breakpoints
  # on dev/test while shrinking per codegen unit objects that macOS keeps for unpacked
  # debug info; bench disables debug info so benchmarks do not bloat target/.
  home.file.".cargo/config.toml".text = ''
    [profile.dev]
    debug = "line-tables-only"

    [profile.test]
    debug = "line-tables-only"

    [profile.bench]
    debug = 0
  '';
}
