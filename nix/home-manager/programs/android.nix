{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (pkgs.stdenv.hostPlatform) isDarwin;
  cfg = config.dotfiles.android;
  jdk = pkgs.jdk21_headless;
  androidComposition = pkgs.androidenv.composeAndroidPackages {
    inherit (cfg.sdk)
      platformVersions
      buildToolsVersions
      includeNDK
      ndkVersions
      ;
    includeEmulator = false;
    includeSystemImages = false;
  };
  sdkRoot = "${androidComposition.androidsdk}/libexec/android-sdk";
  ndkRoot = "${sdkRoot}/ndk-bundle";
in
{
  options.dotfiles.android = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = isDarwin;
      description = "Enable Android device tools and optional SDK/Gradle build toolchain.";
    };
    sdk = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Include JDK 21, Gradle, and the Nix-composed Android SDK (disable for adb/fastboot only).";
      };
      platformVersions = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "35"
          "36"
          "37.2"
        ];
        description = "Android SDK platform API versions to include.";
      };
      buildToolsVersions = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "35.0.0"
          "36.0.0"
          "37.0.0"
        ];
        description = "Android SDK build-tools versions to include.";
      };
      includeNDK = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Include the Android NDK and cargo-ndk for native/Rust Android targets.";
      };
      ndkVersions = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ "27.1.12297006" ];
        description = "Android NDK versions to include when includeNDK is enabled.";
      };
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        home.packages = lib.optional isDarwin pkgs.scrcpy;
      }
      (lib.mkIf (!cfg.sdk.enable) {
        home.packages = [ pkgs.android-tools ];
      })
      (lib.mkIf cfg.sdk.enable {
        home = {
          packages = [
            androidComposition.androidsdk
            jdk
            pkgs.gradle_9
            pkgs.ktlint
          ]
          ++ lib.optional cfg.sdk.includeNDK pkgs.cargo-ndk;
          sessionVariables = {
            JAVA_HOME = "${jdk.home}";
            ANDROID_HOME = sdkRoot;
            ANDROID_SDK_ROOT = sdkRoot;
          }
          // lib.optionalAttrs cfg.sdk.includeNDK {
            ANDROID_NDK_HOME = ndkRoot;
            NDK_HOME = ndkRoot;
          };
        };
      })
    ]
  );
}
