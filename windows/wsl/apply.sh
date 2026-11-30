#!/usr/bin/env bash
# Apply the Ubuntu WSL distro on rwc: the system playbook as root, then the
# Home Manager profile and login shell as the user. Run as `nix run .#wsl-apply`.
set -euo pipefail

dotfiles_root=""
for candidate in "${WSL_DOTFILES_ROOT:-}" "$PWD" "$HOME/dotfiles"; do
  if [[ -n $candidate && -f "$candidate/windows/wsl/playbook.yml" ]]; then
    dotfiles_root="$candidate"
    break
  fi
done
[[ -n $dotfiles_root ]] || {
  printf 'dotfiles repository not found; run from ~/dotfiles or set WSL_DOTFILES_ROOT\n' >&2
  exit 1
}

grep -qi microsoft /proc/sys/kernel/osrelease || {
  printf 'expected WSL; this profile is for the Ubuntu distro on rwc\n' >&2
  exit 1
}
# shellcheck source=/dev/null
. /etc/os-release
[[ $ID == "ubuntu" && $VERSION_ID == "26.04" ]] || {
  printf 'expected Ubuntu 26.04; detected %s %s\n' "$ID" "$VERSION_ID" >&2
  exit 1
}
[[ $(ps -p 1 -o comm=) == "systemd" ]] || {
  printf 'systemd is not running; set systemd=true in /etc/wsl.conf and run wsl.exe --shutdown\n' >&2
  exit 1
}

wsl_conf_before="$(cat /etc/wsl.conf 2>/dev/null || true)"
ansible_playbook="$(command -v ansible-playbook)"
sudo /usr/bin/env \
  "ANSIBLE_CONFIG=$dotfiles_root/windows/wsl/ansible.cfg" \
  "$ansible_playbook" \
  -i "$dotfiles_root/windows/wsl/inventory.yml" \
  "$dotfiles_root/windows/wsl/playbook.yml"

PATH="/nix/var/nix/profiles/default/bin:$PATH" \
  home-manager switch --flake "$dotfiles_root#$(id -un)@rwc"

zsh_path="$HOME/.nix-profile/bin/zsh"
[[ -x $zsh_path ]] || {
  printf 'Home Manager did not install zsh at %s\n' "$zsh_path" >&2
  exit 1
}
if ! grep -qxF "$zsh_path" /etc/shells; then
  printf '%s\n' "$zsh_path" | sudo tee -a /etc/shells >/dev/null
fi
if [[ $(getent passwd "$(id -un)" | cut -d: -f7) != "$zsh_path" ]]; then
  sudo usermod --shell "$zsh_path" "$(id -un)"
fi

if [[ $(cat /etc/wsl.conf) != "$wsl_conf_before" ]]; then
  printf 'wsl applied; /etc/wsl.conf changed, so run wsl.exe --shutdown in Windows and reopen\n'
else
  printf 'wsl applied\n'
fi
if ! tailscale status >/dev/null 2>&1; then
  printf 'Tailscale is not logged in; run: sudo tailscale up --operator=%s\n' "$(id -un)"
fi
