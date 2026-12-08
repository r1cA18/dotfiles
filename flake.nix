{
  description = "r1ca18's cross-platform Nix configuration (macOS & Linux)";

  inputs = {
    # Nixpkgs
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    # nix-darwin (macOS only)
    nix-darwin.url = "github:nix-darwin/nix-darwin/master";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";

    # home-manager
    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    # agent-skills-nix (declarative Agent Skills management)
    agent-skills-nix = {
      url = "github:Kyure-A/agent-skills-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # nix-index-database (for comma)
    nix-index-database.url = "github:nix-community/nix-index-database";
    nix-index-database.inputs.nixpkgs.follows = "nixpkgs";

    # Anthropic official skills
    anthropic-skills.url = "github:anthropics/skills";
    anthropic-skills.flake = false;

    # Selected portable skills from the official legacy catalog.
    # The successor openai/plugins does not currently ship these CLI workflows.
    openai-skills.url = "github:openai/skills";
    openai-skills.flake = false;

    # Focused property-based testing guidance; no marketplace-wide activation.
    trailofbits-skills.url = "github:trailofbits/skills";
    trailofbits-skills.flake = false;

    # App Store screenshot generation skill
    app-store-screenshots.url = "github:ParthJadhav/app-store-screenshots";
    app-store-screenshots.flake = false;

    # NotebookLM integration skill (query notebooks from Claude Code)
    notebooklm-skill.url = "github:PleasePrompto/notebooklm-skill";
    notebooklm-skill.flake = false;

    # Typst document authoring skills
    typst-skills.url = "github:apcamargo/typst-skills";
    typst-skills.flake = false;

    # Keep the skill collection: newer revisions remove six enabled skills.
    taste-skill.url = "github:Leonxlnx/taste-skill/a6153b39e495b8d62666f33f6a7019fcba3b777f";
    taste-skill.flake = false;

    # text-to-lottie: author Lottie (Bodymovin) animations in a local skia player
    lottie.url = "github:diffusionstudio/lottie";
    lottie.flake = false;

    # unslop: audit and redesign AI-looking UI. Pinned: young repo without tags.
    unslop.url = "github:heydamir/unslop/97daa3eb365670ea3f87ed85356cbfcee18105a5";
    unslop.flake = false;

    # unslop-ui: cut AI tells from UI copy and charts. Pinned: young repo without tags.
    unslop-ui.url = "github:felipebasurto/unslop-ui/cd891160453f26aaacc569bad96a8d10d595076d";
    unslop-ui.flake = false;

    # GSAP's official skills (MIT): core, timeline, ScrollTrigger, plugins, frameworks
    gsap-skills.url = "github:greensock/gsap-skills";
    gsap-skills.flake = false;

    # Interface skills by Jakub Krehel (MIT): accessibility, layout, motion, copy, review
    interface-skills.url = "github:jakubkrehel/skills";
    interface-skills.flake = false;

    # Hugging Face skills (Apache-2.0): catalog entries for Python and ML
    huggingface-skills.url = "github:huggingface/skills";
    huggingface-skills.flake = false;

    # last30days (MIT): recent discussion research across platforms
    last30days-skill.url = "github:mvanhorn/last30days-skill";
    last30days-skill.flake = false;

    # SwiftUI Pro (MIT): SwiftUI review and modern API guidance
    swiftui-agent-skill.url = "github:twostraws/SwiftUI-Agent-Skill";
    swiftui-agent-skill.flake = false;

    # Cloudflare security audit skill (6-phase validation workflow)
    cloudflare-security-audit.url = "github:cloudflare/security-audit-skill";
    cloudflare-security-audit.flake = false;

    # yomiyasu (MIT): refine AI-generated Japanese text
    yomiyasu-skill.url = "github:nanaism/yomiyasu";
    yomiyasu-skill.flake = false;

    # ponytail: YAGNI and standard-library-first coding discipline
    ponytail-skill.url = "github:DietrichGebert/ponytail";
    ponytail-skill.flake = false;

    # stageshow (MIT): polished React/CSS UI, cursor demos and bento grids
    stageshow-skill.url = "github:benjitaylor/skills";
    stageshow-skill.flake = false;

    # Cursor pstack plugin skills (workflow, verification, TypeScript)
    cursor-plugins.url = "github:cursor/plugins";
    cursor-plugins.flake = false;

    # Anthropic community plugins (eli5, quickdesign)
    claude-plugins-community.url = "github:anthropics/claude-plugins-community";
    claude-plugins-community.flake = false;

    # goldie: automated App Store and Play Store screenshots and preview videos
    goldie-skill.url = "github:kacperkapusciak/goldie";
    goldie-skill.flake = false;

    # Codex plugin: ask local Claude Code from Codex
    claude-plugin-codex.url = "github:yanchuk/claude-plugin-codex";
    claude-plugin-codex.flake = false;

    # treefmt-nix (unified formatter)
    treefmt-nix.url = "github:numtide/treefmt-nix";
    treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";

    # git-hooks.nix (pre-commit hooks)
    git-hooks-nix.url = "github:cachix/git-hooks.nix";
    git-hooks-nix.inputs.nixpkgs.follows = "nixpkgs";

    # r1hn: account groups and the harness endpoint. Private repository, fetched
    # over HTTPS with git's credential helper (gh) and pinned to a commit of
    # main. HTTPS works on hosts whose SSH agent needs a
    # person to approve each use (homelab). Every host configuration reads it
    # (the capabilities Home Manager module, the r1hn package and the r1hnd
    # service). Where it cannot be fetched, as in CI, `scripts/check full`
    # evaluates the hosts with the stand-in nix/ci/r1hn-stub instead.
    r1hn.url = "git+https://github.com/r1cA18/r1-harness.git?ref=main&rev=c68be1793b9459120ebe8d47ba7d509b7003b58f";
    r1hn.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    { nixpkgs, ... }@inputs:
    let
      # Supported systems (macOS + Linux)
      systems = [
        "aarch64-darwin"
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = nixpkgs.lib.genAttrs systems;
      pkgsFor =
        system:
        import nixpkgs {
          inherit system;
          config.allowUnfree = true;
        };

      development = forAllSystems (
        system:
        import ./nix/flake/development.nix {
          inherit inputs system;
          pkgs = nixpkgs.legacyPackages.${system};
        }
      );

      # Backwards-compatible project dev-shell helper.
      # Usage in project flake.nix:
      #   inputs.dotfiles.url = "git+file:///Users/r1ca18/dotfiles";
      #   devShells.default = dotfiles.lib.${system}.mkShellWithSkills { };
      mkDevShellLib =
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        import ./nix/lib/dev-shell.nix { inherit pkgs; };

    in
    {
      # Small project dev-shell helper. Agent skills are managed globally.
      lib = forAllSystems mkDevShellLib;

      # Custom packages
      packages = forAllSystems (
        system:
        let
          pkgs = pkgsFor system;
        in
        import ./nix/pkgs pkgs
      );

      formatter = forAllSystems (system: development.${system}.formatter);
      checks = forAllSystems (system: development.${system}.checks);
      devShells = forAllSystems (system: development.${system}.devShells);

      apps = forAllSystems (
        system:
        import ./nix/flake/apps.nix {
          inherit inputs system;
          pkgs = nixpkgs.legacyPackages.${system};
          formatter = development.${system}.formatter;
        }
      );

      # Custom overlays
      overlays = import ./nix/overlays;
    }
    // import ./nix/flake/configurations.nix { inherit inputs; };
}
