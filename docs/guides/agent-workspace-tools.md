---
title: "AI agent作業環境のツール方針"
created: 2026-08-19
type: guide
tags: [agent-workspace, aerospace, herdr, raycast, hammerspoon]
---

# AI agent作業環境のツール方針

## 概要

AI coding agentを複数動かすためのterminal・window管理・launcherの責務を定義する。
keybindは実際の利用で必要性を確認してから追加する。

## 現在の構成

| ツール             | 担当                                  | 管理方法                          |
| ------------------ | ------------------------------------- | --------------------------------- |
| Ghostty            | terminal windowの表示・描画           | Homebrew cask + Home Manager設定  |
| Herdr              | agentのworkspace・tab・pane・状態表示 | 未導入                            |
| AeroSpace          | macOS全体のwindow配置・workspace移動  | Homebrew cask + Home Manager設定  |
| Raycast            | command palette・検索・ツール起動     | Homebrew cask                     |
| Karabiner-Elements | keyboard remap                        | Home Managerからdotfilesをsymlink |
| Hammerspoon        | gestureと条件付きautomation           | 未導入                            |

## 導入済みの決定

### Codex CLI

OpenAI公式installerで`~/.local/bin/codex`へ導入する。Home Managerのactivation (`setupCodex`) が未導入時だけbootstrapし、`dot update` (`codex`段階) で最新版へ更新する。account・sessionは`CODEX_HOME`ごとに分離し、共有configは`nix/home-manager/programs/codex.nix`から生成する。

### Antigravity CLI

Google公式installerで`~/.local/bin/agy`へ導入する。自己更新するnative binaryのためNix storeには置かない。`~/.local/bin`はHome ManagerでPATHに含め、Home Managerのactivation (`setupAntigravity`) により `dr` 時に自動インストール、`dot update` (`antigravity`段階) で最新へ更新する。

### Herdr

現在のNix構成には含めていない(packageへ未追加のまま残っていたflake inputは削除済み)。導入する場合は公式flakeのstable releaseをinputとして固定し、macOS/Linuxの共通packageに追加する。`herdr`はagent用のpane・tab・workspace管理だけを担当する。

CodexとClaude Codeのintegration installerは、設定ファイルを書き換える可能性がある。Codex設定はNixから再生成するため、必要なintegration設定は内容を確認してから宣言的に管理する。

### AeroSpace

公式推奨のHomebrew cask `nikitabobko/tap/aerospace`で導入する。設定は`nix/home-manager/programs/aerospace.nix`から`~/.config/aerospace/aerospace.toml`を生成する。

- Workspaceは1-10を常に維持する
- 1-5はmain monitorへ割り当てる
- 6-10はsecondary monitorへ割り当てる。monitorが1台の場合はmainに載る
- Monitor名に依存しないため内蔵画面と外部画面のどの組み合わせでも同じ配置になる
- `alt-1`-`alt-0`でworkspaceを切り替える
- `alt-shift-1`-`alt-shift-0`でwindowをworkspaceへ移動する
- Monitor間はworkspaceではなくwindowを移動する
- 操作はmoNa2のZMK Window layerから送る。キー配置は`r1cA18/zmk-config-moNa2-v2`のREADMEで管理する

#### 画面輝度キーとの衝突確認

2026-12-07時点で`nix/home-manager/programs/aerospace.nix`と`karabiner/karabiner.json`を確認した結果、画面輝度キーと衝突するbindingは無い。

- AeroSpaceのbindingはすべて`alt`(Option)修飾付きの文字・数字・`comma`・`period`・`tab`・`space`で、輝度キー(F1/F2・fnキー・media key)は使わない
- Karabinerのsimple modificationとcomplex modificationは文字キーのremapと`Right cmd`・`caps_lock`だけで、輝度キーを書き換えない
- `Option+輝度キー`はmacOSの輝度の微調整に使われる。AeroSpaceは`alt`+輝度キーをbindしないため競合しない
- 実機でキーが効かない場合の原因はAeroSpace以外(外部displayの輝度制御可否・キーボード側のlayer)を先に疑う。ZMKのlayerに輝度キーを置く場合は`alt`修飾が付かない層に置く

実機での最終確認は未実施。

AeroSpaceは設定に不正なkeyがあると再読み込みに失敗し、古い設定のまま動き続ける。設定を変えたら`dr`の後に`aerospace reload-config --dry-run`で検証する。

## 保留した設定

### Keybind

動画で紹介されたdirect keybindはすぐに追加しない。Ghostty、Herdr、AeroSpaceがそれぞれkeybindを持つため、先に素の操作を使って責務と頻度を確認する。

特に`Cmd+Q`と`Cmd+W`はmacOSの終了・windowを閉じる操作と衝突しやすいため、Herdrのtab移動には使わない。

`continue`の入力自動化も保留する。導入する場合はGhosttyを前面にしたときだけ有効にし、文字入力だけに留めてEnterは手動で押す。

### Hammerspoon

HammerspoonはAeroSpaceやKarabinerの代替にしない。次のような他ツールで完結しないautomationが必要になったときだけ導入する。

- trackpad gestureからAeroSpace workspaceを切り替える
- display接続・切断時にwindow配置を切り替える
- appの起動状態に応じた条件付きautomationを実行する

設定を導入する場合は`hammerspoon/`をdotfilesで管理し、`~/.hammerspoon`へHome Managerからsymlinkする。

### Raycast

公開extensionは次を候補とする。

- AeroSpace Tiling Window Manager: AeroSpaceのshortcut表示・設定ファイルを開く・workspace内のapp切替
- Hammerspoon: Hammerspoonで登録したscriptの一覧・実行

#### File Searchから選択したdirectoryをGhosttyで開く

Raycastの`Search Files`で選んだdirectoryは、Action Panel(`Cmd+K`)の`Open With...`でGhosttyを選んで開く。`open -a Ghostty <directory>`と同じ動作でそのdirectoryをworking directoryにした新しいwindowが開く。

- Raycastの`Search Files`のAction Panelで`Open With...`を`Ghostty`にしてよく使う操作として固定する(Raycast側の設定でdotfilesでは管理しない)
- Quicklinkや拡張を追加する前に、この標準操作で頻度と不満を確認する
- 候補の精度やsnippetの調整はRaycast側の設定で行い、必要になったら`RaycastExtensions`のScript Commandとして`open -a Ghostty "$1"`を追加する

実機での最終確認は未実施。

Herdr用の実用的な公開Raycast extensionは未確認で、見つかった`shippy/raycast-herdr`は実装前のscaffoldだった。必要になったら`herdr status`を利用するRaycast Script Commandから始める。

## 運用ルール

- Ghostty: terminal表示
- Herdr: terminal内のagent管理
- AeroSpace: macOSのwindow管理
- Raycast: 検索・起動・軽いcommand実行
- Karabiner: 単純なkeyboard remap
- Hammerspoon: gestureと条件付きautomation

## 参考リンク

- [AeroSpace installation guide](https://nikitabobko.github.io/AeroSpace/guide#installation)
- [Herdr installation guide](https://herdr.dev/docs/install/)
- [AeroSpace Tiling Window Manager for Raycast](https://www.raycast.com/limonkufu/aerospace)
- [Hammerspoon for Raycast](https://www.raycast.com/bjrmatos/hammerspoon)
- [Hammerspoon documentation](https://www.hammerspoon.org/docs/)
