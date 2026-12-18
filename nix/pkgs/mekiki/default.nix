{ pkgs }:
pkgs.rustPlatform.buildRustPackage rec {
  pname = "mekiki";
  version = "2026.12.8";

  src = pkgs.fetchFromGitHub {
    owner = "sahenjp";
    repo = "mekiki";
    rev = "v${version}";
    hash = "sha256-12Ymb9Wp/5KpCOpkg7FYq/jLg1H3GbQYsf5JL1GpZYw=";
  };

  cargoHash = "sha256-KrCZSXOHcfazOj+2wfWB0tWX30sFHzAoTjLDUjaRzro=";

  # The tests reach GitHub and the package registries.
  doCheck = false;

  meta = with pkgs.lib; {
    description = "Read-only OSS discovery, comparison and anti-slopsquatting checks (CLI and MCP)";
    homepage = "https://github.com/sahenjp/mekiki";
    license = licenses.mit;
    mainProgram = "mekiki";
    platforms = platforms.unix;
  };
}
