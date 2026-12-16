# dotfiles

## 最初に読むこと

Nix構成・ファイル配置・symlink・OS分岐を変更するときは`docs/architecture.md`の関連節を参照する。
agent資産の配布・製品間の境界・運用を変更するときは`docs/agent-platforms.md`も参照する。

このファイルには以下が記載されている：

- ディレクトリ構造と各ファイルの役割
- 何を追加/変更したい時にどのファイルを編集するか
- シンボリックリンクの管理方法
- OS分岐パターン

## このリポジトリでの agent 運用

- 共有 instruction は `agents/INSTRUCTIONS.md` + `agents/rules/`
- project-specific な運用はこの `AGENTS.md` と `docs/agent-platforms.md` に置く
- `Claude Code` 専用の hooks / plugin / runtime state と、`Codex` 専用の agents / config は分離して管理する
- 再利用したい workflow は `agents/skills/` に置き、片方の製品専用機能に閉じ込めない

## 実務ルール

Codexは当面サブエージェントを使わない。探索・実装・reviewを主agentで行い、他CLIやbridgeを経由した委譲もしない。詳細は`codex/rules/orchestration.md`を参照する。所有者が明示的に方針を変更するまで継続する。

- Nix 環境ではグローバルインストール禁止。`comma` か `nix run` / `nix shell` を使う
- Web 検索とページ取得は組み込みの Web ツールを使う
- ブラウザ操作は `agent-browser` 優先
- 検証範囲は変更の影響に合わせる。不具合は可能なら変更前に再現し、修正後に関連する検証を実行する
- `Codex` では `.codex/agents/`、`Claude Code` では `claude/agents/` を使う
- 共通化したい skill は `agents/skills/` を source of truth にする

## 移行途中と保管用のfile

どれもhostの構成からは読まれない。ownerの指示なしに本番の構成へ戻したり消したりしない。

- `nvim-next/`: LazyVimを使わないNeovim設定の試用版。Nixは読まず`~/.config/nvim-next`への手動symlinkで使う。`nvim/`へ採用するか消すかはownerが決める。それまで`nvim/`の変更をここへ写さない
- `experiments/`: 本番に入る前の検証用code。`scripts/check`のunit testとCIの対象外。採用するときは正しい場所へ移し、testを`scripts/test.sh`に足す
- `archive/`: 置き換えられた機構の保管場所。参照用で、直したり新しく読み込んだりしない。役目を終えたら消してよい
- `nix/home-manager/hosts/olympus-legacy.nix`: homelabでは2026-11-15から`dotfiles.olympus.legacyUnits.enable = false`で止めている。2026-12-15以降に、旧unitへ戻す必要がないことを確かめてからfileとhomelab.nixのimportと設定を消す

## 概要

macOS/Linux用のdotfiles。Nix (nix-darwin + home-manager) で管理。

## クイックリファレンス

| やりたいこと           | 編集ファイル                                                                           |
| ---------------------- | -------------------------------------------------------------------------------------- |
| CLIツール追加          | `nix/home-manager/programs/packages.nix`                                               |
| Android開発環境        | `nix/home-manager/programs/android.nix`                                                |
| GUIアプリ追加 (macOS)  | `nix/darwin/configuration.nix` の `homebrew.casks`                                     |
| エイリアス追加         | `nix/home-manager/programs/zsh.nix`                                                    |
| 環境変数/PATH          | `nix/home-manager/programs/packages.nix`                                               |
| Git設定                | `nix/home-manager/programs/git.nix`                                                    |
| Neovim設定             | `nvim/` ディレクトリ                                                                   |
| Ghostty設定            | `nix/home-manager/programs/ghostty.nix`                                                |
| Karabiner設定          | `karabiner/karabiner.json`                                                             |
| Agent Skills管理       | `nix/home-manager/programs/agent-skills.nix`(source)                                   |
| skill/MCP/pluginの分類 | `agents/capabilities/catalog.nix`、更新は`dot update`、詳細は`docs/agent-platforms.md` |
| 秘密(API key、.p8)     | 1Passwordが正本。`docs/guides/1password.md`                                            |
| account管理 (r1hn)     | `nix/home-manager/programs/r1hn.nix`、詳細は`docs/guides/r1hn.md`                      |
| dsh package            | `nix/pkgs/deepseek-harness/`                                                           |
| Syncthingの除外        | `nix/home-manager/programs/syncthing.nix`                                              |
| r1 code・r1hnの運用    | `docs/guides/r1hn.md`                                                                  |
| スキル追加/編集        | `agents/skills/` ディレクトリ                                                          |
| Claude ルール          | `claude/rules/` ディレクトリ                                                           |
| Claude フック          | `claude/hooks/` ディレクトリ                                                           |
| repoの検査とCI         | `scripts/check`、雛形は`templates/repo-check/`、詳細は`docs/guides/repo-checks.md`     |
| Codex設定              | `nix/home-manager/programs/codex.nix`                                                  |
| Windows PC (rwc)       | `windows/`、詳細は`docs/guides/windows.md`                                             |
| グローバル指示         | `agents/INSTRUCTIONS.md` + `agents/rules/`                                             |

## シンボリックリンク設定済み

以下は home-manager により自動でシンボリックリンクが設定される：

- `nvim/` -> `~/.config/nvim`
- `karabiner/karabiner.json` -> `~/.config/karabiner/karabiner.json`
- `agents/skills/` -> `~/.claude/skills/` + `~/.codex/skills/` (agent-skills-nix 経由で同期)
- Ghostty の設定は `nix/home-manager/programs/ghostty.nix` から生成される
- `~/.codex/config.toml` は `nix/home-manager/programs/codex.nix` から生成される

## ビルド

```bash
dot apply  # 短縮形はdr。macOS全体 / LinuxのHome Managerだけを適用
dot update  # flake・native tool・Homebrewを更新。適用はしない
dot server apply  # Linuxのsystem設定とHome Managerを一括適用
dot help  # subcommand一覧
```

## 詳細ドキュメント

- `docs/architecture.md` - 構造と開発ガイド（Codex向け）
- `docs/agent-platforms.md` - Codex / Claude Code の役割分担と移行方針
- `nix/docs/guide.md` - 共通運用ガイド
- `nix/docs/cheatsheet.md` - コマンドチートシート
