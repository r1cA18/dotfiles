# Ubuntu on WSL on the Windows PC rwc. System settings live in
# windows/wsl/playbook.yml and Windows itself in windows/.
{ lib, ... }:
{
  imports = [
    ../home.nix
    ../profiles/linux.nix
  ];

  # No 1Password here: SSH and git signing use the agent forwarded from RMB
  # (ForwardAgent for rwc-wsl in programs/ssh.nix). Keep a forwarded socket
  # instead of pointing at a 1Password socket that does not exist.
  home.sessionVariables.SSH_AUTH_SOCK = lib.mkForce "\${SSH_AUTH_SOCK:-$HOME/.1password/agent.sock}";
  programs.ssh.settings."*".IdentityAgent = lib.mkForce "SSH_AUTH_SOCK";

  # The PC is not always on; vault and Develop stay synced between RMB and homelab.
  services.syncthing.enable = lib.mkForce false;
}
