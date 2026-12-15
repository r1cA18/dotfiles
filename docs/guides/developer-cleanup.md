# 開発環境の定期掃除

macOSのuser launchd jobで毎日01:00に掃除し1時間ごとに空き容量を確認する。
ログイン時にも容量を確認する。空き100GiB以上の監視処理は容量取得だけで終了する。
homelabはsystemd user timer`developer-cleanup.timer`で毎日01:00に同じ日次処理を行う。停止中に逃した回は次の起動時に実行する。容量監視はない。

設定は`nix/home-manager/programs/developer-cleanup.nix`と同じディレクトリの`developer-cleanup.py`で管理する。
通常の反映経路は`dr`。
Pythonは`-I`で起動しscript配置先のNix store直下をimport探索に加えない。
CPUはNice 10で低優先度にする。I/Oは標準設定にする。
この環境ではBackgroundとLowPriorityIOの組み合わせで起動と探索が数分以上待たされたため適用しない。

## 対象と保持条件

| 対象                                                 | 処理                                                                                                                                               |
| ---------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------- |
| Rust `target`                                        | merged PRのprojectは1日保持。通常7日保持。空き100GiB未満では3日保持。空き50GiB未満では通常1日・非稼働linked worktreeは6時間保持で150GiBを目指す    |
| `node_modules` `.next` `.venv` `.build` `build`      | 日次(空き50GiB未満では毎時監視でも対象)。通常14日保持。空き100GiB未満では7日。空き50GiB未満では3日(linked worktreeは6時間)。条件は下記             |
| `.device-lab/*` QA build生成物                       | 日次(空き50GiB未満では毎時監視でも対象)。最新5件と14日以内(圧迫時7日)を保持し古いrunの`DerivedData`・`.xcresult`等だけを回転。報告とsourceは保護   |
| Xcode DerivedData                                    | 日次。`~/Library/Developer/Xcode/DerivedData`の項目ごとに14日保持。MobileAndonは対象外                                                             |
| Nix user profileとGC roots                           | 日次。最低5世代と14日以内の世代を保持。30日超未更新の`.direnv` root(MobileAndon除外)と24時間超残留の`nh-darwin*`一時rootを解除                     |
| uv                                                   | 日次。uvが動いていなければ`uv cache prune`で不要cacheを整理                                                                                        |
| pnpm                                                 | 日次。`pnpm store prune`でどのprojectも参照しないpackageを整理                                                                                     |
| Cargo home                                           | 日次。Rust buildが動いていなければ`cargo-cache --autoclean`で展開済みsourceとgit checkoutを削除。取得済みarchiveは残す                             |
| OrbStack Docker (container・BuildKit・image・volume) | 日次。7日超停止containerの削除・BuildKit cacheの7日超prune＋10GiB上限適用・30日超dangling image整理・7日超未使用のbuild/cache/一時QA DB volume整理 |
| Git clone・worktree                                  | 日次。安全条件をすべて満たし保持期間(macOS 30日 / Linux 60日)を超過した未使用checkoutを自動アーカイブし理由と復元手順をログへ記録                  |

Rust `target`と依存の生成物の探索範囲は`~/Develop`・`~/Workspaces`・`~/orca/workspaces`とagentのscratchpad`/private/tmp/claude-<uid>`。
scratchpadのcloneはclone reportに含めない。
project内の`.local`と`.device-lab`は通常の生成物・clone探索から除外し、`.device-lab`配下の古いQA build生成物(`DerivedData`・`*.xcresult`・`*.xcarchive`等)だけを別ポリシーで回転する。
隣接する`Cargo.toml`と`.rustc_info.json`および正しいsignatureの`CACHEDIR.TAG`が必要。
`CACHEDIR.TAG`が存在しない場合はprofile directoryにCargoの`.fingerprint`があれば対象にする。不正なsignatureのtagは対象外。
配下の全ファイルとディレクトリのmtimeとctimeが保持期間より古くbuild単位の読み取り記録も保持期間より古い場合だけ候補にする。
fingerprintのファイルは読み取り検出のためにatimeを変更するのでmtimeだけで判定する。
symlinkを含む生成物とGit追跡済みの生成物および状態を確認できないprojectは残す。

## 使用中のtargetの部分回収

target全体が新しくても内部に古いbuild単位が溜まる。
featureやtest・example・`-p`の違いでCrateごとに別の出力が作られCargoは古い出力を消さない。
macOSのunpacked debug情報では作業中のcrateのcodegen単位ごとの`.o`も残る。

APFSはatimeがmtimeより古い場合だけatimeを更新する。一度読まれたファイルはその後の読み取りを記録しない。
そのためfingerprintのファイルのatimeをmtimeの1秒前へ戻してから次の確認でatimeがmtime以上なら読まれたと判断する。
Cargoは変更のないbuildでもfingerprintを読むためbuild単位ごとの最終利用が分かる。
初めて見た単位は読み取り履歴なしとして扱い観測開始から3日は削除しない。
観測結果は`units.json`にtargetと単位ごとの初回観測時刻と最終読み取り時刻として保存する。

確認と削除はtarget内の各profileの`.cargo-lock`を排他lockできたときだけ行う。Cargoはbuild中このlockを保持する。
lockを取れないtargetはbuild中として飛ばし前回までの記録を残す。
3日以上読まれていない単位のfingerprint・`build`・`deps`と`examples`の同じhashの出力を削除する。
merged PRのprojectは1日。3日以上書き込みのない`incremental`のsessionも削除する。
fingerprintから先に削除し中断しても次のbuildで作り直される状態を保つ。
target全体の削除でもlockを保持したままrenameする。
回収量は他のpathとhardlinkを共有しないファイルだけを数える。summaryに`pruned_units`と`pruned_bytes`を残す。
過去の中断で残った`.developer-cleanup-*`は削除せず`leftover_bytes`とログで知らせる。

PRのmergeで作業が終わったprojectは1日以上未更新のtargetを日次と圧迫時の毎時処理で回収する。
条件はcheckoutがcleanでbranchが既定branch以外であり`gh`のmerged PRの`headRefOid`がHEADと一致すること。
merge後に追加commitや未commitの変更がある場合は通常の保持条件に戻す。
`gh`の認証失敗やnetwork失敗も通常の保持条件として扱う。使用中確認やrename後の再確認は共通。
最終アクセス日時ではないため更新のない生成物を最近使った場合は再buildが必要になる可能性がある。

## 依存とframeworkの生成物

`node_modules`と`.next`は隣に`package.json`がある場合だけ対象にする。`.venv`は`pyvenv.cfg`がある場合だけ対象にする。
SwiftPMの`.build`は隣に`Package.swift`がある場合、Xcode/Swiftの`build`は隣に`Package.swift`・`*.xcodeproj`・`*.xcworkspace`・`project.yml`がありかつ`build/`内にXcode生成物(`Build`・`Intermediates.noindex`・`ModuleCache.noindex`・`Index.noindex`・`SourcePackages`)を含む場合、Gradleの`build`は隣に`build.gradle`/`build.gradle.kts`/`settings.gradle`/`settings.gradle.kts`がある場合だけ対象にする。
Git管理下のprojectだけを対象にし生成物がGit追跡済みなら残す。
生成物自身と直下の項目(Swift/Xcode/Gradleは2階層まで)・manifestとlockfile(`*.xcodeproj/project.pbxproj`を含む)・worktreeのHEAD reflogのmtimeがすべて保持期間より古い場合に候補にする。
pnpmのsymlinkを含むため配下全体の走査はしない。
Git indexは走査やpromptの`git status`でも更新されるため活動の判定に使わない。
対象project内にopen fileやprocessの作業directoryがあれば残す。
同じproject内の一時pathへrenameしてから使用状況を再確認して削除する。使用が始まっていれば元へ戻す。

## 掃除しない印

projectかその親directoryに`.developer-cleanup-keep`を置くとそのproject内の生成物を掃除しない。
DerivedDataでは項目自身かその親に置く。

対象project内にopen fileや実行中の出力またはprocessの作業directoryがあれば残す。
Rust builderの作業directoryが対象の親directoryの場合も保護する。
無関係なXcodeや他projectのbuildを理由に全Rustの掃除を止めることはない。
削除直前にも使用状況と更新時刻を確認する。
確認した古いtargetを同じproject内の一時pathへrenameして使用状況と配下の更新時刻を再確認する。
新しく開始したbuildは元のtargetへ出力するため掃除先と重ならない。
Cargoは中立な作業directoryから`--offline --frozen`で起動しtargetとbuild directoryを切り離したpathに固定する。
競合や失敗時は残った出力を元へ戻す。新しいtargetができていれば上書きせず一時pathをログに残す。
processの強制終了などで`.developer-cleanup-*/target`が残った場合は自動削除せず調査対象にする。
二重起動は日次と毎時で共有するファイルlockで防ぐ。

## MobileAndonとiOSの保護

MobileAndonは名前の大文字小文字と区切り文字の違いを正規化して保護する。
別名cloneやworktreeについてもGit common directoryとremote URLを確認する。
該当projectはRust掃除とclone候補判定から除外する。

MobileAndonのrepository source・`target`・`.build`・`build`・clone候補判定とXcode DerivedDataは保護し続ける。
`.device-lab/*`については最新5件と14日以内(圧迫時7日)のQA runを保持した上で、それより古いrun配下の`DerivedData`・`Build/Intermediates.noindex`・`Build/Products`・`*.xcresult`・`*.xcarchive`等の使い捨てbuild生成物だけを回転する。QAログ・Markdownレポート・JSON証跡・symlink・`.developer-cleanup-keep`付きrunとrepository sourceは保持する。
Archives・DeviceSupport・Simulator本体は自動削除しない。

DockerはOrbStackのローカルsocketと一時configを明示する。
remote contextや選択中builderを引き継がずOrbStack停止中は起動しない。
7日以上前に終了した停止container(稼働中とMobileAndonと`developer-cleanup.keep=true`は除外)を整理し、BuildKit cacheは7日超の未使用分をpruneした上で期間制限なしの`--max-used-space 10GiB`で上限を強制する。
dangling imageは30日超を整理し、tag付きimageは削除しない。
参照数0(`dangling=true`)のvolumeのうち明示的なbuild/cache用(`*-cargo-target`・`*-rust-target`・`*-cargo-cache`・`*-rustup`・`*-venv`・`*-node-modules`・`*-pnpm-store`・`*-gradle-cache`・`*-sccache`・`*-build-cache`・`*-uv-cache`等)および一時DB用(`ephemeral`/`tmp`/`smoke`/`playwright`/`fixture`/`e2e`＋DB名)で、`docker-volumes.json`で保持期間以上連続して未参照と観測されたものだけを削除し、永続データvolumeと汎用名(`backup_target`・`media_cache`等)とMobileAndon関連volumeは保持する。
Bun cache・アプリ設定・agent履歴とCargo homeの取得済みarchiveもこのjobでは削除しない。
Bunにはprojectが参照しないcacheだけを消す手段がないため手動で`bun pm cache rm`を使う。

## cloneのreport

Git statusだけではignoredの`.env`等を保護できないため別途検査する。
全local branchとHEADの未push相当commit・stash・ignored data・他worktree・入れ子repo・稼働状況を確認する。
条件を満たすstandalone cloneを`review_candidate`として記録する。
remote refsは取得済みの値でありfetchや作業完了確認は行わない。
この判定だけで安全な削除を保証するものではない。
ファイル内容はreportに保存しない。
候補と過去に記録したcloneは復元用のremote URLとHEADも永続台帳へ保存する。
URLの認証情報とqueryとfragmentは除去する。認証設定やremoteの存続は別途必要になる。

## cloneの日時と永続台帳

以前の候補表の日付はHEADのcommit日でありcloneした日時ではなかった。
commit日と作成・変更・観測の日時を分けて自動記録する。

| 記録                            | 意味と制約                                                                       |
| ------------------------------- | -------------------------------------------------------------------------------- |
| `directory_created_at`          | filesystemのbirthtime。コピーや復元でも変わるためclone実行日時の保証にはならない |
| `last_tracked_file_modified_at` | 現存するGit追跡ファイルの最新mtime。内容を変更した日時の目安                     |
| `last_tracked_file_changed_at`  | 同ファイルの最新ctime。metadataの変更も含む                                      |
| `head_committed_at`             | HEADのcommit日。ローカルの利用時期とは別                                         |
| `first_seen_at`                 | この台帳でそのcloneを初めて観測した日時                                          |
| `unchanged_since`               | ファイルmetadataとHEADとrefsと候補判定理由の変化を観測していない期間の開始       |
| `last_seen_at`                  | Git状態とファイルmetadataの観測に成功した最新日時                                |

最初の観測時に過去の未使用期間は付与しない。
日次観測で状態が30日間変わらず作成・変更日時も30日以上前の場合に`age_review_candidate`をtrueにする。
観測間隔が2日を超えた場合と時計が逆行した場合は不変期間を最初から数え直す。
読むだけの利用や観測の間に発生して痕跡が残らない操作は検出できない。
この判定は見直し用であり未使用や削除の安全性を保証しない。clone削除機能は無効のまま。

台帳は掃除対象外の`~/Develop/developer-cleanup/`に置く。
このdirectoryはRust掃除とclone候補の探索から除外する。
directoryは700でファイルは600。publicなdotfilesには実際の一覧を保存しない。

| ファイル                  | 内容                                                                  |
| ------------------------- | --------------------------------------------------------------------- |
| `repositories.json`       | 現在と過去のcloneの原本。元の場所・復元元・HEAD・日時・判定理由を保持 |
| `repository-events.jsonl` | 初回観測・変化・消失の追記履歴。定期掃除ではrotateも削除もしない      |
| `repositories.md`         | 閲覧用の一覧と復元先情報。原本から再生成                              |

cloneが消えても台帳の行は削除しない。
同じ場所にcloneを作り直した場合はfilesystem identityを分けて古い行も残す。
`missing`は場所が見つからないという意味で削除者と原因は未確認。
探索root自体にアクセスできない場合は`unverifiable`にする。
台帳を置くDevelop自体が利用できない場合は更新を中止し空のDevelopを作り直さない。
このツールによるclone削除履歴は現時点では存在しない。
将来clone削除を実装する場合は削除前の復元情報と実行結果を追記する必要がある。
この台帳は改ざんを防ぐ証明や完全なbackupではない。台帳専用のbackup設定は追加していない。
台帳は各hostの`~/Develop`に置き、host間で同期しない。

日次処理は新規候補も登録する。
`--inventory-only`は前回の候補と台帳の既知cloneだけを再確認しcacheを掃除しない。
全体の日次reportは上書きせず`inventory-report.json`に今回の確認結果を保存する。

## Nix storeとSyncthing

| host  | 処理                                                                                                                                                           |
| ----- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| macOS | nix-darwinの`launchd.daemons.nix-gc`が日曜02:00にsystem世代を最新10世代へ制限してから14日超を削除しstore GCを行う。`nix.optimise`がstoreをhard link化する      |
| macOS | `developer-cleanup`が日次でuser世代を最新5世代＋14日以内に保ち、30日超未更新の`.direnv` GC root(MobileAndon除外)と24時間超残留の`nh-darwin*`一時rootを解除する |
| Linux | Home Managerの`nh-clean.timer`が毎週`--keep 5 --keep-since 14d`で世代を削除しstore GCを行う                                                                    |
| Linux | Ansibleが`/etc/nix/nix.custom.conf`へ`auto-optimise-store = true`を書く。`dot server apply`で反映する                                                          |

`~/Develop`はSyncthingで同期しない。host間の作業の移動はr1hnのsession moveがgitで運ぶ。
vaultはSyncthingで同期し、homelabは置き換えたファイルを30日保持する。
`dot storage`は`~/Develop/.stversions`が10GiBを超えると警告する。

## 容量の確認とworktree

```bash
dot storage           # このhostの主な消費先
dot storage homelab   # SSH先で同じreport
dot worktrees         # 14日以上触っていない削除可能なlinked worktree
dot worktrees --days 30 --remove
```

`dot worktrees`はghq rootの`~/Develop`と`~/Workspaces`の両方からlinked worktreeを調べ、共通git dirで重複を除いて一覧する。
変更と未追跡ファイルがなく全commitがremoteにありbuild出力以外のignoredファイルもなくHEAD reflogが指定日数以上更新されていないものを表示する。
lockされたworktreeは除外する。
`--remove`は1件ずつ確認して`git worktree remove`を実行する。branchは削除しない。

Cargoの共有target directoryは使わない。掃除と使用状況の判定がproject隣の`target`を前提にしているため。

## 手動確認とログ

引数なしではdry-runになる。削除候補と予定する処理を記録する。
Nixは`--dry`で候補を表示しDockerは容量を表示する。

```bash
developer-cleanup
developer-cleanup --apply
developer-cleanup --monitor
developer-cleanup --inventory-only
launchctl print gui/$(id -u)/org.dotfiles.developer-cleanup
launchctl print gui/$(id -u)/org.dotfiles.developer-cleanup-monitor
systemctl --user list-timers developer-cleanup.timer   # homelab
journalctl --user -u developer-cleanup.service         # homelab
```

状態は所有者だけが読める`~/.local/state/developer-cleanup/`に保存する。

| ファイル                 | 内容                                                       |
| ------------------------ | ---------------------------------------------------------- |
| `cleanup.log`            | 実行ログ。2MBでrotateして3世代保持                         |
| `daily-summary.json`     | 最後の日次処理の空き容量・候補数・掃除数・skip理由・失敗数 |
| `monitor-summary.json`   | 最後の毎時監視結果                                         |
| `latest-summary.json`    | 最後に実行した処理の結果                                   |
| `repo-report.json`       | 最後の日次処理で確認したcloneとworktreeの状態              |
| `inventory-report.json`  | 最後に`--inventory-only`で再確認した既知cloneの状態        |
| `inventory-summary.json` | 最後の台帳更新結果                                         |
| `simulators.json`        | 未使用のsimulatorを最初に観測した時刻                      |
| `units.json`             | build単位の初回観測と最終読み取りの時刻                    |
| `merged.json`            | merged PRの確認結果。mergeなしは6時間で再確認              |
| `launchd-error.log`      | launchd側の起動エラー。macOSのみ                           |

候補数と掃除数はRust target・依存とframeworkの生成物・DerivedDataの合計件数。uv・pnpm・Cargo home・Nix・Dockerの実行結果はログに残す。
空き容量の前後差には同時に動く他processの増減も含まれる。
削除できない対象があっても他の対象を続ける。ツールの失敗があれば終了コード1になる。
容量不足が続く場合は1日1回までmacOS通知を要求する。実際の表示はOSの通知設定に依存する。Linuxでは通知しない。

## build負荷の記録

日次と毎時の各処理は開始時にbuild負荷を記録する。空き容量が十分で監視処理がすぐ終わる場合も記録する。
summaryの`build_load`にload average・稼働中のcargo数・rustc数を保存する。
並列buildの制限や共有cacheを導入した前後の比較に使う。
Cargoのtest binaryが2時間以上動き続けている場合は`STALE`としてログとsummaryに残す。
停止は行わない。hangの判断と停止は所有者かagentが行う。
取得に失敗しても掃除は続け失敗数には数えない。

## simulatorの停止

日次と毎時の各処理は起動中のsimulatorを確認しsummaryの`simulators`に起動数と停止数を残す。
`xcodebuild`や`simctl`などのprocessの引数にUDIDがあるsimulatorを使用中として扱う。UDIDの大文字小文字は区別しない。
simulator内のapp・`launchd_sim`・CoreSimulatorとsimulator runtimeの常駐processは使用中に数えない。
未使用の観測が2時間続いたsimulatorを`xcrun simctl shutdown`で停止する。端末とデータは削除しない。
未使用の開始時刻は`simulators.json`に保存し使用を観測すると消す。
Xcodeの画面・UDIDを指定しないsimulator向け`xcodebuild`・`simctl`の`booted`指定がある場合は判定できないため停止せず未使用時間も数え直す。
1台の停止に失敗しても他の端末の処理を続ける。Xcodeのない環境では確認しない。
確認は毎時の処理で行うため1時間未満の間隔で断続的に使う端末は未使用と判定される場合がある。
MobileAndonを含む名前の端末は停止しない。
Simulator.appで人が操作しているだけの端末は使用中として検出できない。

## 自動アーカイブと監査ログ・効果計測

`--archive-repos`が有効な日次実行では、以下の安全条件をすべて満たした未使用リポジトリ・workspaceのみ端末から削除(アーカイブ)する。

- `dirty`・未pushローカルコミット・`stash`・他worktree・`ignored_data`(`.env`等)・`no_origin`・稼働中プロセス・`.developer-cleanup-keep`・`MobileAndon`のいずれにも該当しないこと
- `r1hn`の実行中または直近7日以内のセッションが`cwd`として参照していないこと(`r1hn_session_active`)
- 生存中の`repos.json` workspaceからsymlink参照されているサブrepoでないこと(`workspace_referenced`)
- 保持日数(`dotfiles.developerCleanup.archiveRepos.retentionDays`: macOS 30日 / Linux 60日)を超過していること

削除ごとに`~/.local/state/developer-cleanup/archive-log.jsonl`と`~/Develop/developer-cleanup/archived.md`へ、削除日時・ホスト・理由(`idle_days`・空き容量等)・`origin_url`・HEAD・解放容量・復元コマンド(`ghq get ...`または`workspace clone ...`)を記録する。
アーカイブ後14日以内に同じリポジトリが再クローンされた場合は`reclone_churn`回帰警告として記録し、保持期間が短すぎないかを検知できる。

エコシステム全体の統合レポートは次のコマンドで取得できる。

```bash
developer-cleanup --report
```

## 個別適用と検証

他作業の未適用変更がある場合は固定済みflake入力で対象moduleだけのHome Manager構成を評価する。
Nix生成のコマンドと2つのplistを個別に登録し全体rebuildを避ける。
store rootはstate directoryの`deployment`で保持する。
次回の通常のHome Manager適用後にactivationがこの一時rootを取り除く。

```bash
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tests -p test_developer_cleanup.py -v
```

テストでは更新時刻と使用状況の再確認・MobileAndonの別名cloneとworktree・iOS保護・容量閾値・並行buildと失敗時の出力保護・Gitのignored dataとstash・Dockerの接続先隔離を確認する。
台帳は日時の分離・30日判定・観測中断・編集・cloneの消失と置換・認証情報除去・書き込み失敗時の履歴保持も確認する。
一時projectで実際のCargo cleanも検証しproject設定が別の共有出力を指す場合でも指定target以外を残すことを確認した。

現在のCargoは並行build中でもcleanを開始するためlock待ちによる保護には依存しない。
一時projectでclean直前に新しいCargo buildを開始し新しいbinaryが残ることを実証した。

build負荷はcargoとrustcの計数と長時間test binaryの判定および取得失敗時の継続を回帰testで確認する。
部分回収は繰り返し読まれた単位の検出・未読単位だけの削除・初回観測の保護・dry-run・build中のlockによる見送りと記録の保持・hardlinkの回収量・3日の保持・tagなしtargetの判定を回帰testで確認する。
実機で`cargo build`中に`.cargo-lock`を取得できないことを確認した。
simulatorは2時間の未使用判定・使用による再計測・dry-run・Xcode起動時とUDIDなし`xcodebuild`での停止見送り・MobileAndonの保護を回帰testで確認する。
容量不足時の3日保持と150GiB到達時の停止は回帰testで検証した。実環境を意図的に100GiB未満にする検証は行っていない。
