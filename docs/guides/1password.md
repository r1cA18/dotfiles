---
title: 1Passwordで秘密を扱う
created: 2026-12-01
type: guide
tags: [1password, secrets]
---

# 1Passwordで秘密を扱う

API key、token、`.p8`などの秘密は1Passwordを正本にする。repo、shellの起動file、`~/.config`の平文fileには置かない。

## account

| 短い名前  | 用途                                                |
| --------- | --------------------------------------------------- |
| `my`      | 個人。`OP_ACCOUNT`の既定値なので`--account`を省ける |
| `c-style` | 会社。会社の秘密は会社accountのEmployee vaultに置く |

個人accountに入るための情報は個人のvaultに残す。そのaccount自身の中には入れない。

## item名

`<vendor>-<service>-<purpose>[-<id>]`の形にする。

- 小文字のkebab-case。Apple側の表示と照らすKey IDだけは大文字のまま付ける
- 空白、括弧、記号を使わない。`op://<vault>/<item>/<field>`をquoteなしで書ける
- 例: `apple-apns-r1-9N8ABTZ2N8`、`apple-asc-api-personal-TS7BN66278`、`firecrawl-api-personal`、`anthropic-api-cstyle`
- API keyは「API認証情報」のitemにし、値は`credential`欄に入れる
- `.p8`などのfileは添付する。Key ID、Team ID、Issuer IDなどは欄に書く
- 秘密の値はpasswordか隠す型の欄に入れる。テキスト欄には入れない

## 使い方

使うcommandにだけ渡す。shellの起動時に読み込むと、shellを開くたびに承認が要る上、すべてのprocessに値が渡る。

- 環境変数で渡すもの: `~/.config/op/env/<name>.env`に参照だけを書き、`op run --env-file ... -- CMD`で実行する
  - 参照fileは`nix/home-manager/programs/packages.nix`の`opEnvFiles`が作る
  - 会社のkeyは`op run --account c-style ...`。`clw`のaliasがこの形
- fileで渡すもの: 一時directoryに取り出して、終わったら消すwrapperを作る
  - `with-asc CMD`: App Store Connect API keyを`fastlane`、`altool`、`xcodebuild`に渡す
- 1回だけ値が要るとき: `op read --no-newline op://...`。`--no-newline`が無いと末尾に改行が付く

## 新しい秘密を足す

1. 1Passwordに上の規則でitemを作る
2. 環境変数で使うなら`opEnvFiles`に1行足して`dr`する
3. 元の平文fileやDownloadsのfileを消す

## homelab

homelabではdesktop appの承認dialogを見る人がいないので、Service Accountを使う。

- 個人accountの`homelab` vaultに、homelabで要る秘密だけを置く(今は`apple-apns-r1-9N8ABTZ2N8`)
- Service Account `homelab-r1hnd`は`homelab` vaultの読み取りだけを持つ。tokenはPersonalの`1password-sa-homelab-r1hnd`にも控える
- tokenはhomelabの`~/.config/op/service-account.env`(`OP_SERVICE_ACCOUNT_TOKEN=...`、0600)。r1hndのsystemd unitが`EnvironmentFile`で読む。r1hndが起動するclientには渡らない
- r1hndの設定は`op://homelab/...`で参照する。例 `[push] key = "op://homelab/apple-apns-r1-9N8ABTZ2N8/AuthKey_9N8ABTZ2N8.p8"`
- 漏れたときは1Password.comでService Accountのtokenを無効にし、作り直して上のfileを置き換える

## diskに置いてよいもの

読むtoolがfileしか受け付けず、wrapperで渡せないものだけ。0600で置き、1Passwordと同じものかをhashで確かめておく。

- 会社のprojectの設定がpathを直接参照しているkey。projectの手順が変わるまで置く
- Macのr1hndが読むMistralのkey(`~/.config/r1hn/keys/mistral`)。daemonはdesktop appの承認を受けられないため
