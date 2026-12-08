---
title: dotfilesの構造レビュー
created: 2026-11-29
type: research
tags: [dotfiles, nix, architecture]
---

# dotfilesの構造レビュー

`feature/windows-setup`(`main`にWindowsとWSLを足した状態)を読み、公開されているNixのdotfilesと比べた。[確認]はファイルや実行で確かめたこと、[意見]は判断を示す。

## 1. 結論

agent資産の管理と検査の入口(`scripts/check`)は、比べたどのrepoよりも進んでいる。弱いのはhostの組み立て方と検証範囲の2点だ。flake-partsやdendritic patternへの全面移行は割に合わない。小さな整理を順に進めるのがいい。

## 2. 現状

- [確認] 層は`flake.nix`、`nix/flake/`、host、`nix/home-manager/home.nix`、`programs/*.nix`の順に重なる。`home.nix`は全hostで全moduleを読み込み、OSの違いは約19のmoduleの中で`isDarwin`と`isLinux`の分岐として書かれている
- [確認] host fileがあるのはhomelabとrwcだけで、Mac(RMB)にはない。Mac専用のmoduleは`nix/flake/configurations.nix`の`mkDarwinConfig`に直接書かれている
- [確認] `scripts/check full`は整形・lint・unit testだけを行い、`darwinConfigurations`と`homeConfigurations`を評価しない。CIの`build.yaml`は手動実行に限られている
- [確認] homelabのprofileは`inputs.r1hn.homeManagerModules.capabilities`を読み込む。そのため非対話の環境では評価が止まる。2026-11-29にhomelab上で、private repositoryの取得に失敗するのを観測した。`flake.nix`と`programs/r1hn.nix`の「CIは取得しない」という説明と矛盾している
- [確認] WSL用のAnsible playbook(現在は削除済み)は`server/ansible/playbook.yml`の一部と同じ作業をしている。対象はNixのcache、Tailscale、SSH
- [確認] 移行途中のものが残っている
  - `nix/home-manager/hosts/olympus-legacy.nix`
  - `archive/`
  - `experiments/`
  - どこからも使われていない`nvim-next/`
- [確認] `codex.nix`と`claude-code.nix`は、`config.home.homeDirectory`を使わずにhome directoryを計算し直している

## 3. 比較

| 観点             | このrepo                                                           | 比べた例                                                                                                                                |
| ---------------- | ------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------- |
| flakeの枠組み    | 素のflake                                                          | 素のflake: ryan4yin・mitchellh・dustinlyons・EmergentMind。flake-parts: srid/nixos-unified・mightyiam/dendritic。snowfall-libは保守終了 |
| hostとOSの分け方 | 共有moduleの中で分岐。Macにhost fileがない                         | `modules/{darwin,shared}`で分ける(dustinlyons)。`hosts/common/{core,optional}`とhostごとのfile(EmergentMind)                            |
| 任意の機能       | 全部読み込んでから`mkIf`で無効にする                               | 中核以外はhostごとにimportする(EmergentMind)                                                                                            |
| NixOSでないLinux | standaloneのHome ManagerとAnsible                                  | system-manager(Misterio77)                                                                                                              |
| WSL              | UbuntuとAnsibleとHome Manager                                      | NixOS-WSLのimage(mitchellh)                                                                                                             |
| Windows          | `winget configure`と`setup.ps1`                                    | chezmoiでfileだけを管理する                                                                                                             |
| agent資産        | `agents/`を正本にし、製品専用の部分だけ`claude/`と`codex/`に分ける | ryan4yinに部分的にあるだけ                                                                                                              |
| 検査             | `scripts/check`の3段階とagentのhook                                | 多くは`nix flake check`とCI                                                                                                             |

参照したもの:

- https://github.com/dustinlyons/nixos-config
- https://github.com/EmergentMind/nix-config
- https://github.com/mitchellh/nixos-config
- https://github.com/ryan4yin/nix-config
- https://github.com/Misterio77/nix-config
- https://github.com/srid/nixos-unified
- https://github.com/mightyiam/dendritic
- https://github.com/numtide/blueprint
- https://github.com/snowfallorg/lib
- https://learn.microsoft.com/en-us/windows/package-manager/configuration/

## 4. 推奨(優先順)

1. `scripts/check full`でhostを評価する。実行している機械と同じsystemの構成について、`nix eval`で`drvPath`を取るだけでいい。評価が壊れたhostを今は検出できないので、最も効果が大きい
2. r1hnとCIの矛盾を解く。CIにtokenを渡すか、r1hnを含まないhomelab用の構成をCIで使う。合わせて説明文を直す
3. `nix/home-manager/hosts/`にMac用の`rmb.nix`を作り、Mac専用のimportを`mkDarwinConfig`から移す。これで3つのhostが同じ形になる
4. OS全体に関わるmoduleを共有の一覧から外す
   - `aerospace`・`karabiner`・`aside`・`r1-chat-backup`はmacOS用のprofileから読み込む
   - `linux-desktop`はLinux用のprofileから読み込む
   - 値が少し違うだけのもの(fontやpath)は、今のまま`isDarwin`で分ける
5. `codex.nix`と`claude-code.nix`のhome directoryの計算を`config.home.homeDirectory`に置き換える
6. Ansibleの共通作業(Nixのcache・Tailscale・SSH)を、2つのplaybookが共有する`import_tasks`に切り出す
7. 移行途中のものに期限を付ける。`olympus-legacy.nix`の削除日を決め、`experiments/`・`archive/`・`nvim-next/`の扱いを`AGENTS.md`に書く

既に対応したこと: `nix/flake/development.nix`の`server`と`wsl`のcheckを、1つの関数`ansibleCheck`にまとめた。

## 5. 採用しないもの

- [意見] dendritic patternやflake-partsへの全面移行。hostが3つでNixOSもないので、全moduleを書き換える手間に見合わない。`dotfiles.r1hn.enable`などの既存のoptionとも方針がぶつかる
- [意見] snowfall-libとblueprint。前者は保守が終わっており、後者は実験段階でstandaloneのHome Managerに合わない
- [意見] system-managerやNixOS-WSLでAnsibleを置き換えること。動いているsystem層と重複し、homelabとWSLでUbuntuを揃えた利点も失う
- [意見] Windowsへのchezmoiの導入。Windows側で管理するのは設定fileではなくアプリとOS設定なので、`winget configure`のほうが合う
