# Windows PC (rwc)

ゲームとGPU用のWindows PC`rwc`を`windows/setup.ps1`と`winget configure`で宣言的に管理する。Ubuntuや開発環境は`homelab`とMac側で運用するため、Windows側には開発ツールやWSLを入れない。

## ファイル

| ファイル                         | 役割                                                                                                    |
| -------------------------------- | ------------------------------------------------------------------------------------------------------- |
| `windows/setup.ps1`              | sshd・GitHubとローカル追加の公開鍵・`winget configure`・Tailscale無人接続・有線NICのWOL・Sunshineの設定 |
| `windows/configuration.dsc.yaml` | wingetで入れるアプリ(Sunshine・ViGEmBusを含む)とOS設定                                                  |

## 接続

Macや`homelab`から`ssh rwc`でWindowsのPowerShellに接続する。`setup.ps1`は`https://github.com/r1cA18.keys`の公開鍵を`C:\ProgramData\ssh\administrators_authorized_keys`へ登録する。Home Assistantの遠隔シャットダウン鍵などhost固有の追加鍵は`C:\ProgramData\ssh\administrators_authorized_keys.local`に置くと、`setup.ps1`を再実行しても維持される。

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

## Wake-on-LANと遠隔電源操作

### BIOSとWindows側

- BIOSで`PCIE Devices Power On`を`Enabled`にする(S5シャットダウンからのWOLが効かない場合のみ`Deep Sleep`等の省電力項目を確認する)
- Windows側の有線NIC設定(Magic Packetのみスリープ解除・PME有効・`wake_armed`登録)とTailscaleのUnattended Mode(`tailscale set --unattended`)は`windows/setup.ps1`が冪等に適用する
- TailscaleをUnattended Modeにすることで、S5からWOL起動した直後のWindowsサインイン前でもTailscale・SSH・`SunshineService`へ接続できる

### Mac・homelab側 (`rwc-power`)

有線NICのMACアドレスは公開repositoryへ書かず、各hostの`~/.config/rwc/mac`へ1行で保存する。

```bash
mkdir -p ~/.config/rwc
printf 'AA:BB:CC:DD:EE:FF\n' > ~/.config/rwc/mac
```

操作コマンドは`nix/home-manager/programs/rwc.nix`が`wakeonlan`と一緒に配布する。

```bash
rwc-power wake --wait   # 外出先からもhomelab経由で有線LANへWOLを送りSSH復帰を待つ
rwc-power wake --local  # 同一LANから直接WOLを送る
rwc-power sleep         # SSH経由でS3スリープへ移行する
rwc-power shutdown      # SSH経由でシャットダウンする
rwc-power status        # TailscaleとSSHの疎通を確認する
```

## Sunshine + Moonlight (iPadリモートプレイ)

`windows/configuration.dsc.yaml`が`LizardByte.Sunshine`と仮想ゲームパッドドライバ`ViGEm.ViGEmBus`を導入し、`windows/setup.ps1`が`SunshineService`の自動起動と`C:\Program Files\Sunshine\config\sunshine.conf`のベース設定(`encoder = nvenc`・`upnp = disabled`・`origin_web_ui_allowed = lan`)を適用する。ルーターのポート開放はせず、外出先からはTailscale経由で接続する。

### 初回セットアップとペアリング

1. `rwc-power sunshine-ui`をMacで実行し、ブラウザで`https://127.0.0.1:47990`を開く(自己署名証明書を許可し、管理アカウントを作成する)
2. iPadのMoonlightを開き、ホストとして`rwc`のTailscale IPv4またはMagicDNS名を追加する
3. Moonlightに表示された4桁PINをSunshine Web UIのPIN画面へ入力してペアリングする
4. Steam Big PictureやDesktopが起動でき、GPUエンコード(NVENC)で映像とコントローラー入力が通ることを確認する

### 物理モニターOFFで運用する場合

物理モニターの電源を切った状態で配信しようとするとWindowsの画面キャプチャが失敗する場合がある。その運用へ移行するときはVirtual Display Driverの導入またはHDMIダミープラグを追加する。

## Steam Link (比較・併用)

`windows/configuration.dsc.yaml`で導入するSteamはログイン時に`steam.exe -silent`として自動起動し、Firewallも許可済み。Mac側のSteam Linkは`nix/darwin/configuration.nix`の`homebrew.masApps`で管理する。

- Sunshineと違い`steam.exe`はWindowsサービスではないため、WOL起動直後の未ログイン状態では接続できない。外出先から使う場合はMoonlightで先にロック解除するか、Windowsログイン済みの状態で接続する
- Steamの「設定 → Remote Play」でRemote PlayとNVIDIA GPUハードウェアエンコードを有効にしておく
- iPadまたはMacのSteam Linkから`rwc`を選び、表示された4桁PINをSteam画面へ入力してペアリングする

## 日常の運用

アプリやOS設定を変えるときは`windows/configuration.dsc.yaml`を編集し、管理者PowerShellで`setup.ps1`を再実行する。
