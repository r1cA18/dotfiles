# Windows PC (rwc)

ゲームとGPU用のWindows PC`rwc`を`windows/setup.ps1`と`winget configure`で宣言的に管理する。Ubuntuや開発環境は`homelab`とMac側で運用するため、Windows側には開発ツールやWSLを入れない。

## ファイル

| ファイル                         | 役割                                                            |
| -------------------------------- | --------------------------------------------------------------- |
| `windows/setup.ps1`              | sshd・GitHubの公開鍵・`winget configure`の実行                  |
| `windows/configuration.dsc.yaml` | wingetで入れるアプリとOS設定(dark mode・拡張子と隠しfileの表示) |

## 接続

Macから`ssh rwc`でWindowsのPowerShellに接続する。`setup.ps1`が`https://github.com/r1cA18.keys`の公開鍵を`C:\ProgramData\ssh\administrators_authorized_keys`へ登録する。

## 初回セットアップ

### 1. 初期化前に確認する

- デバイスの暗号化の回復キーがMicrosoftアカウントに保存されていること
- Steam Guardなどのワンタイムコードをスマホで受け取れること
- Tailscale admin consoleで古い`rwc`を削除する

### 2. Windowsをリセットする

「設定 → システム → 回復 → PCをリセット」で「すべて削除」と「クラウドからダウンロード」を選ぶ。

最初のセットアップではローカルアカウント`r1ca18`を作る。ユーザーfolderが`C:\Users\r1ca18`になり、Linux・macOSとユーザー名が揃う。Homeエディションはネットワーク接続の画面でShift+F10を押し、開いたコマンドプロンプトで`start ms-cxh:localonly`を実行する。この回避策はWindowsのbuildによって塞がれていることがある。OneDriveのバックアップの提案は断る。

終わったらWindows Updateとチップセット・GPUのドライバを入れる。

### 3. Windowsを設定する

管理者としてPowerShellを開き、repositoryを取得して`setup.ps1`を実行する。

```powershell
Set-ExecutionPolicy -Scope Process Bypass -Force; Invoke-WebRequest https://github.com/r1cA18/dotfiles/archive/refs/heads/main.zip -OutFile "$env:TEMP\dotfiles.zip"; Expand-Archive "$env:TEMP\dotfiles.zip" "$env:TEMP\dotfiles" -Force; & "$env:TEMP\dotfiles\dotfiles-main\windows\setup.ps1"
```

終わったらTailscaleにログインする。この時点でMacから`ssh rwc`で入れる。

### 4. 手動で入れるもの

wingetに無いか、IDが変わりやすいものは必要に応じて手で入れる。

- NVIDIA AppとNVIDIA Broadcast
- Meta Horizon Link(SteamVRはSteamから入る)
- Riot Client
- マウス・キーボードのソフト(Pulsar Fusion・RK Keyboard)とGIGABYTE Control Center

## 日常の運用

アプリやOS設定を変えるときは`windows/configuration.dsc.yaml`を編集し、管理者PowerShellで`setup.ps1`を再実行する。
