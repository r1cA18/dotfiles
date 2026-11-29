# Ubuntu Desktop セットアップガイド

home-manager (standalone) を使った Ubuntu Desktop 26.04 LTS環境のセットアップと運用方法。
`linux-desktop.nix` により `targets.genericLinux` (XDG/デスクトップ統合) と
`fonts.fontconfig` (フォント解決) が自動で有効になる。

## 目次

1. [初回セットアップ](#初回セットアップ)
2. [日常の運用](#日常の運用)
3. [Linux 固有の設定](#linux-固有の設定)
4. [macOS との違い](#macos-との違い)
5. [トラブルシューティング](#トラブルシューティング)

---

## 初回セットアップ

### 0. Bootstrap 依存のインストール

Nix を入れる前に必要な最小限のツールは、Ubuntu 側で入れる。
`curl` は home-manager 適用後にも Nix package として入るが、Nix installer
を取得する段階ではまだ Nix が使えない。

```bash
sudo apt update
sudo apt full-upgrade -y
sudo apt install -y \
  ca-certificates \
  curl \
  git \
  python3 \
  xz-utils
```

SSH・rsyncを含むsystem packageは`server-apply`が管理する。

### 1. Nix インストール

```bash
curl --proto '=https' --tlsv1.2 -sSf -L https://install.determinate.systems/nix | sh -s -- install
```

ターミナルを再起動。

### 2. リポジトリ clone

```bash
git clone https://github.com/r1cA18/dotfiles.git ~/dotfiles
```

### 3. system設定

Docker・Tailscale・SSH・firewall・power設定・desktop appはAnsibleで管理する。実行するAnsibleとHome Managerはflakeで固定し、一つのNix appから適用する。

```bash
cd ~/dotfiles
nix run .#server-apply
```

詳細は[`server/README.md`](../../server/README.md)を参照。

### 4. 適用される内容

前節の`server-apply`がUbuntu systemとHome Managerを続けて適用する。これで以下が自動的にセットアップされる。

- CLI ツール (Node.js, ripgrep, fd など)
- Zsh + oh-my-zsh + Powerlevel10k
- Git, Neovim の設定
- Ghostty 設定
- login shell

適用後に一度logoutして入り直す。これでlogin shellと追加groupが反映される。

### 5. フォント設定

`nerd-fonts.jetbrains-mono` は `linuxPackages` 経由で `dr` 時に入り、
`fonts.fontconfig.enable` (linux-desktop.nix) によりキャッシュも自動で更新される。
ターミナルアプリのフォント設定で `JetBrainsMono Nerd Font` を選択するだけでよい。

### 6. 1Password desktop (SSH agent + git 署名)

SSH agent と git commit 署名は 1Password desktop を前提にしている。

Ansibleが公式`.deb`と署名済みAPT repositoryを導入する。その後1Passwordの設定でSSH Agentを有効化する。

- 未導入でも `dr` は通る。git 署名は op-ssh-sign (`/opt/1Password/op-ssh-sign`)
  が見つからない間は自動で無効化され、commit は無署名で通る
- 導入後にもう一度 `dr` すれば署名が自動で有効になる
- `SSH_AUTH_SOCK` は `~/.1password/agent.sock` を指す。1Password 起動前は
  agent 経由の鍵は使えないが、ssh 自体は通常の鍵認証にフォールバックする

### 7. Google ChromeとChatGPT desktop app

AnsibleがUbuntu向け公式`.deb`を導入する。各packageが追加する署名済みAPT repositoryから更新される。

```bash
google-chrome
chatgpt
```

Linux版はpreview。Computer Useは未対応。Wayland native modeはexperimentalなので通常はXWaylandを使う。

### 8. Agent CLIセットアップ

`programs.claude-code`は`package = null`でsettings・plugin宣言・更新channelを管理し、binary自体は公式installerで`~/.local/bin/claude`へ入れる。background auto-updateは無効で、以後は`dot update`から明示的に更新する。

Codexも同様に公式installerで`~/.local/bin/codex`へ入れる。Home Managerは未導入時に両方をbootstrapするため、通常は`dr`だけでよい。手動導入する場合は次を実行する。

```bash
curl -fsSL https://claude.ai/install.sh | bash
curl -fsSL https://chatgpt.com/codex/install.sh | bash
which claude    # ~/.local/bin/claude を指していることを確認
claude --version
which codex     # ~/.local/bin/codex を指していることを確認
codex --version
```

> **Warning**: 過去に `bun install -g @anthropic-ai/claude-code` を走らせていたマシンでは `~/.bun/bin/claude` の残骸が PATH 優先で拾われ、`claude native binary not installed` で起動失敗する。残骸を消してから公式インストーラを走らせる:
>
> ```bash
> bun remove -g @anthropic-ai/claude-code 2>/dev/null || rm -f ~/.bun/bin/claude
> rm -rf ~/.bun/install/global/node_modules/@anthropic-ai/claude-code
> ```

---

## 日常の運用

### 設定変更のフロー

```
1. system設定を含む変更は`nix run ~/dotfiles#server-apply`で適用
2. Home Managerだけの変更は`dr`で適用
3. 問題なければ git commit & push
```

### よく使うエイリアス

| Alias / Command | 説明                                                                             |
| --------------- | -------------------------------------------------------------------------------- |
| `dr`            | `dot apply` (`nh home switch ~/dotfiles -c r1ca18@homelab`) - user設定だけを適用 |
| `db`            | `dot build` (`nh home build ~/dotfiles -c r1ca18@homelab`) - ビルドのみ          |
| `dp`            | `dot generations` (`home-manager generations`) - 世代一覧                        |
| `dot update`    | flakeと関連ツールを更新                                                          |
| `dot server`    | `dot server apply`などで`nix run ~/dotfiles#server-<動作>`を実行                 |
| `ds`            | `dot search` - パッケージ検索                                                    |
| `dg`            | `dot clean` - 古い世代と store path を削除                                       |

### 定期メンテナンス

```bash
# 週1回: 依存を最新化
dot update && dr
git add flake.lock && git commit -m "chore: update flake.lock"

# 月1回: ディスク容量を確保
dg
```

---

## Linux 固有の設定

### home-manager で管理できること

- CLI ツール (`home.packages`)
- シェル設定 (`programs.zsh`)
- エディタ設定 (`xdg.configFile`)
- 環境変数 (`home.sessionVariables`)
- PATH (`home.sessionPath`)

### GUI アプリの管理

LinuxではHomebrewの代わりにAnsibleからsystem package managerを使用する。

```bash
cd ~/dotfiles
nix run .#server-apply
```

GUI app本体はNixの管理対象外。Google Chrome・ChatGPT・1Passwordは公式APT repositoryから更新する。

### Ghostty

Ghostty は GTK/OpenGL 周りで system library / GPU driver と密接に噛み合うため、
Ubuntu Desktop では Nix package を入れず、home-manager は
`~/.config/ghostty/config` だけ管理する。

本体は Ghostty 公式の binary package、Ubuntu の package、または Flatpak など
system 側の手段で入れる。`unable to acquire an OpenGL context` が出る場合は、
Ghostty 公式の [GTK OpenGL Context Errors](https://ghostty.org/docs/help/gtk-opengl-context)
に従い、system package 更新、GPU driver、Wayland/X11 の組み合わせを確認する。

### 設定ファイルのパス

| 設定    | パス                           |
| ------- | ------------------------------ |
| Neovim  | `~/.config/nvim/`              |
| Ghostty | `~/.config/ghostty/config`     |
| Zsh     | `~/.zshrc` (home-manager 管理) |

---

## macOS との違い

### 管理構造

| 項目         | macOS        | Linux                 |
| ------------ | ------------ | --------------------- |
| システム設定 | nix-darwin   | Ansible               |
| ユーザー設定 | home-manager | home-manager          |
| GUI アプリ   | Homebrew     | システムのpkg manager |

### コマンドの違い

| 操作         | macOS                                       | Linux                                         |
| ------------ | ------------------------------------------- | --------------------------------------------- |
| リビルド     | `nh darwin switch ~/dotfiles -H <hostname>` | `nh home switch ~/dotfiles -c r1ca18@homelab` |
| ロールバック | `darwin-rebuild --rollback`                 | 世代を指定して switch                         |

### 共通で動作するもの

- CLI ツール (Nix packages)
- Zsh + oh-my-zsh + Powerlevel10k + abbr
- Git 設定 (1Password 署名含む)
- SSH 設定 (1Password agent / homelab ホスト定義)
- Neovim 設定
- Ghostty 設定
- Claude Code / Codex 設定一式 (settings, rules, hooks, commands, agents, skills)
- Syncthing / atuin / zoxide / direnv / comma

### macOS 専用

- Homebrew 管理
- macOS システム設定 (Dock, Finder など)
- Touch ID for sudo
- Karabiner

---

## トラブルシューティング

### Zsh が起動しない

```bash
# Zsh が正しくインストールされているか確認
which zsh
ls -la ~/.nix-profile/bin/zsh

# パスが通っているか確認
echo $PATH | grep nix
```

### home-manager コマンドが見つからない

```bash
# パスを通す
export PATH="$HOME/.nix-profile/bin:$PATH"

# または nh で実行
nh home switch ~/dotfiles -c r1ca18@homelab
```

### リビルドが失敗する

```bash
# 詳細エラーを確認
nh home switch ~/dotfiles -c r1ca18@homelab --show-trace

# local変更と直前の正常commitを確認する
cd ~/dotfiles
git status --short
git diff
git log -1 --oneline
```

### 特定の世代に戻したい

```bash
# 世代一覧を確認
home-manager generations

# 特定の世代に切り替え
/nix/store/xxx-home-manager-generation/activate
```

### ディスク容量が足りない

```bash
dg   # 古い世代を削除

# より強力なクリーンアップ
nix-collect-garbage -d
nix store gc
```

---

## 新しい Linux マシンへの移行

新しい実機への完全移行は[`server/README.md`](../../server/README.md)をsource of truthとする。Bootstrap・Syncthing・Home Assistant再デプロイ・検証を記載順に実行する。

---

## Tips

### WSL2 での利用

WSL2はhomelabと別のprofile`r1ca18@rwc`を使う。手順は[Windows PCガイド](../../docs/guides/windows.md)を参照。
