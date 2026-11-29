{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
{
  # r1hn comes from a private flake input (see flake.nix). This switch decides
  # whether the r1hn packages are installed; the input is read on every host
  # anyway, by the capabilities module. macOS has it on by default and
  # r1hnd-service.nix turns it on wherever r1hnd runs.
  options.dotfiles.r1hn.enable = lib.mkOption {
    type = lib.types.bool;
    default = pkgs.stdenv.hostPlatform.isDarwin;
    description = "Install r1hn and point cl / cx at it.";
  };

  config = lib.mkIf config.dotfiles.r1hn.enable {
    home.packages =
      let
        harness = inputs.r1hn.packages.${pkgs.stdenv.hostPlatform.system};
      in
      [
        harness.r1hn
        # Claude's structured sessions run through the official ACP adapter,
        # which starts the owner's own `claude` (r1hn sets the executable).
        harness.claude-agent-acp
        # Devin's runtime (`devin acp`), the vendor binary pinned by the harness.
        harness.devin
        # pi runs metered accounts only (API keys), never a subscription.
        # It is also a coding loop on r1hn's model gateway (`r1hn loop pi`).
        pkgs.pi-coding-agent
        # OpenCode, the main coding loop on the model gateway
        # (`r1hn loop opencode`). nixpkgs builds it from source.
        pkgs.opencode
      ];
  };
}
