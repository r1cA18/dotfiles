# App Store Connect API Key セットアップ

## 1. API Key を作成

1. [App Store Connect](https://appstoreconnect.apple.com) にアクセス
2. **Users and Access** → **Integrations** → **App Store Connect API**
3. **Generate API Key** をクリック
4. 設定:
   - **Name**: `Fastlane` など識別しやすい名前
   - **Access**: `Admin` または `App Manager`
5. **Generate** をクリック

## 2. 必要な情報をメモ

| 項目 | 場所 | 例 |
|------|------|-----|
| **Issuer ID** | ページ上部 | `xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx` |
| **Key ID** | 作成したキーの行 | `ABC123XYZ` |
| **.p8 ファイル** | Download ボタン | `AuthKey_ABC123XYZ.p8` |

**重要**: .p8 ファイルは **1回しかダウンロードできない**。紛失した場合は新しいキーを作成する必要がある。

## 3. 1Passwordに保存する

この環境では`.p8`をdiskに置かない。1PasswordのPersonal vaultにAPI認証情報のitemを作り、`.p8`を添付する。

- item名: `apple-asc-api-<purpose>-<KEY_ID>`(例 `apple-asc-api-personal-ABC123XYZ`)
- 欄: `Key ID`、`Team ID`、`Issuer ID`
- 保存後に`~/Downloads`の`.p8`を消す

## 4. 使う

`with-asc`がkeyを一時directoryへ取り出し、環境変数を付けてcommandを実行する。終わると一時fileは消える。

```bash
with-asc fastlane pilot builds
with-asc xcrun altool --list-apps --apiKey "$APP_STORE_CONNECT_API_KEY_KEY_ID" --apiIssuer "$APP_STORE_CONNECT_API_KEY_ISSUER_ID"
```

渡す環境変数は`APP_STORE_CONNECT_API_KEY_KEY_ID`、`_ISSUER_ID`、`_PATH`、`_KEY_FILEPATH`と`API_PRIVATE_KEYS_DIR`。別のkeyを使うときは`with-asc`の`key_id`を変える(dotfilesの`nix/home-manager/programs/packages.nix`)。

---

## トラブルシューティング

### "Invalid token" エラー

- Issuer ID または Key ID が間違っている
- .p8 ファイルの内容が正しくない（改行などに注意）

### "Forbidden" エラー

- API Key の Access が不足している（Admin または App Manager が必要）
- Team ID が間違っている

### 環境変数が読み込まれない

環境変数は`with-asc`の中でだけ付く。shellの起動時には読み込まない。`with-asc env | grep APP_STORE`で確かめる。
