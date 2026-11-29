# Stand-in for the private r1hn input (see flake.nix). `scripts/check full`
# evaluates the hosts with it where r1hn cannot be fetched, as in CI:
#   --override-input r1hn path:./nix/ci/r1hn-stub
# It has only the outputs this repository reads: the packages and a
# capabilities module that accepts any settings and projects nothing. A
# configuration evaluated with it is not one a host applies.
{
  outputs =
    _:
    let
      systems = [
        "aarch64-darwin"
        "x86_64-linux"
        "aarch64-linux"
      ];
      stub =
        system: name:
        derivation {
          inherit name system;
          builder = "/bin/sh";
          args = [
            "-c"
            "echo r1hn-stub > $out"
          ];
        }
        // {
          meta.mainProgram = name;
        };
      packagesFor = system: {
        r1hn = stub system "r1hn";
        claude-agent-acp = stub system "claude-agent-acp";
        devin = stub system "devin";
      };
    in
    {
      homeManagerModules.capabilities =
        { lib, ... }:
        {
          options.r1hn = lib.mkOption {
            type = lib.types.attrsOf lib.types.anything;
            default = { };
            description = "Accepts the r1hn settings of the dotfiles and ignores them.";
          };
        };
      packages = builtins.listToAttrs (
        map (system: {
          name = system;
          value = packagesFor system;
        }) systems
      );
    };
}
