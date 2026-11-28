---
title: Claude CodeのAPI課金accountとantの導入で当たった問題
created: 2026-11-28
type: research
tags: [claude-code, r1hn, ant, homebrew, api-key]
---

# Claude CodeのAPI課金accountとantの導入で当たった問題

## 結論

- Claude CodeのAPI課金は専用の設定directoryにConsole loginし、r1hnへ`billing = "metered"`で登録する
- API課金のaccountはsubscriptionと別のgroupに置く
- `ant`はHomebrew caskで入れ、loginをClaude Codeが読まない`~/.config/anthropic-cli`へ分ける
- 手順は[r1hnガイド](../guides/r1hn.md#api課金のclaude-account)にある

## 当たった問題

### 古いcheckoutからの適用でsystemが巻き戻った

- `~/dotfiles`が11月12日のbranchのまま止まり、origin/mainより99 commit遅れていた
- それまでの適用は別のcheckout(origin/main)から行われていた
- `dot apply`は`DOTFILES_DIR`が無いと`~/dotfiles`をbuildするため、system全体が11月12日の設定に戻った
- 戻ったr1hnは古いid規則で台帳を読み、`claude:<address>`形式のidを拒否した
- 最初はaccount idを書き換えて回避したが誤りだった。state側のsessionと使用量が元のidを参照しているので台帳を元に戻した
- 確認方法: `/run/current-system/darwin-version.json`の`configurationRevision`と、世代ごとのr1hn store path

### cask binaryがPATHに無かった

- Homebrewの`/opt/homebrew/bin`はPATHに無い。`dot.sh`はbrewを絶対pathで呼ぶため、これまで問題にならなかった
- `ant`は`packages.nix`のwrapperが絶対pathで呼ぶ。PATHは変えていない

### antのloginがClaude Codeの暗黙のfallbackになる

- `ant auth login`は`~/.config/anthropic`に`user_oauth` profileを書き、`active_config`で有効にする
- Claude Codeはそのprofileを、自分のloginが無い設定directoryのcredentialとして使う
- loginの無い空の設定directoryで`claude auth status --text`を実行すると`Profile: credentials-file · user_oauth · profile default`になった
- このときrequestは個人ConsoleのAPI課金になる。company groupの設定directoryでloginが切れた場合も同じになる
- r1hnは子processから`ANTHROPIC_*`を外すが、`~/.config/anthropic`はHOMEの下にあるので防げない
- 対処: wrapperが`ANTHROPIC_CONFIG_DIR`を`~/.config/anthropic-cli`にし、既存のloginもそこへ移した。空の設定directoryは`Not logged in`になる

### `r1hn account login`はsubscriptionのloginしか行わない

- Claudeの`[login] command`は`auth login --claudeai`に固定されている
- API課金のaccountは`claude auth login --console`で手動loginし、`r1hn account add --billing metered`で登録する
- `--console`のCLI loginは設定directoryにAPI keyを保存した。`claude auth status --json`は`authMethod: api_key`と`apiKeySource: /login managed key`を返す(Claude Code 2.1.332)
- keylessのConsole sign-inはtokenを`~/.config/anthropic`のprofileに書くので使わない

### model指定なしの起動がmeteredへ流れる

- subscriptionと同じgroupに入れると、`r1hn run --runtime claude --dry-run`がAPI課金のaccountを選んだ
- subscription accountが`limited`だったためである
- `run.rs`はmodel指定が無いとき`subscription_only`を偽にしてaccountを選ぶ。`[routing] metered = "off"`を見ない
- docsの「subscriptionから従量課金へは移らない」という方針と食い違う。r1hn 0394104で確認
- 回避: API専用のgroupに移した。fallbackはgroupをまたがない
- 未対応: harness-core側の修正

## 変更

- `nix/darwin/configuration.nix`: `anthropics/tap`とcask `anthropics/tap/ant`
- `nix/home-manager/programs/packages.nix`: `ant` wrapper
- `docs/guides/r1hn.md`: API課金のClaude accountの手順と注意点

## 検証

- `scripts/check full`が終了status 0
- 直前の正しい世代とのclosure差分は`ant` wrapperだけ
- 適用後の`configurationRevision`がorigin/mainの`1f0382b`(dirty)
- `ant auth status`が`~/.config/anthropic-cli`を使う
- loginの無い設定directoryが`Not logged in`
- `r1hn account list --check`でAPI accountが`metered`かつ`logged-in`
- dry-runでsubscription groupはsubscription accountを、API groupはAPI accountを選ぶ

## 未確認と残り

- API accountでの実際のturnと`/status`の表示。課金が発生するので所有者が確認する
- `~/dotfiles`をorigin/mainへ揃えること。未commitの作業が残っているので所有者が判断する
- 揃うまでは`DOTFILES_DIR`を付けない`dot apply`で再び巻き戻る

## 汎用化の検討(2026-11-28 追記)

今回の対処はhostごとのwrapperとgroup分けで回避しており、r1hn本体の設計の穴は残っている。harness-core main(0394104)のコードで確認した。

### 1. metered可否の判定が8か所に散っている

- 判定を行う場所: `run.rs`(model指定なしは常に`false`) `fallback.rs` `models.rs:1755` `session/turn.rs` `assistant.rs` `ask.rs` `worker_move.rs` `run_loop.rs:675`(常に`false`)
- `[routing] metered`は`"off" | "fallback" | "last"`の文字列のまま比較されている
- 上の「model指定なしの起動がmeteredへ流れる」はこの散在から起きた
- 案: `routing.rs`に`enum Metered { Off, Fallback, Last }`と、唯一の判定関数`allows_metered(routing, from, explicit_account)`を置き、全経路をそれに通す
- 方針: account明示時だけmeteredを許し、それ以外は`[routing] metered`に従う
- 効果: API accountをsubscriptionと同じgroupに置けるようになり、API専用groupという回避が不要になる

### 2. billingが申告だけで観測していない

- billingは台帳の`billing`か、providerごとの既定値で決まる
- `claude auth status --json`の`authMethod`(`api_key`かclaude.aiか)を読んでいない。`[status]`は`/loggedIn`だけを見る
- 案: manifestの`[status]`に`billing`のpointerを足し、`account list --check`で台帳と実際が食い違えば警告する
- 案: `account add`は観測値を既定にする
- 補足: `personal-mistral`はAPI keyなのに台帳で`subscription`になっている。同じ検査で見つかる

### 3. loginがsubscriptionの方式しか持たない

- `runtimes/claude.toml`の`[login] command`が`--claudeai`に固定されている
- 案: `[login.subscription]`と`[login.metered]`(`--console`)に分け、`r1hn account login --billing metered`で選べるようにする
- login後に2のbilling観測で結果を確かめる

### 4. file経由のcredential fallbackを塞いでいない

- `[env] credential_prefixes`は`ANTHROPIC_*`を子processから外す。そのため`ANTHROPIC_CONFIG_DIR`も消え、Claude Codeは既定の`~/.config/anthropic`を読む
- 確認済み: 空の設定directoryで`ANTHROPIC_CONFIG_DIR=~/.config/anthropic-cli`を渡すと`user_oauth` profileが使われた。存在しないpathを渡すと`Not logged in`になった
- 今の`ant` wrapperはMacの`ant`経由のloginだけを防ぐ。homelabや素の`/opt/homebrew/bin/ant`、SDKなど別のtoolが既定の場所へ書くと再発する
- 案: manifestの`[env]`に「外した後に固定する変数」を足し、claudeの子processへ`ANTHROPIC_CONFIG_DIR=<config_dir>/.no-anthropic-profile`を渡す
- これで全hostで、各accountは自分の設定directoryのcredentialしか使わなくなる
- 判断: `ant` wrapperは残してよい(antのlogin置き場の整理として)。安全策としてはr1hn側が正

### 5. usage表示がmeteredに合っていない

- `r1hn usage`はmetered accountにもquotaとresetの欄を出す。値は`unknown`と`-`になる
- 案: meteredは「quota対象外」と表示し、必要なら使用額(Console)を別欄に出す。優先度は低い

### 6. `dot apply`の暗黙のcheckout

- `flake="${DOTFILES_DIR:-$HOME/dotfiles}"`のため、古いbranchのまま止まった`~/dotfiles`をbuildしてsystemが巻き戻った
- checkoutが3つある: `~/dotfiles`は`feature/lint-baseline`で99 commit遅れ、未commitは29件。`~/dotfiles-platform`はdetachedのorigin/main。`~/dotfiles-ant`は`feature/ant-cli`
- 案A: `dot apply`が、HEADがorigin/mainの祖先でない、または遅れているときに止まる。`--force`で続行する
- 案B: 適用元を1つに決め、その既定を`dot.nix`で固定する
- 推奨: Aを入れる。誤ったcheckoutからの適用は他の経路でも起きるため

### 実装順の提案

1. harness-core: 1と4(安全に直結する。testを足しやすい)
2. harness-core: 2と3(manifestとCLIの追加)
3. dotfiles: 6のAと、r1hnのpin更新
4. 1が入ったら、API accountを`personal` groupへ戻すか判断する(所有者)

### 実施状況(2026-11-28 夜)

- 1と4はharness-coreの`fix/metered-policy`(`4868eaf`、未push)で実装した。`scripts/check full`は終了status 0
  - 1: `routing::Metered`と`routing::Pay`を足し、開始時は`Pay::starts_metered`、limit後の移動は`Pay::moves_to`だけで決める
  - 1の規則: account明示時は常に使う。明示がないとき、`off`ではgroupにsubscription accountがあればAPI keyを選ばない。API keyしか無いgroupでは使う
  - 4: `runtimes/claude.toml`の`[home.vars]`で`ANTHROPIC_CONFIG_DIR=<account>/.anthropic`を渡す。実機でMaxとConsoleの両accountが`logged-in`のまま
- 未着手: 2と3(billing観測、metered login)、6(`dot apply`の誤checkout防止)、dotfilesのpin更新
- これが入ればAPI accountを`personal` groupへ戻せる。戻すかは所有者が決める

## 2026-11-29 続き

- r1hnの`[[dir]]`ルールをmacとhomelabの`~/.config/r1hn/config.toml`から削除した。backupは`config.toml.before-dir-removal-20261129`。仕組み(コード)は残した
- repo名: `harness-core`を`r1-harness`へ、`ui-atlas`を`r1-studio`へ改名した。`olympus`と`home-assistant`はarchiveした
- 1と4: r1-harness #175(`fix/metered-policy`)
- `r1hn run`がlimitを開いている間に検知し、clientを閉じて選択肢を出す: r1-harness #176
- testとCIの整理: r1-harness #177
- loopとmodel gatewayの第1段: r1-harness #178。設計は https://github.com/r1cA18/r1-harness/blob/main/docs/decisions/2026-11-29-open-loop-and-model-gateway.md
- 6: `dot apply`はorigin/mainより遅れたcheckoutを止める。`--force`で続行する(このbranch)
- 未着手: 2+3(billingの観測とmetered login)。gatewayの`api_key` accountで用途の多くは置き換わる
