# The capability catalog: every skill, MCP server, plugin and tool the agents
# can use, one attrset per entry. r1hn projects it into every client (Claude
# Code, Codex, agy) and every account directory; see docs/agent-platforms.md.
#
# Fields (types: r1-harness nix/capabilities.nix):
#   kind     skill | mcp | plugin | tool
#   tier     baseline (everywhere) | catalog (listed, suggested, enabled per
#            project) | off (listed only). The owner overrides it without a
#            rebuild: `r1hn capability enable|disable ID [--project DIR]`
#   hosts    [ "all" ] | [ "mac" ] | [ "linux" ]; MCP uses mcp.remote elsewhere
#   clients  default all of claude codex antigravity dsh pi opencode
#   detect   files / contains signals for `r1hn capability suggest`
#   mcp.local / mcp.remote  { command args } or { url }; env holds references
#            only (env:NAME, file:PATH, op://...), never values
#
# Skills come from programs.agent-skills sources (agent-skills.nix) unless an
# entry sets source. Skills found there but not listed here are added as
# tier = "off" so they stay discoverable. Files in ./adopted (written by
# `r1hn capability add ID` or `r1hn capability adopt NAME --write`) are
# merged in.
#
# Prefer nixpkgs packages for MCP servers. A pinned npx/uvx command is used
# only where no package exists and is marked "pinned runner".
{
  pkgs,
  lib,
  inputs,
  homeDir,
  discovered ? { },
}:
let
  skill =
    tier: tags: description: extra:
    {
      kind = "skill";
      inherit tier tags description;
    }
    // extra;
  baseline = skill "baseline";
  catalog = skill "catalog";

  tool = description: package: {
    kind = "tool";
    tier = "baseline";
    tags = [ "tool" ];
    inherit description;
    source = "nixpkgs#${package.pname or package.name}";
    packages = [ package ];
  };

  swift.files = [
    "Package.swift"
    "*.xcodeproj"
    "*.xcworkspace"
  ];
  web = {
    files = [
      "next.config.*"
      "vite.config.*"
      "tailwind.config.*"
      "components.json"
    ];
    contains."package.json" = [
      "\"react\""
      "\"next\""
      "\"vue\""
      "\"svelte\""
    ];
  };
  aside = "${homeDir}/.local/bin/aside";

  curated = {
    # Baseline skills: small, used in most sessions.
    agent-browser = baseline [ "browser" ] "Isolated browser automation (agent-browser CLI)" {
      fallback = null;
    };
    aside = baseline [
      "browser"
      "mac"
    ] "The owner's logged-in Aside browser; other hosts reach it with --host" { fallback = "agent-browser"; };
    find-skills = baseline [ "meta" ] "Find a skill before writing one" { };
    pdf = baseline [ "docs" ] "Read, fill and create PDF files" { };
    xlsx = baseline [ "docs" ] "Read and write spreadsheets" { };
    gh-fix-ci = baseline [ "github" ] "Fix failing GitHub Actions checks with gh" { };
    security-best-practices = baseline [ "security" ] "Secure-by-default coding review" { };
    session-handoff = baseline [ "session" ] "Hand unfinished work over between sessions and accounts" { };
    session-documentation = baseline [ "session" ] "Write a session up into the project's docs" { };
    youtube-transcript = baseline [ "media" ] "Fetch YouTube subtitles or audio as text (yt-dlp, whisper)" { };
    x-research = baseline [ "research" ] "Research recent discussion on X" { };
    post-review = baseline [ "review" ] "Review and clean up after implementing" { };
    r1hn-capabilities = baseline [
      "meta"
      "tool"
    ] "List, suggest and enable capabilities; ask the owner first" { };
    r1hn-workers = baseline [
      "meta"
      "tool"
    ] "Dispatch work to another r1hn worker, follow it and bring it back; never company work" { };
    r1hn-memory = baseline [
      "meta"
      "tool"
    ] "Search the owner's memory and past chats with r1hn recall before asking again" { };

    # Swift and Apple platforms.
    swift-dev-toolkit = catalog [ "swift" ] "Swift and SwiftUI development workflow" { detect = swift; };
    ios-device-build = catalog [ "swift" ] "Build, install and run an iOS app on a device" { detect = swift; };
    app-store-screenshots = catalog [ "swift" "design" ] "App Store screenshot generation" {
      detect = swift;
    };
    codex-app-screenshots = catalog [ "swift" "design" ] "App Store mockups through the ChatGPT web UI" { };
    goldie = catalog [ "swift" "design" ] "Automate App Store and Play Store screenshots and preview videos" {
      detect = swift;
    };
    swiftui-pro = catalog [ "swift" ] "SwiftUI review and modern API guidance (twostraws)" { detect = swift; };

    # Frontend and design.
    vercel-react-best-practices = catalog [ "web" ] "React and Next.js performance rules" { detect = web; };
    frontend-design = catalog [ "web" "design" ] "Distinctive frontend design" { detect = web; };
    baseline-ui = catalog [ "web" "design" ] "Opinionated UI baseline against generic AI UI" {
      detect = web;
    };
    web-design-guidelines = catalog [ "web" "design" ] "Review UI against web interface guidelines" {
      detect = web;
    };
    taste-skill = catalog [ "web" "design" ] "design-taste-frontend: contextual anti-slop frontend" {
      detect = web;
    };
    output-skill = catalog [ "agents" ] "full-output-enforcement: no truncated code output" { };
    image-to-code-skill = catalog [ "web" "design" ] "Image first, then implement it" { };
    unslop = catalog [ "web" "design" ] "Audit and redesign AI-looking UI" { detect = web; };
    unslop-ui = catalog [ "web" "design" ] "Cut AI tells from UI copy, charts and dashboards" {
      detect = web;
    };
    design-capture = catalog [ "design" "vault" ] "Capture a site's design tokens into the vault" { };
    brandkit = catalog [ "design" "media" ] "Brand identity image generation" { };
    imagegen-frontend-web = catalog [ "design" "media" ] "Reference images for web UI" { };
    imagegen-frontend-mobile = catalog [ "design" "media" ] "Reference images for mobile UI" { };
    stageshow = catalog [ "web" "design" "motion" ] "Polished React/CSS product UI, cursor demos and bento grids" {
      detect = web;
    };
    quickdesign = catalog [ "web" "design" ] "Quick UI design exploration and layout refinement" { detect = web; };
    minimalist-skill = catalog [ "web" "design" ] "Minimalist frontend design style (taste-skill)" { detect = web; };
    brutalist-skill = catalog [ "web" "design" ] "Brutalist frontend design style (taste-skill)" { detect = web; };
    soft-skill = catalog [ "web" "design" ] "Soft and tactile frontend design style (taste-skill)" { detect = web; };
    redesign-skill = catalog [ "web" "design" ] "Redesign existing frontend UI (taste-skill)" { detect = web; };
    stitch-skill = catalog [ "web" "design" ] "Stitch-style frontend design workflow (taste-skill)" { detect = web; };
    gpt-tasteskill = catalog [ "web" "design" ] "Taste-skill frontend variant tuned for GPT/Codex" { detect = web; };
    canvas-design = catalog [ "design" "media" ] "Create visual art and poster designs on canvas" { };
    algorithmic-art = catalog [ "design" "media" ] "Generative and algorithmic art in p5.js" { };
    brand-guidelines = catalog [ "design" ] "Apply consistent brand colors and typography" { };
    theme-factory = catalog [ "design" ] "Generate and apply visual themes for artifacts" { };
    web-artifacts-builder = catalog [ "web" "design" ] "Build multi-component React and Tailwind web artifacts" {
      detect = web;
    };
    webapp-testing = catalog [ "web" "testing" ] "Test local web applications with Playwright" { detect = web; };

    # GSAP (greensock/gsap-skills), suggested where package.json has gsap.
    gsap-core = catalog [ "web" "motion" ] "GSAP core API: tweens, easing, stagger, matchMedia" {
      detect.contains."package.json" = [ "\"gsap\"" ];
    };
    gsap-timeline = catalog [ "web" "motion" ] "GSAP timelines and sequencing" {
      detect.contains."package.json" = [ "\"gsap\"" ];
    };
    gsap-scrolltrigger = catalog [ "web" "motion" ] "GSAP ScrollTrigger: scroll-linked animation and pinning" {
      detect.contains."package.json" = [ "\"gsap\"" ];
    };
    gsap-plugins = catalog [ "web" "motion" ] "GSAP plugins: Flip, Draggable, SplitText, SVG" {
      detect.contains."package.json" = [ "\"gsap\"" ];
    };
    gsap-react = catalog [ "web" "motion" ] "GSAP in React and Next.js (useGSAP, cleanup)" {
      detect.contains."package.json" = [ "\"gsap\"" ];
    };
    gsap-frameworks = catalog [ "web" "motion" ] "GSAP in Vue, Svelte and other frameworks" {
      detect.contains."package.json" = [ "\"gsap\"" ];
    };
    gsap-performance = catalog [ "web" "motion" ] "GSAP performance: transforms, batching, jank" {
      detect.contains."package.json" = [ "\"gsap\"" ];
    };
    gsap-utils = catalog [ "web" "motion" ] "gsap.utils helpers" {
      detect.contains."package.json" = [ "\"gsap\"" ];
    };

    # Interface skills (jakubkrehel/skills).
    better-interface = catalog [ "web" "design" ] "Ranked review of a screen or flow across all interface areas" { detect = web; };
    interface-review = catalog [ "web" "design" ] "Review a branch or PR for interface regressions" { detect = web; };
    better-accessibility = catalog [ "web" "design" ] "Keyboard, focus, ARIA and forms against WCAG 2.2" { detect = web; };
    better-layout = catalog [ "web" "design" ] "Grouping, alignment, reading order and responsive structure" { };
    better-typography = catalog [ "web" "design" ] "Type scale, spacing, wrapping and truncation" { };
    better-colors = catalog [ "web" "design" ] "Palettes, semantic color tokens and contrast" { };
    better-motion = catalog [ "web" "design" "motion" ] "What to animate, with exact durations and easing" { };
    better-ui = catalog [ "web" "design" ] "Radius, shadows, optical alignment and icon states" { };
    better-writing = catalog [ "web" "design" ] "Interface copy: labels, errors, empty states" { };
    build-design = catalog [ "web" "design" ] "Build UI from a Figma file or design image" { };
    explain-interface = catalog [ "web" "design" ] "Explain how a site or effect was built" { };
    variant = catalog [ "web" "design" ] "Build and compare variants of a component" { };
    state-machine = catalog [ "web" "design" ] "Render every state of a component on a scratch page" { };
    break = catalog [ "web" "design" ] "Stress-test a component under every scenario" { };
    # afk (works unattended on a branch) and upskill (reads past session logs)
    # stay off: unattended work and session logs go through r1hn jobs and memory.

    # Media.
    remotion-best-practices = catalog [ "media" "web" ] "Video in React with Remotion" {
      detect.contains."package.json" = [ "\"remotion\"" ];
    };
    video-editing = catalog [ "media" ] "Edit video with ffmpeg" {
      detect.files = [
        "*.mp4"
        "*.mov"
      ];
    };
    text-to-lottie = catalog [ "media" ] "Author Lottie animations" { detect.files = [ "*.lottie" ]; };

    # Writing and research.
    typst-author = catalog [ "docs" "academic" ] "Write Typst documents" { detect.files = [ "*.typ" ]; };
    touying-author = catalog [ "docs" "academic" ] "Typst slides with Touying" {
      detect.contains."main.typ" = [ "touying" ];
    };
    x-article-publisher = catalog [ "publishing" ] "Prepare or publish X Articles" { };
    masao-research = catalog [ "research" ] "Follow one AI explainer channel across platforms" { };
    notebooklm-skill = catalog [ "research" ] "Query NotebookLM notebooks" { };
    # Free: Reddit, HN, GitHub, YouTube. X through the xAI key that
    # x-research uses (capabilities.nix links ~/.config/last30days/.env).
    # Needs Python 3.12+ (the python3-13 tool).
    last30days = baseline [ "research" ] "Recent discussion across Reddit, X, YouTube and HN" { };
    exa-search = catalog [ "research" ] "Exa neural web and code search (needs an Exa key)" {
      source = "${pkgs.exa-agent-skills}/share/skills/exa-agent-skills/exa-search";
    };
    knowledge-extract = catalog [ "vault" ] "Save what a session learned into the vault" {
      detect.files = [ "20_Knowledge" ];
    };
    forms-archive = catalog [ "docs" ] "Archive every page of a Microsoft Forms form" { };

    # Python and ML (huggingface/skills).
    hf-cli = catalog [ "ml" ] "Hugging Face Hub CLI" {
      detect.files = [
        "pyproject.toml"
        "*.ipynb"
      ];
    };
    huggingface-datasets = catalog [ "ml" ] "Find and use Hugging Face datasets" { detect.files = [ "*.ipynb" ]; };
    huggingface-papers = catalog [ "ml" "academic" ] "Read and find papers on Hugging Face" { };
    trl-training = catalog [ "ml" ] "Fine-tune models with TRL" {
      detect.contains."pyproject.toml" = [
        "trl"
        "transformers"
      ];
    };
    transformers-js = catalog [ "ml" "web" ] "Run models in JavaScript with Transformers.js" {
      detect.contains."package.json" = [ "@huggingface/transformers" ];
    };

    # Process and maintenance.
    security-audit = catalog [ "security" ] "Six-phase security audit with independent validation (Cloudflare)" { };
    yomiyasu = baseline [ "docs" "writing" ] "Refine AI-generated Japanese into natural prose without changing meaning" { };
    eli5 = baseline [ "docs" "explain" ] "Explain complex topics with a single-page visual HTML diagram" { };
    doc-coauthoring = catalog [ "docs" "writing" ] "Structured co-authoring workflow for specs and docs" { };
    discernment-nudge = catalog [ "workflow" "review" ] "Prompt critical discernment before accepting assumptions" { };
    ponytail = baseline [ "workflow" ] "YAGNI and standard-library-first coding discipline" { };
    ponytail-audit = catalog [ "workflow" "review" ] "Audit codebase for over-engineering and unnecessary abstractions" { };
    ponytail-debt = catalog [ "workflow" "review" ] "Identify and prioritize technical debt removal" { };
    ponytail-gain = catalog [ "workflow" "review" ] "Estimate complexity reduction gains from simplification" { };
    ponytail-help = catalog [ "workflow" ] "Guidance on using ponytail simplification workflows" { };
    ponytail-review = catalog [ "workflow" "review" ] "Review diffs for over-engineering and YAGNI compliance" { };
    poteto-mode = catalog [ "workflow" ] "Structured engineering mode: read deep, verify, then ship (pstack)" { };
    architect = catalog [ "workflow" ] "Explore architectural trade-offs before implementation (pstack)" { };
    blast-radius = baseline [ "workflow" "review" ] "Map callers and downstream impact before editing (pstack)" { };
    interrogate = catalog [ "workflow" ] "Question assumptions and clarify requirements before coding (pstack)" { };
    sharpen = catalog [ "workflow" ] "Tighten vague plans and specs into concrete steps (pstack)" { };
    show-me-your-work = baseline [ "workflow" "review" ] "Require observed evidence and verification output (pstack)" { };
    statechart = catalog [ "workflow" ] "Model complex UI or state flows as statecharts (pstack)" { };
    tdd = catalog [ "testing" "workflow" ] "Test-driven development loop (pstack)" { };
    technical-writing = catalog [ "docs" "writing" ] "Clear, concise technical documentation (pstack)" { };
    typescript-best-practices = catalog [ "web" "workflow" ] "TypeScript type safety and patterns (pstack)" { detect = web; };
    create-verification-skill = catalog [ "testing" "meta" ] "Build project-specific verification skills (pstack)" { };
    property-based-testing = catalog [ "testing" ] "Property-based tests (Trail of Bits)" {
      detect.contains = {
        "Cargo.toml" = [ "proptest" ];
        "pyproject.toml" = [ "hypothesis" ];
        "package.json" = [ "fast-check" ];
      };
    };
    skill-builder = catalog [ "meta" ] "Write a new skill" { detect.files = [ "SKILL.md" ]; };
    skill-auditor = catalog [ "meta" ] "Audit skills and the skill portfolio" { detect.files = [ "SKILL.md" ]; };
    idea-to-ship = catalog [ "workflow" ] "From idea to shipped change" { };
    project-init = catalog [ "workflow" ] "Set a project up for this agent workflow" { };
    indexion-workspace = catalog [ "workflow" ] "Explore related repositories with indexion" { };
    i-have-adhd = catalog [ "style" ] "Next action first in replies" { };
    op-api-keys = catalog [ "security" ] "Read API keys through the 1Password CLI" { };
    workfolio = catalog [
      "work"
    ] "Workfolio time, overtime, invoices and income through its MCP tools" { };

    # The secretary (r1hnd's assistant and jobs, working in the vault). The
    # `secretary` bundle in programs/capabilities.nix groups them.
    times-triage = catalog [ "secretary" ] "Route pending Times posts to tasks, research, notes or replies" {
      detect.files = [ "11_Times" ];
    };
    deadline-allocation = catalog [ "secretary" ] "Give open tasks with a deadline a day before it" {
      detect.files = [ "32_Tasks" ];
    };
    weekly-review = catalog [ "secretary" ] "Read-only review of the week from notes, Times and tasks" {
      detect.files = [ "11_Times" ];
    };
    r1-life = catalog [
      "secretary"
    ] "How to use r1-life MCP connectors safely (Google Calendar read/write, Gmail, Drive, Contacts, Weather and iPhone Health/Reminders/Location)" { };
    r1-chat = catalog [
      "secretary"
    ] "How to read and reply to bridged messages safely through the policy-checked r1-chat secretary MCP server (LINE, Discord, Slack, Signal, Instagram, Meta, X, Telegram, WhatsApp)" { };

    # The owner's design system lives in a private checkout. The entry links
    # to it in place, so nothing is copied here and evaluation never reads
    # it; where the checkout is missing the link dangles and the skill is
    # simply absent.
    r1-design = catalog [ "web" "design" ] "Apply the owner's house design system to a UI" {
      source = "${homeDir}/Develop/github.com/r1cA18/r1-design/skill";
      detect = web;
    };

    # The rich reply blocks the r1 app renders. The app repository holds the
    # one copy (skill text, schema and test vectors), linked in place like
    # r1-design.
    r1-rich-reply = baseline [ "r1" "reply" ] "Rich reply blocks for the r1 app (links, images, places, products, actions)" {
      source = "${homeDir}/Develop/github.com/r1cA18/r1-mobile/skill";
    };

    # MCP servers. Context7 and DeepWiki cost a few tool schemas each.
    context7 = {
      kind = "mcp";
      tier = "baseline";
      tags = [ "docs" ];
      description = "Current library documentation (Context7; an API key is optional)";
      source = "nixpkgs#context7-mcp";
      mcp.local.command = lib.getExe pkgs.context7-mcp;
    };
    deepwiki = {
      kind = "mcp";
      tier = "baseline";
      tags = [ "docs" ];
      description = "Questions about public GitHub repositories (DeepWiki, no key)";
      source = "https://mcp.deepwiki.com/mcp";
      mcp.local.url = "https://mcp.deepwiki.com/mcp";
    };
    # mekiki's own MCP server (stdio): the same read-only discovery and
    # verification as the CLI, for clients that prefer tools over a shell.
    mekiki-mcp = {
      kind = "mcp";
      tier = "catalog";
      tags = [
        "research"
        "security"
      ];
      description = "OSS discovery, comparison and anti-slopsquatting checks over MCP (mekiki)";
      source = "github:sahenjp/mekiki v2026.12.8 (nix/pkgs/mekiki)";
      mcp.local = {
        command = lib.getExe pkgs.mekiki;
        args = [ "mcp" ];
      };
    };
    # Monid: one account for many paid data endpoints (web search and
    # scraping, social platforms, enrichment, maps, reviews). discover and
    # inspect are free, run is billed per call to the Monid wallet. Signs in
    # with OAuth in the browser per client; enable it only where the owner
    # signed in. The CLI (npm) is not installed: the MCP server needs none.
    monid = {
      kind = "mcp";
      tier = "catalog";
      tags = [
        "research"
        "web"
        "paid"
      ];
      description = "Paid per-call data tools behind one account: search, scraping, social, enrichment (Monid; OAuth)";
      source = "https://mcp.monid.ai/v1";
      mcp.local.url = "https://mcp.monid.ai/v1";
    };
    # Runs from the Workfolio checkout (bun install done there). The URL and
    # the group's token come from r1hn's [env.<group>], never from this file.
    workfolio-mcp = {
      kind = "mcp";
      tier = "catalog";
      tags = [ "work" ];
      description = "Workfolio over its API, scoped to the session group's token";
      source = "workfolio mcp/ (private repository checkout)";
      mcp.local = {
        command = lib.getExe pkgs.bun;
        args = [
          "run"
          "${homeDir}/Develop/github.com/r1cA18/workfolio/mcp/index.ts"
        ];
        env = {
          WORKFOLIO_URL = "env:WORKFOLIO_URL";
          WORKFOLIO_TOKEN = "env:WORKFOLIO_TOKEN";
          WORKFOLIO_MCP_TOOLS = "env:WORKFOLIO_MCP_TOOLS";
        };
      };
    };
    # r1-life holds the owner's Google tokens on the Linux server (private
    # repository checkout, bun install done there); agents get only its MCP
    # bearer. Its stdio shim forwards to r1-life's HTTP endpoint and reads the
    # bearer from the file --token names: a path, never the value. Put the
    # token there (mode 0600) by hand. Other hosts reach its stdio shim
    # over ssh; the remote shell expands $HOME.
    r1-life-mcp = {
      kind = "mcp";
      tier = "catalog";
      tags = [
        "personal"
        "secretary"
      ];
      description = "Policy-checked r1-life MCP for Google Calendar (read/write), Gmail, Drive, Contacts, Weather and iPhone Health/Reminders/Location (tokens stay in r1-life)";
      source = "r1-life mcp-stdio (private repository checkout)";
      hosts = [ "linux" ];
      mcp.local = {
        command = lib.getExe pkgs.bun;
        args = [
          "run"
          "${homeDir}/Develop/github.com/r1cA18/r1-life/src/main.ts"
          "mcp-stdio"
          "--token"
          "file:${homeDir}/.config/r1-life/mcp-token"
        ];
      };
      mcp.remote = {
        command = "/usr/bin/ssh";
        args = [
          "-T"
          "homelab"
          "$HOME/.nix-profile/bin/bun"
          "run"
          "$HOME/Develop/github.com/r1cA18/r1-life/src/main.ts"
          "mcp-stdio"
          "--token"
          "file:$HOME/.config/r1-life/mcp-token"
        ];
      };
    };
    # r1-chat secretary bridge holds a verified owner Matrix E2EE device on the
    # Linux server (loopback port 8012); agents get only its policy-checked MCP
    # bearer token. Its stdio proxy reads the token from the file --token names
    # (never the value), locally on homelab or over ssh from other hosts.
    r1-chat-mcp = {
      kind = "mcp";
      tier = "catalog";
      tags = [
        "personal"
        "secretary"
      ];
      description = "Policy-checked r1-chat secretary MCP for reading and sending allowlisted bridged messages (LINE, Discord, Slack, Signal, Instagram, Meta, X, Telegram, WhatsApp)";
      source = "r1-chat deploy/secretary mcp-stdio (private repository checkout)";
      hosts = [ "linux" ];
      mcp.local = {
        command = lib.getExe pkgs.bun;
        args = [
          "run"
          "${homeDir}/Develop/github.com/r1cA18/r1-chat/deploy/secretary/src/mcp-stdio.ts"
          "--url"
          "http://127.0.0.1:8012"
          "--token"
          "file:${homeDir}/Develop/github.com/r1cA18/r1-chat/deploy/data/secretary/secrets/api-token"
        ];
      };
      mcp.remote = {
        command = "/usr/bin/ssh";
        args = [
          "-T"
          "homelab"
          "$HOME/.nix-profile/bin/bun"
          "run"
          "$HOME/Develop/github.com/r1cA18/r1-chat/deploy/secretary/src/mcp-stdio.ts"
          "--url"
          "http://127.0.0.1:8012"
          "--token"
          "file:$HOME/Develop/github.com/r1cA18/r1-chat/deploy/data/secretary/secrets/api-token"
        ];
      };
    };
    aside-mcp = {
      kind = "mcp";
      tier = "baseline";
      tags = [
        "browser"
        "mac"
      ];
      description = "Aside browser agent and repl over MCP; remote hosts reach the Mac";
      source = "Aside CLI (self-updating, ~/.local/bin/aside)";
      hosts = [ "mac" ];
      fallback = "agent-browser";
      mcp.local = {
        command = aside;
        args = [ "mcp" ];
      };
      mcp.remote = {
        command = aside;
        args = [
          "mcp"
          "--host"
          "remote"
        ];
      };
    };
    aside-computer-use = {
      kind = "mcp";
      tier = "catalog";
      tags = [
        "mac"
        "computer-use"
      ];
      description = "Native app control through Aside Computer Use";
      source = "Aside CLI";
      hosts = [ "mac" ];
      mcp.local = {
        command = aside;
        args = [
          "mcp"
          "--computer-use"
        ];
      };
    };
    playwright = {
      kind = "mcp";
      tier = "catalog";
      tags = [
        "browser"
        "web"
      ];
      description = "Playwright browser control over MCP";
      source = "nixpkgs#playwright-mcp";
      detect = web;
      mcp.local.command = lib.getExe pkgs.playwright-mcp;
    };
    chrome-devtools = {
      kind = "mcp";
      tier = "catalog";
      tags = [
        "browser"
        "web"
        "pinned runner"
      ];
      description = "Chrome DevTools: performance traces, console and network";
      source = "npm chrome-devtools-mcp 1.13.0 (pinned runner; not in nixpkgs)";
      detect = web;
      mcp.local = {
        command = lib.getExe' pkgs.nodejs "npx";
        args = [
          "-y"
          "chrome-devtools-mcp@1.13.0"
        ];
      };
    };
    # Meta VR CLI (formerly hzdb): the npm package fetches Meta's binary for
    # its version, checked against a sha256 it carries, into ~/.metavr. About
    # 50 tools, so it is enabled per project only.
    metavr = {
      kind = "mcp";
      tier = "catalog";
      tags = [
        "vr"
        "pinned runner"
      ];
      description = "Meta Quest development: screenshots, logs, apps, traces and Meta's docs (Meta VR CLI)";
      source = "npm @meta-quest/metavr 1.12.1 (pinned runner; not in nixpkgs)";
      hosts = [ "mac" ];
      detect.contains."Cargo.toml" = [ "openxr" ];
      mcp.local = {
        # Undocumented switch: stops the essential telemetry too, which
        # `metavr telemetry disable` keeps. Recheck it when the pin moves.
        # Set through env(1) because `env` here takes secret references only.
        command = lib.getExe' pkgs.coreutils "env";
        args = [
          "METAVR_DISABLE_TELEMETRY=1"
          (lib.getExe' pkgs.nodejs "npx")
          "-y"
          "@meta-quest/metavr@1.12.1"
          "mcp"
          "server"
        ];
      };
    };
    mcp-nixos = {
      kind = "mcp";
      tier = "catalog";
      tags = [ "nix" ];
      description = "NixOS, Home Manager and nix-darwin options and packages";
      source = "nixpkgs#mcp-nixos";
      detect.files = [
        "flake.nix"
        "*.nix"
      ];
      mcp.local.command = lib.getExe pkgs.mcp-nixos;
    };
    sosumi = {
      kind = "mcp";
      tier = "catalog";
      tags = [ "swift" ];
      description = "Apple developer documentation and HIG as Markdown (sosumi.ai)";
      source = "https://sosumi.ai/mcp";
      detect = swift;
      mcp.local.url = "https://sosumi.ai/mcp";
    };
    serena = {
      kind = "mcp";
      tier = "catalog";
      tags = [
        "code"
        "pinned runner"
      ];
      description = "Symbol-level code navigation through language servers";
      source = "github:oraios/serena v2.1.0 (pinned runner; not in nixpkgs)";
      mcp.local = {
        command = lib.getExe' pkgs.uv "uvx";
        args = [
          "--from"
          "git+https://github.com/oraios/serena@v2.1.0"
          "serena"
          "start-mcp-server"
        ];
      };
    };
    github = {
      kind = "mcp";
      tier = "off";
      tags = [ "github" ];
      description = "GitHub MCP server; gh covers most of it at no schema cost";
      source = "nixpkgs#github-mcp-server";
      mcp.local = {
        command = lib.getExe pkgs.github-mcp-server;
        args = [ "stdio" ];
        env.GITHUB_PERSONAL_ACCESS_TOKEN = "env:GH_TOKEN";
      };
    };
    fetch = {
      kind = "mcp";
      tier = "catalog";
      tags = [ "web" ];
      description = "Fetch a URL as Markdown, for clients without a fetch tool";
      source = "nixpkgs#mcp-server-fetch";
      clients = [
        "codex"
        "antigravity"
        "dsh"
      ];
      mcp.local.command = lib.getExe pkgs.mcp-server-fetch;
    };

    # Plugins, as each client names them.
    claude-codex = {
      kind = "plugin";
      tier = "baseline";
      tags = [ "agents" ];
      description = "Ask Codex from Claude Code";
      source = "github:openai/codex-plugin-cc";
      clients = [ "claude" ];
      plugin.claude = {
        name = "codex@openai-codex";
        marketplace = "openai-codex";
        source = {
          source = "github";
          repo = "openai/codex-plugin-cc";
        };
      };
    };
    claude-antigravity = {
      kind = "plugin";
      tier = "baseline";
      tags = [ "agents" ];
      description = "Ask Antigravity from Claude Code";
      source = "github:yuting0624/antigravity-for-claude-code";
      clients = [ "claude" ];
      plugin.claude = {
        name = "antigravity@antigravity-for-claude-code";
        marketplace = "antigravity-for-claude-code";
        source = {
          source = "github";
          repo = "yuting0624/antigravity-for-claude-code";
        };
      };
    };
  }
  // codexPlugins
  // tools;

  # Codex plugins enabled today. The advisor's marketplace is a flake input
  # (codex.nix also runs `codex plugin add` for it in the default directory).
  codexPlugin = name: description: {
    kind = "plugin";
    tier = "baseline";
    tags = [ "codex" ];
    inherit description;
    source = name;
    clients = [ "codex" ];
    plugin.codex.name = name;
  };
  codexPlugins = {
    codex-claude-advisor = codexPlugin "claude-code-advisor@claude-plugin-codex" "Ask local Claude Code from Codex" // {
      source = "github:yanchuk/claude-plugin-codex";
      plugin.codex = {
        name = "claude-code-advisor@claude-plugin-codex";
        marketplace = "claude-plugin-codex";
        source = {
          source_type = "local";
          source = "${inputs.claude-plugin-codex}";
        };
      };
    };
    codex-google-calendar = codexPlugin "google-calendar@openai-curated" "Google Calendar in Codex";
    codex-github = codexPlugin "github@openai-curated" "GitHub in Codex";
    codex-browser-use = codexPlugin "browser-use@openai-bundled" "Browser use in Codex";
    codex-browser = codexPlugin "browser@openai-bundled" "Codex browser";
    codex-chrome = codexPlugin "chrome@openai-bundled" "Chrome in Codex";
    codex-documents = codexPlugin "documents@openai-primary-runtime" "Documents in Codex";
    codex-pdf = codexPlugin "pdf@openai-primary-runtime" "PDF in Codex";
    codex-spreadsheets = codexPlugin "spreadsheets@openai-primary-runtime" "Spreadsheets in Codex";
    codex-presentations = codexPlugin "presentations@openai-primary-runtime" "Presentations in Codex";
  };

  # Tools on PATH: no context cost. The r1hn-capabilities skill names them.
  tools = {
    # OSS discovery and package checks: `mekiki discover|compare|verify|
    # audit|inspect|alternatives --json`, GitHub, registries and HN, no key
    # (GITHUB_TOKEN or gh auth raises the rate limit). Read only.
    mekiki =
      tool "Find, compare and verify OSS packages and repos before adopting them (mekiki)" pkgs.mekiki
      // {
        tags = [
          "tool"
          "research"
          "security"
        ];
        source = "github:sahenjp/mekiki v2026.12.8 (nix/pkgs/mekiki)";
      };
    # Only `python3.13`, so the system `python3` stays as it is.
    python3-13 =
      tool "Python 3.13 as python3.13, for skills that need 3.12+ (last30days)"
        (
          pkgs.runCommand "python3.13" { } ''
            mkdir -p $out/bin
            ln -s ${pkgs.python313}/bin/python3.13 $out/bin/python3.13
          ''
        )
      // {
        source = "nixpkgs#python313";
      };
    yt-dlp = tool "Download video, audio and subtitles" pkgs.yt-dlp;
    ffmpeg = tool "Convert and cut audio and video" pkgs.ffmpeg;
    markitdown = tool "Any document to Markdown" pkgs.markitdown;
    pandoc = tool "Convert between document formats" pkgs.pandoc;
    duckdb = tool "SQL over CSV, Parquet and JSON" pkgs.duckdb;
    sqlite = tool "SQLite shell" pkgs.sqlite;
    ast-grep = tool "Structural code search and rewrite" pkgs.ast-grep;
    ripgrep = tool "Fast text search" pkgs.ripgrep;
    jq = tool "JSON processing" pkgs.jq;
    mermaid-cli = tool "Render Mermaid diagrams (mmdc)" pkgs.mermaid-cli;
    d2 = tool "Render D2 diagrams" pkgs.d2;
    gh = tool "GitHub CLI" pkgs.gh;
    whisper-cpp = tool "Local speech to text" pkgs.whisper-cpp;
  };

  adoptedDir = ./adopted;
  adopted = lib.foldl' (acc: file: acc // import (adoptedDir + "/${file}")) { } (
    builtins.filter (lib.hasSuffix ".nix") (builtins.attrNames (builtins.readDir adoptedDir))
  );

  # Skills the sources provide that nobody classified yet.
  undecided = lib.mapAttrs (_: found: {
    kind = "skill";
    tier = "off";
    tags = [ "unclassified" ];
    description = "Found in source ${found.source}; not classified yet";
  }) (removeAttrs discovered (builtins.attrNames curated));
in
undecided // curated // adopted
