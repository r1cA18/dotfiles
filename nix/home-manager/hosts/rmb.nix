# The Mac RMB. System settings live in nix/darwin/configuration.nix.
{
  imports = [
    ../home.nix
    ../profiles/darwin.nix
    # The Mac is an r1hn worker like homelab: r1hnd and r1 code as launchd
    # agents. A coding worker (the default role): sessions only, never a
    # writer of the vault.
    ../programs/r1hnd-service.nix
  ];

  # `r1code-deploy --all` deploys here, then on homelab.
  dotfiles.r1hn.serve.deployPeers = [ "homelab" ];
  # `r1code-deploy --desktop` publishes the desktop app's update feed there.
  dotfiles.r1hn.serve.desktopFeed.host = "homelab";
}
