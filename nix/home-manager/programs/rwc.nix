# Remote power and Sunshine Web UI tooling for the Windows gaming PC (rwc).
{ pkgs, ... }:
let
  rwcPower = pkgs.writeShellApplication {
    name = "rwc-power";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
      pkgs.gnugrep
      pkgs.openssh
      pkgs.wakeonlan
    ];
    text = builtins.readFile ./rwc-power.sh;
  };
in
{
  home.packages = [
    pkgs.wakeonlan
    rwcPower
  ];
}
