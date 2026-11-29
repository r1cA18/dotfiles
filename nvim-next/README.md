# nvim-next

LazyVimを使わないNeovim設定の試用版。既存の `nvim/` と並走させて比べるためのもので、既存設定には一切触れない。

- plugin managerはlazy.nvim。distributionは使わない
- LSP serverとformatterのbinaryはNix供給 (`nix/home-manager/programs/neovim.nix` の `extraPackages`)。Masonは使わない
- 1 file = 1役割。`lua/plugins/<役割>.lua` を消せばその機能だけが消える
- 使い方は `docs/guides/neovim-next-tutorial.html` をbrowserで開く

## 起動

```bash
NVIM_APPNAME=nvim-next nvim
```

`NVIM_APPNAME` によって設定とdataが既存環境と完全に分かれる。

| 対象           | 既存                  | 試用版                     |
| -------------- | --------------------- | -------------------------- |
| 設定           | `~/.config/nvim`      | `~/.config/nvim-next`      |
| pluginとparser | `~/.local/share/nvim` | `~/.local/share/nvim-next` |
| state / log    | `~/.local/state/nvim` | `~/.local/state/nvim-next` |
| cache          | `~/.cache/nvim`       | `~/.cache/nvim-next`       |

### 試用symlink (Nix管理外)

`~/.config/nvim-next` はこのdirectoryへのsymlink。試用のために手動で1本だけ作った一時的なもので、Nix (home-manager) は管理していない。

```bash
ln -s ~/dotfiles/nvim-next ~/.config/nvim-next
```

新しいmachineで試す場合は上のsymlinkを作ってから次を実行する。pluginの取得とtreesitter parserのbuildが走る。

```bash
NVIM_APPNAME=nvim-next nvim --headless "+Lazy! sync" +qa
```

試用をやめる時は次の4つを消せば痕跡は残らない。

```bash
rm ~/.config/nvim-next
rm -rf ~/.local/share/nvim-next ~/.local/state/nvim-next ~/.cache/nvim-next
```

## 構造

```
nvim-next/
  init.lua                 # leaderを決めてconfig/を順にrequireするだけ
  lazy-lock.json           # pluginのpin (commit)
  stylua.toml
  scripts/
    build-parsers.lua      # treesitter parserの暫定build (後述)
  lua/
    config/
      options.lua          # Neovim既定から変える値だけ
      keymaps.lua          # pluginに依存しないkeymapだけ
      autocmds.lua
      lazy.lua             # lazy.nvimのbootstrapと lua/plugins/ の読み込み
    plugins/
      <役割>.lua           # pluginのspecとそのkeymapと設定
```

### 役割file一覧

| file              | 役割                       | plugin                                 |
| ----------------- | -------------------------- | -------------------------------------- |
| `colorscheme.lua` | 配色                       | tokyonight.nvim / catppuccin           |
| `icons.lua`       | icon                       | mini.icons                             |
| `picker.lua`      | fuzzy picker               | fzf-lua                                |
| `files.lua`       | file操作                   | oil.nvim                               |
| `format.lua`      | format                     | conform.nvim                           |
| `completion.lua`  | 補完                       | blink.cmp (`1.*`)                      |
| `git.lua`         | git差分signとhunk操作      | gitsigns.nvim                          |
| `lsp.lua`         | LSP                        | nvim-lspconfig (定義集)                |
| `syntax.lua`      | treesitter highlightとfold | nvim-treesitter (checkoutのみ)         |
| `autotag.lua`     | HTML / JSX tagの自動閉じ   | nvim-ts-autotag                        |
| `pairs.lua`       | 括弧の自動閉じ             | mini.pairs                             |
| `surround.lua`    | 囲み文字の操作             | mini.surround                          |
| `motion.lua`      | 画面内jump                 | flash.nvim                             |
| `statusline.lua`  | statusline                 | lualine.nvim                           |
| `breadcrumbs.lua` | winbarのbreadcrumbs        | dropbar.nvim                           |
| `diagnostics.lua` | diagnosticsの表示          | tiny-inline-diagnostic.nvim            |
| `cursor.lua`      | cursor animation           | smear-cursor.nvim                      |
| `rainbow.lua`     | 括弧の深さ別の色分け       | rainbow-delimiters.nvim                |
| `highlight.lua`   | TODO類と色codeの強調       | mini.hipatterns                        |
| `keyhint.lua`     | 次に押せるkeyの表示        | mini.clue                              |
| `messages.lua`    | messageとcmdlineの表示     | なし (0.12 builtinの `ui2`)            |
| `notify.lua`      | 通知popup                  | snacks.nvim (notifierのみ)             |
| `dashboard.lua`   | 起動画面                   | snacks.nvim (dashboardのみ)            |
| `indent.lua`      | indent guide               | snacks.nvim (indentのみ)               |
| `markdown.lua`    | Markdownのbuffer内描画     | render-markdown.nvim                   |
| `notes.lua`       | Obsidian vault連携         | obsidian.nvim (`~/vault` がある時だけ) |

pluginは合計25個 (lazy.nvim自身を含む)。

### 守っている約束

- file名はplugin名ではなく役割名。pluginを替える時に触るのはその1枚だけ
- pluginのkeymapと設定は同じfileに置く。`config/keymaps.lua` はpluginを呼ばない
- 役割file同士でrequireし合わない。iconのような任意依存はplugin側の自動検出に任せる
- snacks.nvimは3つのfileが1機能ずつ明示的に有効化する。lazy.nvimが `opts` を合成するのでどれか1枚を消しても残りは動く
- 0.12のbuiltin LSP keymap (`grn` `gra` `grr` `gri` `grt` `grx` `gO` `K`) は上書きしない

## pluginの足し方

1. `lua/plugins/<役割>.lua` を作りspecを返す。keymapは `keys` に書く
2. Neovimを開き `:Lazy install` を実行する。`lazy-lock.json` にpinが入る
3. 他の役割fileからrequireしない。連携が必要なら `pcall(require, ...)` で任意依存にする

```lua
-- Role: 何をするか1行で
return {
  {
    "owner/plugin.nvim",
    event = "VeryLazy",
    opts = {},
    keys = {
      { "<leader>xx", "<cmd>Something<cr>", desc = "Do something" },
    },
  },
}
```

## pluginの消し方

1. `lua/plugins/<役割>.lua` を削除する (迷う間は `lua/plugins/` の外へ移動するだけでもよい)
2. Neovimを開き `:Lazy clean` を実行する。pluginの実体と `lazy-lock.json` の行が消える

補足

- `messages.lua` はpluginを持たないので削除だけで済む
- snacks.nvimの実体は `notify.lua` `dashboard.lua` `indent.lua` の3枚を全部消した時に `:Lazy clean` の対象になる
- `syntax.lua` を消す時は `nvim-next/scripts/build-parsers.lua` と `~/.local/share/nvim-next/site/` も消す
- `keyhint.lua` にはgroup名 (`+file` 等) だけがある。役割fileを消してもhintが空になるだけでerrorにはならない

## pluginの更新

`:Lazy update` を実行して動作を確かめる。`checker` は切ってあるので自動では更新を取りに行かない。nvim-treesitterのcheckoutが更新された時はparserのbuildが自動で走る。

## treesitter (暫定構成)

現状のNix設定はgrammarを供給できていない。nvim-treesitter自身のinstallerは `tree-sitter` CLIを要求するがこれもNixに無い。試用版は `dr` なしで動かすため次の方式を取っている。

- highlightはbuiltinの `vim.treesitter.start()` をFileType autocmdで呼ぶ (`lua/plugins/syntax.lua`)
- nvim-treesitterはpluginとしては読み込まない。checkoutを「parserのrevision表」と「query集」として使うだけ
- `nvim-next/scripts/build-parsers.lua` がそのrevision表のとおりにgrammarのsourceを取得し `cc` でcompileして `~/.local/share/nvim-next/site/parser/` に置く。対応するqueryは `site/queries/` へsymlinkする。parserとqueryは同じcheckoutから取るので版がずれない
- このscriptはlazy.nvimの `build` として登録してあり nvim-treesitter のinstall時とupdate時に自動で走る。必要なのは `curl` `tar` `cc` とnetwork
- 手動実行: `NVIM_APPNAME=nvim-next nvim -l ~/dotfiles/nvim-next/scripts/build-parsers.lua`

buildする言語はscript冒頭の `langs` で決める。現在は bash / css / html / javascript / json / lua / markdown / markdown_inline / nix / python / rust / toml / tsx / typescript / yaml。c / query / vim / vimdoc はNeovim同梱のparserとqueryをそのまま使う。

言語を足す時は `langs` に名前を足してscriptを再実行する。`tree-sitter generate` が必要なgrammarはこの方式では扱えずerrorで知らせる。

## 本採用時にNix側で必要な変更

未実施。試用の結果で採用を決めた後に行う。`nix build` での検証はしていないので下の案は未検証。

1. 配置の切り替え (`neovim.nix`)
   - `nvim-next/` を `nvim/` に置き換えるかsymlink先を変える
   - `init.lua` を自前で持つので `programs.neovim.initLua` を外す。home-managerが `init.lua` を生成しない状態にしたうえでdirectory全体を1本のout-of-store symlinkにする (生成を止める方法は要検証)
   - 手動の `~/.config/nvim-next` symlinkを消す
2. treesitterをNix供給に一本化 (`neovim.nix`)
   - `withAllGrammars` を文字列補間しても本体pluginのpathしか得られない。grammarとqueryは `dependencies` に入っている (`nix eval` で言語毎に `...-grammar-<lang>` と `...-queries-<lang>` の2つが並ぶことを確認済み)
   - 案: 使う言語だけ `withPlugins` で選び `dependencies` を `symlinkJoin` したpathをwrapperの環境変数で渡す

     ```nix
     treesitter = pkgs.vimPlugins.nvim-treesitter.withPlugins (p: with p; [
       bash css html javascript json lua markdown markdown_inline
       nix python rust toml tsx typescript yaml
     ]);
     treesitterRuntime = pkgs.symlinkJoin {
       name = "nvim-treesitter-runtime";
       paths = treesitter.dependencies;
     };
     # extraWrapperArgs = [ "--set" "TREESITTER_RUNTIME" "${treesitterRuntime}" ];
     ```

   - Neovim側は `lua/config/lazy.lua` の `performance.rtp.paths` にそのpathを足す (lazy.nvimはrtpをresetするので `vim.opt.rtp:append` では消える)
   - そのうえで `lua/plugins/syntax.lua` から nvim-treesitter のspecを外し `nvim-next/scripts/build-parsers.lua` と `site/parser` `site/queries` を消す
   - 未検証の点: join後に `parser/<lang>.so` と `queries/<lang>/` が期待どおり並ぶか。`ecma` `jsx` `html_tags` のようなquery専用の依存が含まれるか
3. activation hook (`neovim.nix` の `nvimLazyRestore`)
   - 設定名が `nvim` に戻るならそのまま使える
4. formatter (`nix/treefmt.nix`)
   - `settings.global.excludes` は `nvim/**` だけを除外している。`nvim-next/` という名前のまま残す間は `nvim-next/**` を足さないとprettierが `lazy-lock.json` と `README.md` を整形対象にする
5. 不要になるもの
   - `withRuby` `withPython3` (必要とするpluginなし)
   - `~/.local/share/nvim` の古いparserとMasonの残骸
6. `docs/guides/neovim.md` を新構成に合わせて書き直す
