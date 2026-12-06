# dotfiles アーキテクチャ & 開発ガイド

このドキュメントは Claude / Codex などの agent がこのリポジトリを理解し、適切に変更を加えるためのガイド。

## ディレクトリ構造

```
dotfiles/
├── CLAUDE.md                 # Claude向け指示（このドキュメントを参照）
├── flake.nix                 # flake エントリポイント
├── flake.lock                # flake ロックファイル
├── README.md                 # ユーザー向けクイックスタート
├── docs/                     # ドキュメント（このファイルを含む）
│   └── architecture.md       # このファイル
│
├── agents/                   # Claude / Codex 共有agent資産
│   ├── INSTRUCTIONS.md       # 共有instruction本体
│   ├── rules/                # 共有rule
│   ├── hooks/                # 製品非依存のhook実装
│   ├── scripts/              # workspace CLIと配置・探索の検証
│   └── skills/               # Agent Skillsのsource of truth
│
├── templates/workspace/     # 個人dotfilesに依存しないworkspace生成元
├── templates/repo-check/    # 各repoの scripts/check・CI・main保護の雛形
├── scripts/check            # このrepoの検査の入口 (fast / changed / full)
├── tests/                   # workspaceとaccount profileの回帰test
│
├── nix/                      # Nix設定（メイン）
│   ├── flake/                # flake outputの責務別定義
│   │   ├── configurations.nix # host構成とHome Managerの組み立て
│   │   ├── development.nix   # formatter・checks・devShell共通定義
│   │   └── apps.nix          # formatterとLinux server workflow
│   ├── ci/r1hn-stub/         # CIでprivateなr1hn inputの代わりに使うstand-in
│   ├── darwin/               # macOS専用 (nix-darwin)
│   │   └── configuration.nix # システム設定、Homebrew管理
│   │
│   ├── home-manager/         # ユーザー設定
│   │   ├── home.nix          # 全hostで共有するmodule
│   │   ├── profiles/         # OS専用moduleの一覧 (darwin.nix・linux.nix)
│   │   ├── hosts/            # host固有profile。home.nixとOSのprofileを読む
│   │   │   ├── rmb.nix       # Mac (RMB)
│   │   │   ├── homelab.nix   # Ubuntu homelabとSyncthing folder
│   │   │   ├── rwc.nix       # Windows PCのWSL (Ubuntu)
│   │   │   └── olympus-legacy.nix # r1hn jobsへ移行中のOlympus unit
│   │   └── programs/         # 各プログラムの設定
│   │       ├── packages.nix  # パッケージ、PATH、環境変数
│   │       ├── zsh.nix       # Zsh、abbr、help
│   │       ├── nh.nix        # nh 設定
│   │       ├── dot.nix       # dotfiles操作CLI (dot.sh)
│   │       ├── git.nix       # Git設定
│   │       ├── neovim.nix    # Neovim本体と開発ツール供給
│   │       ├── ghostty.nix   # Ghostty設定（programs.ghostty）
│   │       ├── karabiner.nix # Karabiner（karabiner/へのシンボリックリンク）
│   │       ├── claude-code.nix # Claude config symlink + MCP sync
│   │       ├── antigravity.nix # Antigravity CLI activation + updater
│   │       ├── aside.nix     # Aside CLI installer (macOS)
│   │       ├── r1hn.nix      # r1hn（account groupとagent起動。private input）
│   │       ├── r1hnd-service.nix # homelabとMacのr1hndとr1 code service
│   │       ├── syncthing.nix # Syncthingとvaultの.stignoreの配布
│   │       ├── devin.nix      # Devin CLI user config defaults (binary: r1hn.nix)
│   │       ├── nix-index.nix  # comma + nix-locate（nix-index-database）
│   │       └── p10k.zsh      # Powerlevel10kテーマ設定
│   │
│   ├── overlays/             # Nixpkgsオーバーレイ
│   ├── pkgs/                 # カスタムパッケージ
│   └── docs/                 # Nix運用ドキュメント
│       ├── guide.md          # 共通ガイド
│       ├── guide-macos.md    # macOS専用
│       ├── guide-ubuntu.md   # Ubuntu専用
│       └── cheatsheet.md     # コマンド一覧
│
├── nvim/                     # Neovim設定（~/.config/nvim へリンク）
│   ├── init.lua              # エントリポイント
│   └── lua/
│       ├── config/           # 基本設定
│       │   ├── options.lua
│       │   ├── keymaps.lua
│       │   ├── autocmds.lua
│       │   └── lazy.lua      # プラグインマネージャー設定
│       └── plugins/          # プラグイン設定
│
├── karabiner/               # Karabiner-Elements設定（macOS専用）
│   └── karabiner.json       # ~/.config/karabiner/へリンク
│
├── server/                  # Ubuntu systemとservice起動設定
│   ├── ansible/             # package・daemon・firewall・power・Compose起動
│   └── README.md            # bootstrap・data同期・検証
│
├── windows/                 # Windows PC (rwc)。詳細はdocs/guides/windows.md
│   ├── setup.ps1            # sshd・winget configure・WSL導入
│   ├── configuration.dsc.yaml # wingetのアプリとOS設定
│   └── wsl/                 # WSL内のsystem設定 (Ansible) とwsl-apply
│
├── claude/                  # Claude Code設定（~/.claude/へリンク）
│   ├── rules/               # ドメイン別ルール（常時ロード）
│   ├── hooks/               # 自動実行フック
│   ├── commands/            # スラッシュコマンド
│   ├── agents/              # カスタムエージェント
│   └── scripts/             # Claude補助スクリプト
│
├── .codex/                  # リポジトリローカル Codex assets
│   └── agents/              # Codex custom agents
│
└── codex/                   # Codex設定
    ├── hooks.json           # Codex lifecycle hook登録
    └── prompts/             # ~/.codex/prompts へリンク（skill呼び出し用）
```

## シンボリックリンク管理

home-managerが以下のシンボリックリンクを自動管理：

| ソース                                           | リンク先                                 | 管理ファイル                                       |
| ------------------------------------------------ | ---------------------------------------- | -------------------------------------------------- |
| `nvim/`                                          | `~/.config/nvim`                         | `neovim.nix` (mkOutOfStoreSymlink)                 |
| `programs.ghostty.settings`                      | `~/.config/ghostty/config`               | `ghostty.nix` (programs.ghostty)                   |
| `karabiner/karabiner.json`                       | `~/.config/karabiner/karabiner.json`     | `karabiner.nix` (mkOutOfStoreSymlink)              |
| `agents/skills/`                                 | `~/.claude/skills/` + `~/.codex/skills/` | `agent-skills.nix` (agent-skills-nix symlink-tree) |
| `programs.claude-code.settings` (attrset)        | `~/.claude/settings.json`                | `claude-code.nix` (Nix生成)                        |
| `agents/INSTRUCTIONS.md` + `agents/rules/`       | `~/.claude/CLAUDE.md`                    | `agent-instructions.nix` で結合                    |
| `claude/rules/`                                  | `~/.claude/rules/`                       | `claude-code.nix` (mkOutOfStoreSymlink)            |
| `claude/hooks/`                                  | `~/.claude/hooks/`                       | `claude-code.nix` (mkOutOfStoreSymlink)            |
| `claude/commands/`                               | `~/.claude/commands/`                    | `claude-code.nix` (mkOutOfStoreSymlink)            |
| `claude/agents/`                                 | `~/.claude/agents/`                      | `claude-code.nix` (mkOutOfStoreSymlink)            |
| `nix/home-manager/programs/codex.nix`            | `~/.codex/config.toml`                   | Nix生成の writable copy                            |
| 共有instruction + `codex/rules/orchestration.md` | `~/.codex/AGENTS.md`                     | `agent-instructions.nix`の`extraFiles`で追加       |
| `agents/INSTRUCTIONS.md` + `agents/rules/`       | `~/.gemini/GEMINI.md`                    | `agent-instructions.nix` で結合                    |
| `codex/hooks.json`                               | `~/.codex/hooks.json`                    | `codex.nix` (mkOutOfStoreSymlink)                  |
| `codex/prompts/`                                 | `~/.codex/prompts/`                      | `codex.nix` (mkOutOfStoreSymlink)                  |

Claude・Codex・dshのaccountは自作の基盤CLI `r1hn`で管理する。
`nix/home-manager/programs/r1hn.nix`がprivateなflake inputから`r1hn`を導入し、
`cl`と`cx`は`r1hn run`へ展開される。台帳は`~/.config/r1hn/`にありdotfilesでは管理しない。
詳細は[r1hnガイド](guides/r1hn.md)を参照。

flake input `r1hn`はprivate repositoryをHTTPSとgitのcredential helper(gh)で取得する。
どのhostの構成もcapabilities moduleを通してこのinputを読む。取得できない環境(CI)では`scripts/check full`が`nix/ci/r1hn-stub`で置き換えて評価する。
privateなinputから新しいoutputを読む場合はstubにも同じ名前のoutputを足す。
dshは`nix/pkgs/deepseek-harness/`のcustom packageでmacOSに入れる。
Linuxでは`r1hnd-service.nix`がhomelabに入れる。

homelabとMacは`nix/home-manager/programs/r1hnd-service.nix`を読み込み、r1hnd(`r1hn serve`)と
r1hn gatewayだけを使うr1 codeのserviceを置く。homelabはsystemd user service、Macはlaunchd agentである。
各serviceは台帳とbuildが揃うまで起動しない。
r1 codeのserverは`r1code-deploy`(`programs/r1code-deploy.sh`)が`~/.local/share/r1code/releases/`に版ごとにbuildし、`current`を切り替えて応答を確かめる。
同期されるvaultを書くのは`dotfiles.r1hn.serve.role = "primary"`のhomelabだけで、Macは既定の`coding`である。
Macのr1 code desktopはserverを同梱しないclientである。`r1code-deploy --desktop`がbuildしhomelabのupdate feedへ公開する。
homelabは`desktopFeed.serve`のsystemd user oneshotでfeedを`tailscale serve`に載せる。

## Agent 運用の基本方針

- 共有したい知識は `agents/skills/` と project docs に置く
- 製品非依存の hook 実装は `agents/hooks/` に置き、登録は各製品側で管理する
- Claude 固有の強制は `claude/hooks/`, `claude/rules/`, `claude/commands/`, `claude/agents/` に置く
- Codex 固有の custom agent は `.codex/agents/` に置く
- Codex custom prompt は deprecated なので、`codex/prompts/` には skill wrapper だけを置く
- Claude / Codex plugin 本体や runtime cache は source of truth にしない
- skill・MCP・plugin・toolの分類は `agents/capabilities/catalog.nix` に置き、`r1hn` が全client・全account dirへ投影する (r1hnのないhostは `programs/capabilities.nix` と `agent-skills.nix`)
- plugin 棚卸し結果は `docs/claude-plugin-audit.md` に残す

詳細: [docs/agent-platforms.md](./agent-platforms.md)

## Agent指示と自動検査の役割

常時必要な制約と用途別の知識を分ける。hookはイベントに応じた検査であり、文章上のinstruction優先順位とは別の仕組み。

```
Hook (イベント検査)  Rule (共通制約)  CLAUDE.md (共有指示)  Skill (用途別知識)
claude/hooks/      claude/rules/        agents/{INSTRUCTIONS,rules}  agents/skills/*/SKILL.md
```

| 階層      | 配置先                                     | 役割                               | 例                                           |
| --------- | ------------------------------------------ | ---------------------------------- | -------------------------------------------- |
| Hook      | `claude/hooks/*.sh`                        | 対象イベントの検査と助言           | emoji-guard, large-file-guard, ai-slop-guard |
| Rule      | `claude/rules/*.md`                        | ドメイン別の明示的指示             | tool-preferences, workflow                   |
| CLAUDE.md | `agents/INSTRUCTIONS.md` + `agents/rules/` | 共有の人格・行動原則               | 文体、調査、実装、検証                       |
| Skill     | `agents/skills/*/SKILL.md`                 | 複雑なドメイン知識（オンデマンド） | swift-dev-toolkit, video-editing             |

現在の登録と検査の限界は[hook運用](guides/agent-hooks.md)を参照する。未登録のscriptが自動実行されるとは考えない。

学習内容の蓄積先も役割で選択する:

- 機械的に判定できるもの → 既存検査との重複と誤検知を確認してHookを検討
- 明示的な指示が必要 → Rule 作成/更新
- 複雑なワークフロー知識 → Skill 作成
- CLAUDE.md への lessons 蓄積は避ける

## よくあるタスクと編集場所

### CLIツール/パッケージを追加

**編集:** `nix/home-manager/programs/packages.nix`

```nix
commonPackages = with pkgs; [
  # ここに追加
  ripgrep
  fd
];
```

macOS専用は `darwinPackages` に追加。

### Node系CLIを追加

**編集:** `nix/home-manager/programs/packages.nix`

`nixpkgs` にある CLI は `commonPackages` / `darwinPackages` に追加。
`nixpkgs` にない npm CLI は `nix/pkgs/<name>/` に custom package を作ってから `commonPackages` に追加。
詳細: [docs/guides/nix-npm-packages.md](guides/nix-npm-packages.md)

### GUIアプリを追加（macOS）

**編集:** `nix/darwin/configuration.nix`

```nix
homebrew.casks = [
  # ここに追加
  "firefox"
];
```

### シェルエイリアスを追加

**編集:** `nix/home-manager/programs/zsh.nix`

エイリアスは `cmd + desc` 形式で定義（ヘルプ自動生成のため）：

```nix
generalAliases = {
  myalias = {cmd = "some-command"; desc = "説明文";};
};
```

カテゴリ：

- `generalAliases` - 汎用（両OS共通）
- `nixCommonAliases` - Nix共通
- `nixDarwinAliases` / `nixLinuxAliases` - Nix OS別
- `dirDarwinAliases` / `dirLinuxAliases` - ディレクトリ移動
- `claudeAliases` - Claude Code関連

詳細: [docs/guides/alias-auto-help.md](guides/alias-auto-help.md)

### 環境変数を追加

**編集:** `nix/home-manager/programs/packages.nix`

```nix
home.sessionVariables = {
  EDITOR = "nvim";
  # ここに追加
};
```

### PATHを追加

**編集:** `nix/home-manager/programs/packages.nix`

```nix
home.sessionPath = [
  "$HOME/.local/bin"
  # ここに追加
];
```

### Git設定を変更

**編集:** `nix/home-manager/programs/git.nix`

### Neovim設定を変更

**編集:** `nvim/` ディレクトリ内のファイル

`nvim/` は out-of-store symlink なので編集は即反映（`dr` 不要）。プラグインは lazy.nvim が
`nvim/lazy-lock.json` で管理し、バイナリ / grammar は Nix (`neovim.nix`) が供給する。
詳細: [docs/guides/neovim.md](guides/neovim.md)

### Ghostty設定を変更

**編集:** `nix/home-manager/programs/ghostty.nix`

### カスタムスキルを追加

**編集:** `agents/skills/` に新しいディレクトリを作成し `SKILL.md` を配置

```
agents/skills/my-new-skill/
└── SKILL.md
```

追加したスキルのentryを `agents/capabilities/catalog.nix` に足してtierを決める。未記載のskillは`off`として一覧に出る。

Claude / Codex の両方で使いたいものは、plugin や command に閉じずまず `agents/skills/` を検討する。

### 外部スキルを追加

**編集:** `flake.nix`(input)、`nix/home-manager/programs/agent-skills.nix`(source)、`agents/capabilities/catalog.nix`(tier)

```nix
pdf = baseline [ "docs" ] "Read, fill and create PDF files" { };
```

### MCP server・plugin・skillのtierを変更

**編集:** `agents/capabilities/catalog.nix`

1 entry 1 attrsetで宣言する。`r1hn`が既定dirと各account dirの`.claude.json`・`settings.json`・`config.toml`・`mcp_config.json`へ管理keyだけをmergeする。
rebuildせずにtierを変えるときは`r1hn capability enable|disable ID`を使う。

### Karabiner設定を変更

**編集:** `karabiner/karabiner.json`

### Claude Code設定を変更

**編集:** `nix/home-manager/programs/claude-code.nix`

`~/.claude/settings.json` は `programs.claude-code.settings` の attrset から生成される。
Nix が source of truth なので、`dr` のたびにこの attrset の値で上書きされる。

### Claude の hooks / rules / commands / agents を変更

**編集:** `claude/` 以下の対応ディレクトリ

Claude 固有の強制や UX はここで管理する。共有知識を増やしたいときは `agents/skills/` や project docs を優先。

### Claude Codeコマンドを追加

**編集:** `claude/commands/` に `.md` ファイルを作成

```markdown
---
name: command-name
description: コマンドの説明
---

# Command Name

コマンドの指示...
```

### Claude Codeエージェントを追加

**編集:** `claude/agents/` に `.md` ファイルを作成

```markdown
---
name: agent-name
description: エージェントの説明
model: haiku
tools:
  - Read
  - Glob
---

# Agent Name

エージェントの指示...
```

### Codex設定を変更

**編集:** `nix/home-manager/programs/codex.nix`

`~/.codex/config.toml` は Nix から writable copy として生成される。
global な model / plugin / marketplace / MCP 設定は `codex.nix` に追加する。
Codex は user-level config を中心に扱うため、project flake で plugin や skill を切り替えない。

### Codex custom agent を追加

**編集:** `.codex/agents/*.toml`

Codex では Claude の Markdown agent 定義はそのまま使えない。role ごとに TOML で定義する。

### macOSシステム設定を変更

**編集:** `nix/darwin/configuration.nix` の `system.defaults`

## OS分岐パターン

片方のOSにしかないmodule(Mac専用のapp・launchd agent、Linuxのdesktop統合など)は`home.nix`に入れず、`nix/home-manager/profiles/darwin.nix`か`profiles/linux.nix`に入れる。各host fileは`home.nix`と自分のOSのprofileを読む。
値が少し違うだけのもの(fontやpath)は共有moduleの中で分岐する。

```nix
{ pkgs, lib, ... }:
let
  isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
  isLinux = pkgs.stdenv.hostPlatform.isLinux;
in {
  # 条件付き設定
  some.option = lib.mkIf isDarwin "darwin value";

  # リストのマージ
  packages = commonPkgs ++ (if isDarwin then darwinPkgs else linuxPkgs);
}
```

## ビルドコマンド

dotfilesの操作は実行file`dot`(`nix/home-manager/programs/dot.nix`と`dot.sh`)のsubcommandに揃える。一覧は`dot help`と`nix/docs/cheatsheet.md`を参照。

| OS                      | `dot`              | 実行内容                                     | エイリアス |
| ----------------------- | ------------------ | -------------------------------------------- | ---------- |
| macOS                   | `dot apply`        | `nh darwin switch ~/dotfiles -H <hostname>`  | `dr`       |
| Linux user設定          | `dot apply`        | `nh home switch ~/dotfiles -c r1ca18@<host>` | `dr`       |
| Linux system + user設定 | `dot server apply` | `nix run ~/dotfiles#server-apply`            | なし       |
| WSL system + user設定   | なし               | `nix run ~/dotfiles#wsl-apply`               | なし       |

更新は`dot update`が行う。各module所有の`dot-update-<段階>`を順に呼び、macOSでは最後に`brew update`と`brew upgrade`を実行する。Homebrewの更新はactivationでは行わない(`homebrew.onActivation.autoUpdate = false`)。

## 重要な注意事項

1. 変更後は対象に応じて`dr`または`dot server apply`でリビルド
2. **Nix設定のフォーマット**: `nix fmt` で整形可能
3. **パッケージ検索**: `nix search nixpkgs <name>` または https://search.nixos.org/packages
4. **home-managerオプション検索**: https://home-manager-options.extranix.com/
5. **nix-darwinオプション検索**: https://daiderd.com/nix-darwin/manual/index.html

## flake.nixの構造

- `inputs`: 依存関係（nixpkgs, home-manager, nix-darwin, nix-index-database, agent-skills-nix等）
- `outputs`: `nix/flake/`の定義を各systemへ配布する
- hostの追加・削除とprofile選択: `nix/flake/configurations.nix`
- formatter・check・開発shell: `nix/flake/development.nix`
- app entrypoint: `nix/flake/apps.nix`
- custom package一覧: `nix/pkgs/default.nix`。実装は`nix/pkgs/<name>/default.nix`
- host output:
  - `darwinConfigurations.RMB`: macOS workstation設定
  - `homeConfigurations."r1ca18@homelab"`: Ubuntu homelab設定
  - `homeConfigurations."r1ca18@rwc"`: Windows PCのWSL設定

### プロジェクトごとの開発環境を作る

dotfilesにはプロジェクト固有ツール（nodejs, pnpm, uv等）を入れない。各プロジェクトに `flake.nix` + `.envrc` を置く。

```bash
cd my-project
nix flake init -t github:akirak/flake-templates#minimal
git add flake.nix
echo "use flake" > .envrc
direnv allow
```

`.envrc` の扱いはプロジェクトごとに決める。必要ならローカル or リポジトリの `.gitignore` で管理する。
詳細: [docs/guides/project-env.md](guides/project-env.md)

## エコシステム全体の責務分離

r1エコシステムは3つのリポジトリで責務を分離し、相互の内部状態を直接書き換えない。

| リポジトリ                    | 責務                                                                                                                                                                                | 主な出力・観測ログ                                                                                                             |
| ----------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------ |
| `r1-harness` (`r1hn`/`r1hnd`) | 制御プレーンと分散実行基盤(アカウント・グループ・worker負荷/能力観測・`worker_exec`オフロード・双方向`worker_handoff`・マルチリポworkspace転送・`r1app` MCP・ACPスラッシュコマンド) | `$XDG_STATE_HOME/r1hn/telemetry/events.jsonl` (`r1hn telemetry` / `ecosystem_metrics`)                                         |
| `dotfiles`                    | 宣言的ホスト構成(Nix)・`workspace` CLI・端末ストレージ/workspaceライフサイクル(`developer-cleanup`)・エージェント向け共通スキル/ルール                                              | `~/.local/state/developer-cleanup/archive-log.jsonl`・`~/Develop/developer-cleanup/archived.md` (`developer-cleanup --report`) |
| `r1-code` / `r1-mobile`       | 対話UIクライアント(スレッド・プレビュー・モバイル操作)。バックエンド操作は`r1hnd`のHTTP/ACP API経由のみ                                                                             | 各クライアントのUI表示                                                                                                         |

グループはすべてのworkerで対等に扱い、特定の用途名(会社/個人)を理由にしたハードコード制限を置かない。端末間の分離はアカウントログインと明示設定(`[worker] stay_groups`)のみで行う。

## 既存ドキュメント

詳細な運用方法は以下を参照：

- `docs/guides/project-env.md` - プロジェクトごとの開発環境（flake + direnv + agent-skills）
- `docs/agent-platforms.md` - Claude / Codex / plugin / MCP の責務分離と移行方針
- `docs/claude-plugin-audit.md` - Claude plugin / runtime skill の棚卸し
- `docs/guides/skills.md` - Agent Skills運用ガイド（スキル一覧・追加方法）
- `nix/docs/guide.md` - 共通運用ガイド
- `nix/docs/cheatsheet.md` - コマンドチートシート
