# Host composition; program settings stay in their existing modules.
{ inputs }:
let
  inherit (inputs)
    nixpkgs
    nix-darwin
    home-manager
    agent-skills-nix
    nix-index-database
    ;
  # Helper to build a darwin configuration
  mkDarwinConfig =
    {
      hostname,
      username,
      # Home Manager module of the host, nix/home-manager/hosts/<host>.nix
      hostModule,
      system ? "aarch64-darwin",
    }:
    nix-darwin.lib.darwinSystem {
      inherit system;
      specialArgs = {
        inherit
          inputs
          username
          hostname
          system
          ;
      };
      modules = [
        ../darwin/configuration.nix
        home-manager.darwinModules.home-manager
        {
          home-manager = {
            useGlobalPkgs = true;
            useUserPackages = true;
            backupFileExtension = "hm-backup";
            extraSpecialArgs = {
              inherit
                inputs
                username
                hostname
                ;
            };
            users.${username} = {
              imports = [
                agent-skills-nix.homeManagerModules.default
                nix-index-database.homeModules.nix-index
                # Option types and projection of the capability catalog, from
                # the private r1hn input; see programs/capabilities.nix.
                inputs.r1hn.homeManagerModules.capabilities
                hostModule
              ];
            };
          };
        }
      ];
    };
  # Helper to build a standalone Home Manager configuration for x86_64 Linux
  mkLinuxHomeConfig =
    { hostname, modules }:
    home-manager.lib.homeManagerConfiguration {
      pkgs = import nixpkgs {
        system = "x86_64-linux";
        config.allowUnfree = true;
      };
      extraSpecialArgs = {
        inherit inputs hostname;
        username = "r1ca18";
      };
      modules = [
        agent-skills-nix.homeManagerModules.default
        nix-index-database.homeModules.nix-index
        {
          nixpkgs.config.allowUnfree = true;
          nixpkgs.overlays = [
            inputs.self.overlays.additions
          ];
        }
      ]
      ++ modules;
    };
in
{
  # Darwin configurations (macOS)
  # Build with: nh darwin switch . -H <hostname>
  darwinConfigurations = {
    RMB = mkDarwinConfig {
      hostname = "RMB";
      username = "r1ca18";
      hostModule = ../home-manager/hosts/rmb.nix;
    };
  };

  # Standalone Home Manager configurations for Linux.
  homeConfigurations = {
    # Used by server-apply.
    "r1ca18@homelab" = mkLinuxHomeConfig {
      hostname = "homelab";
      modules = [
        # homelab runs r1hnd (hosts/homelab.nix), so r1hn projects the catalog
        # into its accounts as on macOS.
        inputs.r1hn.homeManagerModules.capabilities
        ../home-manager/hosts/homelab.nix
      ];
    };
    # Ubuntu on WSL on the Windows PC; used by wsl-apply.
    "r1ca18@rwc" = mkLinuxHomeConfig {
      hostname = "rwc";
      modules = [ ../home-manager/hosts/rwc.nix ];
    };
  };
}
