---
title: "r1hnによるaccount groupとagentの起動"
created: 2026-11-11
type: guide
tags: [r1hn, claude-code, codex, dsh, accounts]
---

# r1hnによるaccount groupとagentの起動

Claude Code・Codex・dshのaccountは自作の基盤CLI `r1hn`で扱う。
利用者が選ぶのはgroupとmodelで、accountは`r1hn`がgroupの中から選ぶ。
`r1hn`はtokenに触れない。accountは公式clientでlogin済みの設定directoryを指すだけである。

## groupの考え方

- groupは登録したaccountの集合
- 起動・session・limit時の切り替えはgroupの中で閉じる
- 別groupのaccountやgroup未割り当てのaccountでは起動しない
- groupを省くと現在のdirectoryに対応する規則(`config.toml`の`[[dir]]`)を使い、無ければpickerを出す

## 起動

```bash
cl                          # r1hn run --runtime claude
cx                          # r1hn run --runtime codex
ag                          # r1hn run --runtime agy
oc                          # r1hn loop opencode (modelは名前で選ぶ)
cl --group <group>          # groupを指定
cl -- --resume              # "--"の後ろは公式clientへ渡す
r1hn run --runtime dsh      # dsh
r1hn run --group <group> --account <id> --runtime claude   # accountを明示
r1hn run --runtime claude --dry-run                        # 起動内容だけを表示
```

`cl`と`cx`と`ag`はzsh-abbrの短縮形で、入力すると上の`r1hn run`へ展開される。
端末では、groupを選び(`[[dir]]`の規則があればそれに従う)、accountが複数あればaccountを選んで起動する。
accountの先頭の`auto`は、今いちばん残量の多いaccountで始め、上限に達したら確認なしで次のaccountへ移る。
modelは選ばない。clientの中で`/model`で切り替える。
`oc`はopencodeをr1hnのmodel gatewayの上で起動する。modelは`small`や`opus`などの名前で選び、providerやaccountはr1hnが決める。
`clc`・`cxr`など他の短縮形は既定の設定directoryで公式clientを直接起動する。

起動したclientが引き継ぐ環境変数は`PATH`や`HOME`など決まった一覧だけである。
`GH_TOKEN`などを渡す場合は`config.toml`の`[runtime] pass_env`へ変数名を書く。

## 使用量

```bash
r1hn usage                  # accountごとの残量とreset時刻
r1hn usage --group <group>
r1hn usage --json
r1hn account list --check   # login状態を確認
```

待機中のClaude accountの数値はsessionで観測するまで不明になる。
`r1hn usage --probe`はaccountごとに小さなturnを1回使って更新する。

画面表示は`r1hn serve`のendpointを読むclientが担う。dotfilesは表示用のappを入れない。

## accountの追加

1. 公式clientで新しい設定directoryへloginする
2. 必要ならgroupを作る: `r1hn group add <group>`
3. 登録する: `r1hn account add <id> --provider claude --config-dir <dir> --group <group>`
4. `r1hn account list --check`と`r1hn run --group <group> --dry-run`で確認する

新しい設定directoryへのloginと登録は`r1hn account login`でも行える。

## API課金のClaude account

Claude Codeは設定directoryごとにsubscriptionのloginかAPI keyを持つ。API課金で使うaccountは専用の設定directoryでConsoleへloginし、`metered`として登録する。
`r1hn account login`はClaudeで常に`auth login --claudeai`を使うので、このaccountは手でloginする。

1. directoryを作る: `mkdir -m 700 ~/.local/state/r1hn/accounts/<dir>`
2. loginする: `CLAUDE_CONFIG_DIR=~/.local/state/r1hn/accounts/<dir> claude auth login --console`。このcommandはdirectoryにAPI keyを保存する(Claude Code 2.1.332で確認)。`/login`の画面から入るときは`Create an API key`を選ぶ
3. 登録する: `r1hn account add <id> --provider claude --config-dir ~/.local/state/r1hn/accounts/<dir> --group <group> --billing metered`
4. `r1hn account list --check`で`logged-in`になることを確認する
5. 起動する: `cl --account <id>`。起動後の`/status`が`API key: /login managed key`を示す

- r1hnのpinがr1-harness #175(`routing::Pay`)を含めば、subscription accountと同じgroupに置ける。`[routing] metered = "off"`の間、名指ししない起動とlimit後の移動はAPI keyへ流れない。それより前のr1hnでは別groupに置く
- idは同じaddressのsubscription accountと重ならない名前にする。addressから作る既定のidは衝突する
- Console loginの`Sign in with your Console account`(keyless)は選ばない。tokenが設定directoryではなく`~/.config/anthropic`のprofileに入る
- `~/.config/anthropic`のprofileは、loginを持たない設定directoryでClaude Codeのfallbackになる。r1-harness #175以降のr1hnは`ANTHROPIC_CONFIG_DIR`をaccountの下に固定するので、r1hnが起動するClaude Codeには効かない
- `ant`はHomebrew caskで入る。`packages.nix`のwrapperが`ANTHROPIC_CONFIG_DIR`を`~/.config/anthropic-cli`にするので、`ant auth login`はClaude Codeのfallbackにならない

## coding loop (`r1hn loop`)

OpenCodeやpiを、r1hnのmodel gatewayだけをproviderとして起動する。modelは名前(`opus`、`deepseek-flash`、`auto`)で選び、providerとaccountはr1hnが選ぶ。r1-harness #178以降のr1hnで使える。詳細は https://github.com/r1cA18/r1-harness/blob/main/docs/r1hn-gateway.md 。

1. gatewayが使うaccountを、鍵の参照付きで登録する。鍵そのものは書かない

   ```
   r1hn account add deepseek-key --provider deepseek --group <group> \
     --config-dir ~/.local/state/r1hn/accounts/deepseek-key --billing metered \
     --key file:~/.config/r1hn/keys/deepseek
   ```

   - 参照は`env:NAME`、`file:PATH`(mode 0600)、`op://vault/item/field`
   - 鍵を持つaccountはgateway専用で、`r1hn run`やr1hndのsessionは使わない

2. repositoryで起動する: `r1hn loop pi --group <group>`、`r1hn loop opencode --group <group> --model deepseek-flash`
   - `--`の後ろはloopへ渡る
   - sessionはr1hndに記録され、`r1hn session list`に出る
3. `[routing] metered = "off"`(既定)の間、`auto`は従量課金のkeyだけが提供するmodelを選ばない。modelを名前で指定するか、`routing.toml`で`metered`を変える

## 台帳の場所

台帳はdotfilesに置かない。account名やmail addressをこのrepositoryへ書かない。

| File                           | 内容                                                          |
| ------------------------------ | ------------------------------------------------------------- |
| `~/.config/r1hn/accounts.toml` | groupとaccount                                                |
| `~/.config/r1hn/config.toml`   | directoryとgroupの対応・clientのcommand・`pass_env`・endpoint |
| `~/.config/r1hn/models.toml`   | modelの台帳と`auto`の規則                                     |
| `~/.local/state/r1hn/`         | 使用量の観測・session・token                                  |

## Nixでの導入

- `r1hn`はprivateなflake input `r1hn`から入る。定義は`nix/home-manager/programs/r1hn.nix`
- `dotfiles.r1hn.enable`がtrueのhostだけがinputを取得する。既定はmacOSだけtrueでhomelabは`r1hnd-service.nix`がtrueにする
- inputはHTTPSで取得する。gitのcredential helper(`gh auth login`済み)があればSSH agentの承認なしで取得できる
- 無効なhostでは`cl`と`cx`は`claude`と`codex`へ展開される
- 更新は`flake.nix`の`rev`を書き換えて`nix flake update r1hn`を実行する
- dshは`nix/pkgs/deepseek-harness/`のpackageでmacOSに入る。`config.toml`の`[runtime] dsh`は`dsh`かNixが入れた絶対pathを指す
- homelabでは`r1hnd-service.nix`がdshを入れる。Linuxでは公式Node binaryのinterpreterとC++ runtimeだけをpatchする。RPATHを書き換えると起動時にsegfaultする
- dshはDeepSeekとMistralの2つのproviderを動かす。1つのDSH homeにDeepSeekのloginとMistralのkeyがあれば、同じ`config_dir`でproviderごとに1 accountずつ登録する
- 片方のproviderが上限に達すると同じdsh sessionのままもう片方のmodelへ切り替わる
- DeepSeekとMistralのaccountは既定で従量課金として扱う。subscriptionとして使うaccountには`billing = "subscription"`を書く
- dshを優先するgroupでは`r1hn model priority set dsh --group G`を実行する
- r1hndはdshを`--profile acp`で起動する。providerの設定はそのhomeの`profiles/acp/cordis.patch.yml`にも必要である。`web`と`tui`のpatchだけでは足りない
- homelabとMacでは`nix/home-manager/programs/r1hnd-service.nix`がr1hndと`r1code`を置く。homelabはsystemd user service、Macはlaunchd agent(`org.dotfiles.r1hnd`と`org.dotfiles.r1code`)である
- r1hndは`~/.config/r1hn/accounts.toml`があるときだけ起動する。`r1code`はそれに加えて`r1code-deploy`のreleaseが要る
- ファイルを用意した後に一度起動する。homelabは`systemctl --user start r1hnd r1code`、Macは`launchctl kickstart gui/$(id -u)/org.dotfiles.r1hnd`と`.../org.dotfiles.r1code`
- logはhomelabが`journalctl --user -u r1hnd`と`-u r1code`、Macが`~/Library/Logs/r1hn/`
- Macのlaunchd agentは失敗終了だけを再起動する。入力が無いときのwrapperは0で終わるので再起動を繰り返さない。consoleの再起動(exit 75)は`R1HN_SUPERVISED=1`とKeepAliveで動く
- r1 codeに出すgroupは起動時に台帳から読む。accountを持つgroupをすべて出す(`r1hn group list --json`)
- `~/.config/r1code/env`の`R1CODE_R1HN_GROUPS`があればそれを優先する。fileは`KEY=value`の行をsystemdのEnvironmentFileと同じく文字通りに読む。`R1CODE_R1HN_COMMAND`・`R1CODE_LAN`・`R1CODE_PORT`・`R1CODE_SERVER_BROWSER_SANDBOX`も置ける。group名はこのrepositoryに書かない
- `r1code up`と`r1code service install`は使わない。CLI自身のserviceが別に入る
- `r1code` commandはserviceのhome(`~/.r1code`)を既定にする。`R1CODE_HOME`か`--base-dir`があればそれを使う。linked worktreeの中でも`r1code pair`はserviceのserverを探す

## config.tomlの管理するkey

`~/.config/r1hn/config.toml`は所有者のfileのままにする。r1hndのconsoleも書く。
`r1hnd-service.nix`のactivationは次のkeyだけをmergeし、他のkeyとtableは残す。
Nixで管理しなくなったkeyは次のactivationで消える。
既存の内容は変わらないがmergeで書き直すとcommentは消える。

| key                                          | 値                                                              |
| -------------------------------------------- | --------------------------------------------------------------- |
| `[worker] role`                              | `dotfiles.r1hn.serve.role`。homelabだけ`primary`でMacは`coding` |
| `[jobs] enabled`                             | roleが`primary`のhostだけtrue                                   |
| `[jobs] dir` / `tz` / `tick_seconds`         | `~/vault/40_AI/r1/jobs` / `Asia/Tokyo` / `30`                   |
| `[records] root` / `times_dir` / `tasks_dir` | `~/vault` / `11_Times` / `32_Tasks`                             |
| `[assistant] cwd`                            | `~/vault`                                                       |

- 新しいfileは0600で作る。既存fileのmodeは変えない
- homelabでは値が変わると`r1hnd.service`が再起動する。Macは`launchctl kickstart -k gui/$(id -u)/org.dotfiles.r1hnd`で読み直す
- assistantのgroupはrepositoryに書かない。consoleかappで選び、r1hndが`~/.local/state/r1hn/assistant.json`へ保存する
- permission modeもrepositoryに書かない。r1hndが`permissions.json`へ保存し、consoleかappか`/mode`で変える
- 何も設定しないときの既定modeは`auto`である。以前のr1hndが`permissions.json`を書いたworkerはその既定が残るので、device tokenを発行する前に各workerで`GET /v1/permissions`(consoleの設定)を確認し、必要なら`auto`へ変える

## vaultを書くworker

vaultはSyncthingで全hostに届く。2台のr1hndが同じTimesにidを付けるとconflict fileと重複postができるので、vaultを書くのは`primary`の1台だけにする。

- homelabは`dotfiles.r1hn.serve.role = "primary"`である。Times・tasksのwatcher・assistant(mainとside chat・memory・feed)・jobsを動かす
- Macは既定の`coding`である。sessionとr1 code・ACP・承認だけを扱い、Times・tasks・jobs・threadsなどのrouteは409を返す
- appとDiscord adapterはhomelabを向ける。Macのconsoleからは`/v1/peers/homelab/relay/...`でhomelabへ届く
- `r1hn peer check`とconsoleのワーカー画面は2台がprimaryのとき警告する
- roleを変えたらr1hndを再起動する

## workerとsession

- `config.toml`の`[[dir]]`はhostごとのfileにある。Macとhomelabのfileへ同じ規則を書く
- 別groupの`[[dir]]`に入るdirectoryではr1 code(ACP)・`POST /v1/sessions`・agentの`session_start`がsessionを作らない。所有者だけが`POST /v1/sessions`の`allow_other_group: true`で1回だけ上書きできる
- `r1hn session move ID --to homelab`はsessionのpermission modeも運ぶ。homelabの方が広いmodeでもsessionは元のmode以下で動く
- Macが閉じている間はpullできない。Macを閉じる前にsessionをhomelabへ移す
- `11_Times`と`10_Daily`の削除と書き換えはClaudeならどのmodeでも所有者の承認になる。r1hnが起動時にPreToolUse hook(`r1hn mcp guard`)を渡す。Codexは`full`と`auto`では対象外なので、vaultでは`ask`で使う
- projectのskill link(`.claude/skills/<id>`と`.agents/skills/<id>`)は`~/.local/share/r1hn/skills/<id>`への相対linkである。各hostが自分のNix storeへのlinkをそこに持つので、Syncthingで同期してもhost同士がlinkを書き換え合わない

### 所有者が書くkey

次はprivateな値なので、homelabの`config.toml`へ所有者が直接書く。

```toml
[push]
key = "op://<vault>/<item>/<field>"   # または "file:~/.config/r1hn/apns.p8" (0600)
key_id = "<10文字のkey id>"
team_id = "<10文字のteam id>"
bundle_id = "<appのbundle id>"
env = "production"                    # Xcodeから入れたbuildだけなら "sandbox"
```

- `key`がなければpushは送らない。`key`だけを書いて他を空にしない
- `[fallback]`は既定(`cross_provider = false`)のままにする。groupごとの上書き`[fallback.group.<group>]`もここへ書く
- 書いた後は`systemctl --user restart r1hnd`で読み直す

## jobsとOlympusの移行

- homelabのr1hndが`~/vault/40_AI/r1/jobs/`のjobを実行する。夜のfeedは組み込みjob `feed-nightly`である
- 以前の`r1hn-feed.timer`はdotfilesにもhomelabにも無い。feedが二重に走ることはない
- 秘書のskillは`secretary` bundleにまとめた。vaultで有効にする: `r1hn capability enable bundle:secretary --project ~/vault`
- bundleの`r1-life-mcp`はr1-lifeのstdio shim(`mcp-stdio`)である。homelabのr1-life checkoutで`bun install`を済ませ、MCP tokenを`~/.config/r1-life/mcp-token`(mode 0600)に置く。他のhostからはsshの`homelab`経由で同じshimを起動する
- bundleの`r1-chat-mcp`はr1-chatのsecretary bridge用stdio proxy(`deploy/secretary/src/mcp-stdio.ts`)である。homelabのr1-chat checkoutで`deploy/bin/init-secretary`と`docker compose --profile secretary up -d secretary`を済ませ、`deploy/data/secretary/secrets/api-token`(mode 0600)を参照させる。他のhostからはsshの`homelab`経由で同じproxyを起動する
- `olympus-times-triage`と`olympus-deadline-scheduler`は`nix/home-manager/hosts/olympus-legacy.nix`に残す
- jobの`times-triage`と`deadline-allocation`が1週間動いたら、`homelab.nix`に`dotfiles.olympus.legacyUnits.enable = false;`を書いてapplyする
- 並行期間に片方だけ止めるときは`systemctl --user stop olympus-times-triage.timer`を実行し`~/.local/state/olympus-times-triage/enabled`を消す。flag fileが無いtimerは再起動後も起動しない。deadlineも同じ手順である

## r1 code

r1 codeはr1hn gatewayだけを持つcoding host(private repo `r1cA18/r1-code`)で、各hostのserverを`r1code` serviceが動かす。
2026-11-27に以前の`t3-r1hn`(`r1cA18/t3code`の`feature/r1hn-gateway`)から移った。
各hostのproviderへのloginはそのhostの`r1hn`の台帳で行い、credentialをhost間で複製しない。

| 項目         | r1code                             | 以前のt3-r1hn                       |
| ------------ | ---------------------------------- | ----------------------------------- |
| service      | `r1code` / `org.dotfiles.r1code`   | `t3-r1hn` / `org.dotfiles.t3-r1hn`  |
| build        | `~/.local/share/r1code/current`    | `~/.local/share/t3-r1hn/current`    |
| state        | `~/.r1code`                        | `~/.t3`                             |
| 環境変数file | `~/.config/r1code/env`(`R1CODE_*`) | `~/.config/t3-r1hn/env`(`T3CODE_*`) |
| CLI          | `r1code`                           | `t3`                                |

### Orcaからの移行

| Orcaでの操作                 | 移行先                                                                                  |
| ---------------------------- | --------------------------------------------------------------------------------------- |
| repo・既存worktreeを開く     | `r1code project add <path>`で既存directoryを登録                                        |
| task用worktreeを作る         | r1 codeの新規threadでworktreeを選択                                                     |
| agentと会話する              | r1 codeのthreadでr1hnのgroupを選択                                                      |
| accountを追加する            | `r1hn account login`で登録し`r1hn account list --check`で確認                           |
| 別hostにtaskを渡す           | `r1hn worker list`でworkerを選び`r1hn dispatch --to <worker> --cwd <worktree> "<task>"` |
| 進捗を見る                   | `r1hn session watch <id>`                                                               |
| 質問に答える・追加指示を出す | `r1hn session reply <id> "<answer>"`・`r1hn session ask <id> "<task>"`                  |
| 結果や作業を回収する         | `r1hn session collect <id>`。sessionとgit作業も戻す場合は`--back`                       |

Orcaの実行中sessionは終了までOrcaで扱う。個人ClaudeのCLI transcriptは、
`r1hn session import --since 7d --account <claude-id> --cwd <path> --dry-run`で確認し、
`--dry-run`を外すとr1hndで読み取り専用の履歴として参照できる。
Codexでは作業directoryが不明な履歴も`--cwd`の結果に入る。会社の履歴も存在し得る
homeでは、引き継ぎたいsessionを公式CLIで個別に再開する。
続きの作業はr1 codeでthreadを作り、branch・次の操作・未検証点を短く渡す。
別hostへ渡す前に、taskごとのworktreeとgroupを確認する。あるgroupのbranchや履歴を
別groupへ混ぜない。
単発ビルドや重いコマンドだけのオフロードには`r1hn exec --to auto "<cmd>"`、
エコシステムの動作計測には`r1hn telemetry --since 7d`を使う。
r1 code上では`/workers`・`/move <worker> [model]`・`/offload <worker|auto> <cmd>`が使える。

### serverのdeploy

```bash
r1code-deploy                 # このhostにr1codeRevをdeployする
r1code-deploy --all           # このhostの後にhomelabへssh経由で同じrevをdeployする
r1code-deploy --host homelab  # homelabだけ
r1code-deploy ~/path/to/r1-code    # checkoutのcommit済みHEAD
r1code-deploy --rev <rev>     # remoteのrevision
r1code-deploy --rollback      # 1つ前のreleaseへ戻す。buildしない。DBは戻さず切り替え時のbackupの日時と差分を表示する
r1code-deploy --rollback --restore-db  # 戻すときに切り替え時のDB backupも戻す
r1code-deploy --status        # current・previous・pin・release一覧・応答中のversion・feedがHTTPSで配る版
r1code-deploy --desktop       # Macでdesktop appをbuildしupdate feedへ公開する(後述)
```

- 本体は`nix/home-manager/programs/r1code-deploy.sh`である。`r1hnd-service.nix`がpathとserviceを渡す。testは`tests/r1code-deploy.test.ts`
- `~/.local/share/r1code/repo`に`git@github.com:r1cA18/r1-code.git`をcloneする。revisionごとに`releases/<rev12>`へgit worktreeを作り`pnpm install --frozen-lockfile`と`vp run --filter r1code build`を実行する
- 一度buildしたreleaseは作り直さない。動作中のreleaseを上書きしない
- buildの後に`bin.mjs --version`が動くことを確かめる
- `current`と`previous`はsymlinkである。`current`はrename 1回で切り替える。serviceは`current/apps/server/dist/bin.mjs`を動かす
- 新しいrevisionを使うときは`r1codeRev`を更新してapplyする。その後にMacで`r1code-deploy --all`を実行する。applyはbuildしない
- checkoutは未commitの変更があると止まる。`--all`と`--host`ではpeerへ`--rev <sha>`を渡す。そのcommitは先にremoteへpushする
- 同じport 3773を使うのでTailscale Serveの割り当て(homelabの8447)はそのまま使える
- peerは`dotfiles.r1hn.serve.deployPeers`に書く。Mac(`rmb.nix`)は`homelab`を持つ

health checkとrollback:

1. `current`を切り替えてserviceを再起動する。Macは`launchctl kickstart -k`でhomelabは`systemctl --user restart`
2. `~/.r1code/userdata/server-runtime.json`のpidが再起動前と変わるのを待つ
3. そのfileの`origin`へenvironment descriptor(`/.well-known/r1code/environment`か改名前の`/.well-known/t3/environment`)を問い合わせる。`serverVersion`が返れば成功とする。`serverRevision`があればそのrevを照合する。無い古いhostではversionが`<version>+<rev>`の形のときだけrevを照合する
4. 120秒(`R1CODE_DEPLOY_HEALTH_TIMEOUT`)以内に答えなければ`current`と`previous`を元に戻す。このdeployでDBをbackupしていればserviceを止めてbackupを`statev2.sqlite`へ戻してから起動する。backupが無ければ再起動するだけである。DBを戻せなければserviceを起動せずに止まる。失敗したreleaseは調査用に残す
5. 成功したら`current`・`previous`と新しい順に3つ(`R1CODE_DEPLOY_KEEP`)のreleaseを残す。それより古いものは消す

state DBのbackup:

- 動作中のrevisionと新しいrevisionで`apps/server/src/persistence/Migrations`が違うときは切り替える前に`~/.r1code/userdata/statev2.sqlite`を`sqlite3 .backup`で写す。判定できないときと`current`が無いときも写す
- 写し先は`~/.local/share/r1code/backups/statev2-<日時>-<旧rev>-<新rev>.sqlite`である。新しい3つを残す
- DBを戻すときは置き換えられるDBを消さない。`statev2.sqlite`と`-wal`・`-shm`・`-journal`を同じdirectoryで`.failed-<日時>`(deployの失敗)か`.rolled-back-<日時>`(`--rollback`)を付けた名前へ移す
- `--rollback`は既定でcodeだけを戻しDBはそのままにする。`current`と`previous`でmigrationが違うときは`previous`から`current`へ切り替えたときのbackup(`-<previousのrev>-<currentのrev>.sqlite`)の日時と経過時間、tableごとの行数の差を表示する
- `--rollback --restore-db`はそのbackupを戻す。`current`で書いたthreadなどは脇へ移したDBにだけ残る。該当するbackupが無ければ何も切り替えずに止まる
- DBの差し替えに失敗したときは脇へ移したDBを元へ戻し、serviceを起動せずに止まる
- 該当するbackupが無いときはDBをそのままにしてその旨を表示する。新しいreleaseへ戻す向きではbackupは無く、新しいreleaseが起動時にmigrationを進める
- 以前の名前`statev2-<日時>-<旧rev>.sqlite`のbackupは`--rollback`の対象にならない。必要ならserviceを止めて手で`statev2.sqlite`へ写す

以前の`r1code-build`は`~/.local/share/r1code/src`をその場でbuildし`current`をそこへ向けていた。

- 最初の`r1code-deploy`は`src`を`previous`にするので`--rollback`で戻れる
- `src`はpruneの対象外である。新しいreleaseで動くことを確かめた後に手で消す

### T3からのdata移行

この節と次の節は2026-11の移行の記録である。`~/.t3`・`~/.config/t3-r1hn/env`・`T3CODE_*`は移行元の名前で、今の構成では使わない。

r1 codeは`~/.t3`を読まない。hostごとに一度だけ手で移す。手順の元はr1-code repoの`import-from-t3.md`である。

1. このmoduleをapplyする。`t3-r1hn`は止まって消える。`r1code`はbuildが無いので起動しない
2. T3 Code desktopを終了する(Mac)
3. 古いserverが止まっていることを確かめる。homelabは`systemctl --user is-active t3-r1hn`でMacは`pgrep -fl t3-r1hn/current`
4. `~/.t3/userdata`の日付付きbackupを作ってから`~/.r1code/userdata`へ移す。`~/.r1code/userdata`には`desktop-settings.json`以外が無い状態から始める

   ```bash
   cp -a ~/.t3/userdata ~/.t3/userdata.bak-$(date +%Y%m%d)
   src=~/.t3/userdata dst=~/.r1code/userdata
   mkdir -p "$dst" && chmod 700 ~/.r1code "$dst"
   sqlite3 "$src/statev2.sqlite" ".backup '$dst/statev2.sqlite'"
   for item in settings.json keybindings.json environment-id themes attachments secrets; do
     [ -e "$src/$item" ] && cp -a "$src/$item" "$dst/"
   done
   chmod -R go-rwx "$dst/secrets"
   ```

5. 環境変数fileの名前を変えて写す。値は表示しない。元のfileは残す

   ```bash
   install -d -m 700 ~/.config/r1code
   [ -f ~/.config/t3-r1hn/env ] && sed 's/^T3CODE_/R1CODE_/' ~/.config/t3-r1hn/env > ~/.config/r1code/env && chmod 600 ~/.config/r1code/env
   ```

6. `r1code-deploy`を実行する。serviceを再起動し応答を確かめる
7. thread一覧とpairing済みclientを確かめる。`environment-id`と`secrets`を写すのでpairingはそのまま使える

- `runtime/`・`caches/`・`logs/`・`worktrees/`は写さない。threadの古いworktreeは`~/.t3/worktrees/`のpathのまま使える
- `~/.t3`はrollbackのために消さない

### rollback

- 移行は`729cb2c`でr1hnのpinと一緒にcommitされた。commitごとrevertせず、`git checkout a797fd1 -- nix/home-manager/programs/r1hnd-service.nix`で`r1hnd-service.nix`だけを戻してcommitしapplyする
- `r1code`が消えて`t3-r1hn`が戻る。`t3-r1hn`は変更していない`~/.t3`と`~/.config/t3-r1hn/env`で起動する
- `~/.local/share/t3-r1hn/current`のbuildは残っているので再buildは要らない
- 移行後にr1 codeで作ったthreadは`~/.r1code`にだけ残る。T3側には現れない

### Macのdesktop app

Macではr1 code自身のdesktop app(`/Applications/r1 code.app`)をclientとして使う。

- appはserverを同梱しない。pairingで追加したenvironment(このMacとhomelabの`r1code` service)へ接続するだけである
- appのdataは`~/Library/Application Support/r1 code`にある。appは`~/.r1code`を読み書きしない
- 初回起動時にappは改名前のElectron profile(`~/Library/Application Support/t3code-v2`)を一度だけ`r1 code`へ写す。写した後は改名前のprofileを読まない。確かめた後に手で消してよい
- 以前のT3 Code cask(`t3-code`)は宣言から外した。Homebrewの`cleanup`は`none`なので消すときは`brew uninstall --cask t3-code`を実行する

environmentの追加(初回):

1. このMacの`r1code`のpairing URLを出す: `r1code pair`。loopbackのURLになる
2. appのSettings → Environments → Add environmentでURLを貼り「this Mac」として追加する
3. homelabは同じ手順でhomelabの`r1code pair`のURLを使う。tailnetで到達する

#### 更新の公開

appはelectron-updater(generic provider)でhomelabのupdate feedから更新する。
Electronのbuildは重いので`dot apply`では作らない。新しい版を出すときにMacで次を実行する:

```bash
r1code-deploy --desktop                  # r1codeRevのappをbuildしfeedへ公開する
r1code-deploy --desktop ~/path/to/r1-code    # checkoutのcommit済みHEAD
r1code-deploy --desktop --rev <rev>      # remoteのrevision
r1code-deploy --desktop --install        # 公開に加えてこのMacの/Applicationsへ入れる
r1code-deploy --desktop --force          # origin/main外のrevや古い版でも公開する
r1code-deploy --desktop --allow-unsigned # Developer IDを求めずbuildする。公開しない
```

- serverのdeployとlockを共有する。buildは`~/.local/share/r1code/desktop-build/<rev12>`の専用worktreeで行い、serviceが動く`releases/`には触れない
- worktreeは毎回作り直して`pnpm install --frozen-lockfile`を実行する。成功したら消し、失敗したら調査用に次の`--desktop`まで残す
- buildはそのrevisionのr1-code repoにある`build-desktop-mac.sh`(`scripts/`)を`--feed-url <URL> --out <DIR> --no-install --require-developer-id`で実行する
- `--require-developer-id`により`Developer ID Application`で署名されnotarizationを通ったbuildだけが公開される。どちらかが欠けるとbuildが失敗し何も公開しない
- `--allow-unsigned`は`--require-developer-id`を渡さない。そのbuildはfeedへ公開せず、`--install`があればこのMacへ入れるだけである
- `--out`か`--require-developer-id`に対応しないrevisionでは止まる。後者は`--allow-unsigned`ならbuildできる
- 出力は`~/.local/share/r1code/desktop-out/<rev12>`に置く。前回の出力は消す
- feed hostは`dotfiles.r1hn.serve.desktopFeed.host`である。Mac(`rmb.nix`)は`homelab`を持つ
- feedのdirectoryは`desktopFeed.dir`(既定`~/.local/share/r1code/desktop-feed`)でportは`desktopFeed.port`(既定8448)
- feed URLは`https://<feed hostのtailnet名>:<port>/`である。tailnet名は公開時に`ssh <host> tailscale status --json`の`Self.DNSName`から読むのでrepositoryに書かない
- `R1CODE_DEPLOY_FEED_URL`があればそのURLを使う。`https://`でないURLでは止まる
- `--install`はappが起動中だと止まる。appを終了してから実行する
- macOS以外のhostでは`--desktop`は止まる。`--all`と`--host`とは組み合わせない
- 以前の`r1code-desktop-build`が使った`~/.local/share/r1code/desktop-src`は使わない。手で消してよい

公開の条件:

- 版は`<major>.<minor>.<commit数>`である。branchのbuildがmainより大きな番号を持たないよう、`origin/main`の祖先のrevisionだけを公開する(`git merge-base --is-ancestor`)
- feedの`latest-mac.yml`の版以下の版は公開しない。版は数値で比べる
- `--force`はこの2つの検査を外す。buildの後に検査するので、`--install`はその前にappを入れる
- feedに同じ名前のfileがあればsha256で中身を比べる。同じなら送らず、違えば`--force`でも止まる。差し替えるときはfeed host上のfileを手で消す
- buildの前にfeed URLがHTTPSで応答することを確かめる。応答しなければ`tailscale serve`の設定を案内して止まる

feedの中身と公開の順序:

- feedには`latest-mac.yml`と版ごとの`r1-code-<version>-<arch>.zip`・`.zip.blockmap`・`.dmg`を置く
- どのfileも一時名(`.<name>.tmp`)でscpしてからfeed host上で`mv`する。版ごとのfileを先に、`latest-mac.yml`を最後に置き換える。appが途中までのfileや中身の揃わない`latest-mac.yml`を読むことはない
- 公開の後に新しい3版のfileを残し、古い版を消す。版は名前の`r1-code-<version>-`から読み`sort -V`で比べる。`latest-mac.yml`が指す版は消さない
- 公開の後に`curl -fsS <feed URL>latest-mac.yml`の`version:`が新しい版であることを確かめる。違えば失敗として止まる
- `r1code-deploy --status`の`feed:`行は同じURLからHTTPSで読んだ版を示す。HTTPSで読めなければfeed hostに置かれた版と`does not serve it`を示す

appの側:

- appはfeedを確認し、新しい版を見つけるとdownloadする
- appの終了時に入れ替わる。すぐに入れ替えるときはsidebar下端の「再起動して更新」を押す
- 自動でdownloadできなかったときは同じ場所に「更新があります」が出る。押すとdownloadする
- appの更新はhostで動いているagentのsessionを止めない

#### 所有者が一度だけ行うこと

homelabのfeedは`homelab.nix`の`dotfiles.r1hn.serve.desktopFeed.serve = true`がtailnetへ公開する。
systemd user oneshot `r1code-desktop-feed`がfeedのdirectoryを作り、起動のたびに`tailscale serve --bg --https=8448 <dir>`を実行する。読み取り専用のHTTPSで、tailnetの外には出ない。

- homelabのuserがTailscaleのoperatorである必要がある(`server/ansible/playbook.yml`の`tailscale set --operator`)
- homelabへapplyした後に`systemctl --user status r1code-desktop-feed`と`tailscale serve status`で`:8448`を確かめる
- Macの`r1code-deploy --status`の`feed:`行にURLが出れば配信されている

Macでの署名とnotarization:

- 署名には`Developer ID Application`のidentityを使う。`security find-identity -v -p codesigning`に出ることを確かめる
- notarizationのprofileをkeychainへ保存する: `xcrun notarytool store-credentials r1code-notary --apple-id <apple id> --team-id 3V6FD4AP4M`。passwordにはApple Accountのapp用passwordを入れる
- build scriptの既定のprofile名は`r1code-notary`である
- identityかprofileが使えないとbuild script単体は警告して続ける。`r1code-deploy --desktop`は`--require-developer-id`を渡すので止まる

#### 以前のappからの移行

新しいappは初回起動時に改名前のElectron profile(`~/Library/Application Support/t3code-v2`)を`~/Library/Application Support/r1 code`へ自分で写す。
`Local Storage`・`IndexedDB`・cookieなどもここで移る。
写し終えると`r1 code/.legacy-profile-imported`を書く。markerが無い限り次の起動でも写し直す。既にあるfileは上書きしない。

- `r1 code`のdirectoryは手で作らない。appより先に作ってもmarkerで判定するので写しは行われるが、手で置いたfileがprofileのfileより優先される
- 写しに失敗した起動では旧profileのまま動き、markerは書かれない。次の起動で再び写す
- profileに`client-settings.json`・`connection-catalog.json`・`saved-environments.json`があればprofileと一緒に移る

手順:

1. 以前のappを終了する
2. 新しいappを入れて一度起動する(`r1code-deploy --desktop --install`かfeedからの更新)
3. markerを確かめる

   ```bash
   ls -la "$HOME/Library/Application Support/r1 code/.legacy-profile-imported"
   ```

4. markerが無ければappを終了してもう一度起動する。それでも無ければ`~/Library/Application Support/r1 code/logs/`のlogで`could not copy the user data used before the rename`を確かめる
5. 設定・environment・下書きが見えることを確かめる

- `t3code-v2`は写した後も変更しない。確かめた後に手で消してよい
- 以前のappが`~/.r1code/userdata`に置いた`client-settings.json`・`desktop-settings.json`・`browser-artifacts/`は新しいappが読まない。`statev2.sqlite`などserverのfileは`r1code` serviceが使うので消さない
- clientの設定を引き継ぐときは新しいappを終了してから写す。`cp -n`は新しいappが既に書いたfileを上書きしない

  ```bash
  cp -n "$HOME/.r1code/userdata/client-settings.json" "$HOME/Library/Application Support/r1 code/"
  ```

- 旧originのIndexedDB(DPoP鍵と接続のcache)は新しいappから読めない。remoteのenvironmentとこのMacのhostはpairingし直す
