# Windows PC (rwc)

ゲームとGPU用のWindows PC`rwc`を、Windows本体とWSLの2層で宣言的に管理する。常時起動ではないので、r1hnのworkerやSyncthingの同期先にはしない。

| 層         | 中身                                    | 管理方法                                                     |
| ---------- | --------------------------------------- | ------------------------------------------------------------ |
| Windows    | GUIアプリ・ゲームlauncher・OS設定・sshd | `windows/setup.ps1`と`winget configure`                      |
| WSL system | `/etc/wsl.conf`・sshd・Tailscale・Nix   | `windows/wsl/playbook.yml`(Ansible)                          |
| WSL user   | shell・CLI・nvim・git・agent            | Home Managerの`r1ca18@rwc`(`nix/home-manager/hosts/rwc.nix`) |

開発環境はWSLの中だけに置き、WindowsにはPython・Node・Javaなどの開発ツールを入れない。コードはWSLの`~/`に置く。`/mnt/c`の下は遅い。

## ファイル

| ファイル                         | 役割                                                                |
| -------------------------------- | ------------------------------------------------------------------- |
| `windows/setup.ps1`              | sshd・GitHubの公開鍵・`winget configure`・WSL導入・設定fileの配置   |
| `windows/configuration.dsc.yaml` | wingetで入れるアプリとOS設定(dark mode・拡張子と隠しfileの表示)     |
| `windows/wslconfig`              | `%USERPROFILE%\.wslconfig`。WSL VMのmemory回収とdiskの縮小          |
| `windows/terminal-fragment.json` | Windows TerminalのTokyoNight配色とUbuntu profile(Ghosttyに合わせる) |
| `windows/wsl/playbook.yml`       | WSL内のsystem設定                                                   |
| `windows/wsl/apply.sh`           | `nix run .#wsl-apply`の本体。playbook・Home Manager・login shell    |

## 接続

| Mac から      | 接続先              | 認証                                    |
| ------------- | ------------------- | --------------------------------------- |
| `ssh rwc`     | Windows(PowerShell) | `administrators_authorized_keys`        |
| `ssh rwc-wsl` | WSLのUbuntu(zsh)    | `~/.ssh/authorized_keys`・agent転送あり |

どちらも`https://github.com/r1cA18.keys`の公開鍵を登録する。WSLには1Passwordがないので、git pushとcommit署名には`ssh rwc-wsl`で転送した1Password agentを使う。Windowsの画面からWSLを開いた場合はagentがない。

WSLはidleになると止まる。sshdとtailscaledを動かし続けるため、`setup.ps1`がサインイン時にWSLを起動したままにするtask`WSL keep-alive`を登録する。

## 初回セットアップ

### 1. 初期化前に確認する

- デバイスの暗号化の回復キーがMicrosoftアカウントに保存されていること
- Steam Guardなどのワンタイムコードをスマホで受け取れること
- Tailscale admin consoleで古い`rwc`と`rwc-wsl`を削除する

### 2. Windowsをリセットする

「設定 → システム → 回復 → PCをリセット」で「すべて削除」と「クラウドからダウンロード」を選ぶ。

最初のセットアップではローカルアカウント`r1ca18`を作る。ユーザーfolderが`C:\Users\r1ca18`になり、Linux・macOSとユーザー名が揃う。Homeエディションはネットワーク接続の画面でShift+F10を押し、開いたコマンドプロンプトで`start ms-cxh:localonly`を実行する。この回避策はWindowsのbuildによって塞がれていることがある。OneDriveのバックアップの提案は断る。

終わったらWindows Updateとチップセット・GPUのドライバを入れる。

### 3. Windowsを設定する

管理者としてPowerShellを開き、repositoryを取得して`setup.ps1`を実行する。

```powershell
Set-ExecutionPolicy -Scope Process Bypass -Force
Invoke-WebRequest https://github.com/r1cA18/dotfiles/archive/refs/heads/main.zip -OutFile "$env:TEMP\dotfiles.zip"
Expand-Archive "$env:TEMP\dotfiles.zip" "$env:TEMP\dotfiles" -Force
& "$env:TEMP\dotfiles\dotfiles-main\windows\setup.ps1"
```

途中でUbuntuのユーザー作成を求められたら`r1ca18`で作り、`exit`で戻る。`wsl --install`が再起動を求めた場合は再起動してもう一度実行する。

終わったらTailscaleにログインする。この時点でMacから`ssh rwc`で入れる。

### 4. WSLを設定する

Windows TerminalでUbuntuを開き、Nixを入れる。

```bash
sudo apt update && sudo apt full-upgrade -y
sudo apt install -y ca-certificates curl git python3 xz-utils
curl --proto '=https' --tlsv1.2 -sSf -L https://install.determinate.systems/nix | sh -s -- install
```

terminalを開き直してから、repositoryを取得して適用する。

```bash
git clone https://github.com/r1cA18/dotfiles.git ~/dotfiles
cd ~/dotfiles
nix run .#wsl-apply
```

`/etc/wsl.conf`が変わると`wsl-apply`がWSLの再起動を求める。Windows側のPowerShellで`wsl --shutdown`を実行し、Ubuntuを開き直す。最後にTailscaleにログインする。WSLのhost名は`rwc-wsl`になる。

```bash
sudo tailscale up --operator=r1ca18
```

この時点でMacから`ssh rwc-wsl`で入れる。

### 5. 手動で入れるもの

wingetに無いか、IDが変わりやすいものは手で入れる。

- NVIDIA AppとNVIDIA Broadcast
- Meta Horizon Link(SteamVRはSteamから入る)
- Riot Client
- LINE
- マウス・キーボードのソフト(Pulsar Fusion・RK Keyboard)とGIGABYTE Control Center

Windows Terminalの既定profileは`terminal-fragment.json`から設定できない。設定画面で`Ubuntu (dotfiles)`を既定にする。

## 日常の運用

| 変えたいもの             | 編集する場所                     | 適用                                  |
| ------------------------ | -------------------------------- | ------------------------------------- |
| Windowsのアプリ・OS設定  | `windows/configuration.dsc.yaml` | 管理者PowerShellで`setup.ps1`を再実行 |
| WSL VMの設定             | `windows/wslconfig`              | `setup.ps1`の後に`wsl --shutdown`     |
| WSLのsystem設定          | `windows/wsl/playbook.yml`       | WSLで`nix run .#wsl-apply`            |
| shell・CLIなどのuser設定 | `nix/home-manager/`              | WSLで`dr`(`dot apply`)                |
| rwcだけのuser設定        | `nix/home-manager/hosts/rwc.nix` | WSLで`dr`                             |

WSLからは`setup.ps1`を`\\wsl.localhost\Ubuntu-26.04\home\r1ca18\dotfiles\windows\setup.ps1`として管理者PowerShellで実行できる。

## WSLとWindowsの境界

`/etc/wsl.conf`の`appendWindowsPath = false`で、WindowsのPATHをWSLに混ぜない。Nixで入れたcommandがWindowsのcommandに隠されなくなる。`/mnt/c`のmountとWindowsの`.exe`の実行は残すので、fileの受け渡しはできる。WSL内のagentはユーザー権限でWindowsのfileを読み書きできる。完全に分けたい場合は`[automount] enabled = false`と`[interop] enabled = false`を足す。
