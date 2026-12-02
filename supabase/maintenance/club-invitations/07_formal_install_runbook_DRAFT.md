# TASK-08-02 正式SQL準備・導入手順案（未承認・未適用）
2026-11-27。正本: Issue #262 承認 comment 7206101373、ローカル完了 7209012918、移行方針 7209405484、PR #273 final-three 7209015443。基準main 5fd308eea4f7d673c2a3e170c934876634154d94、検証HEAD 0c648aec3c6ea27de1f7902a224637855cbaba29、rev06 blob 24f56469c245d0cc81b94a5aea48ed123fe75727、SHA256 1c039a661628d229b25d1bd123946dda246233585e3e3901fc7614202429c7b6。ユーザーは今回、本番の定義・権限・migration履歴のREAD ONLY調査のみ明示承認。正式Stage接続、利用者データ・秘密情報の取得、DDL/DML、実メール、設定、merge/deployは禁止。

## 読み取り専用調査（実測）
- production padel-hub の project metadata確認後、BEGIN READ ONLY / ROLLBACK、transaction_read_only=on、postgres、PostgreSQL 17.6 / UTC。対象catalogのみ。アプリ行・auth.users行・vault行・実メール・鍵値・cron command/履歴は未取得。
- 招待private schemaなし、公開RPC14名の衝突0。pgcrypto 1.3 (extensions)、Vault 0.3.1 (vault)、必須暗号関数の署名とVault viewの存在を確認。pg_cronは未導入（available 1.6.4、cron.jobなし、cron.timezone=GMT）。ジョブや拡張を勝手に追加しない。
- 既存主要関数のprosrc MD5は11/25記録 #7157876457 と一致: add_provisional_club_member ba08764f1bb8585aaeaed99695152b17 / find_profile_link_account ceb3d9240d46ee826a47b11a984525ac / request_player_profile_link f2efe0624a7e2cc8122926293fcf884c / named 5442ad6dad509a92e50b2284bf51cba1 / legacy 23255ecc8bf2d2779b3c8895c4fa1829 / check_reference_schema 6307c9011e62f717db387a165fca21dd。private依存はpostgres owner、anon/authenticated/service_role EXECUTEなし、空search_path、公開依存はanon不可/authenticated可（既存service_role可は変更しない）。named public choice列あり。player_profilesへのFKは17件、既知の所属・通常・team4枠・join2・公式2・link2・merge2・private/media3。新FKは追加しない。既存guard関数を本番で実行していない（定義指紋のみ）。
- ランキング関連events/event_participants/matches/match_players/match_resultsは全てRLS on、authenticated SELECTあり、anon SELECTなし。team/official関連も同様。ローカルの追加GRANTは正式案に含めない。player_profilesのanon SELECTは既存権限でありRLSと併せて既存挙動を維持。実ユーザー/RLS/HTTPの動作を本番で試験したわけではない。
- Vault schema USAGEとdecrypted_secrets SELECTはanon/authenticated不可、service_roleは双方あり。既存設定であって今回追加ではない。Data APIがvaultを公開していないこと・service keyのWorker限定利用を、実運用前に設定メタデータで別途確認。既存Vault ACLは勝手に変更しない。実鍵の存在/値は未確認。
- 本番migration履歴は0047～0053と日時版（30件）、task08_prod_phase2_atomic=20261124044002 / group_member_public_choice=20261125032915確認。番号の欠落だけから未適用と判断しない。手動適用履歴があるため全migration再実行・db push/reset/repair禁止。
- 06_catalog_readonly.sql の同一定義クエリを本番READ ONLYで2回実行し、一致: 56件（26 relations、29 functions、1 FK集合）、missing=0、fingerprint cb7dd9058615a43fe0efa1f2378254fb。列/型/default/constraint/index/RLS/policy/trigger・trigger関数/ACL、対象関数定義と実行権限、FK集合を含む。ハッシュ以外の定義値は出力しない。これは対象オブジェクトの時点指紋であり、すべての間接依存・権限継承・Data API設定や本番機能試験の保証ではない。

## ファイルの使い分け
- 04_integrated_review_candidate.sql: 検証済みrev06の原本（ROLLBACK、送信OFF）、そのまま保存。
- 05_formal_install_CANDIDATE.sql: 正式適用候補。原本のinvite_preflightから最後のpostflightまで文字列同一、隔離専用ガードを正式用の別承認・postgres/PG17/履歴/56件指紋ガードに変更、最終COMMIT。送信OFFのhard CHECK、内部/公開RPC、既存統合guard、既存ロックを維持。既存テーブルへの追加は登録済み招待用triggerのみ、既存の `find_profile_link_account` のみ一意性確認のため同じ引数・戻り値・owner・ACLで置換し、その他の既存関数やACL、製品データ、鍵、cronは変更しない。migrationディレクトリ外の候補で自動適用しない。opt-inは誤実行防止であり承認や環境認証そのものではない。
- 06_catalog_readonly.sql: 定義指紋の再照合専用。現行本番の指紋はStage・隔離DBに流用しない。別環境は同一計算式で環境ごとにレビューした期待値/履歴を使う。権限OIDや定義表現差、バージョン変化による保守的な停止を許容し、無条件に期待値を更新しない。

## 独立レビューと最小限の再検証（次のゲート）
1. 最新main/PR/AGENTS、承認済みrev06、対象指紋と候補差分を確認。正式SQLの構文・PL/pgSQL、gateで例外時rollback、search_path復元、ACL、hard OFF、既存guardを確認。指紋照合の間接依存や環境識別の限界を明示。DDL並行変更を止める運用条件を定義。
2. 既存isolated-http/run.pyを利用し、使い捨て合成DBの指紋と履歴だけを明示的に差し替えた試験コピーで正式案を実行。実本番指紋をローカルへ強制しない。opt-in欠落/指紋差異/履歴差異でDDLなし、正常でCOMMIT、新規6表/30内部関数/14公開RPC・権限・hard OFF、重複適用拒否、既存通常連携/スコア/ランキング代表1件を確認。試験に不要な実鍵やデータなし。原本の隔離検証のPASSを使い、差分に必要な再試験のみ。正式SQL本体をホストDBで実行しない。
3. 正式migration番号/履歴登録方法は独立レビュー後にCLIの対応コマンド・既存手動release方針に沿って確定。まだ migration ファイルを作成しない。正式SQL案の確定と適用承認は別。

## 適用順序案（すべて後続承認が必要）
- リリース対象SHA固定、既存Workerバージョン記録、DB定義/履歴/バックアップの復元可能性確認。バックアップには利用者データが含まれるため今回は取得せず別途明示承認・暗号化・保管/復元訓練。既存cloud_backup.py/H61手順の必要な部分だけを再利用。リリース中の並行DDL禁止、ロック競合は事前調整、失敗時自動再適用しない。
- 正式Stageの別承認後に環境別catalog確認・送信OFF DDL→旧アプリの加入/連携/スコア回帰→新Worker/アプリ結合試験。新旧DB/APIの非互換を生じさせないようDB先行。Workerコード未実装につきIP信頼境界、匿名制限、秘密のログ/URL/HTTP境界、score入力保持/再試行は別検証。
- 本番は別の明示承認後、同じ手順でcatalog再取得→対象SHAと指紋一致/backup確認→atomic DDL（送信OFF）→DB/既存アプリ検証→新Worker/アプリ配信・検証。DBのみ適用時は新機能に依存しない旧アプリを維持。送信OFFはメール予約のhard gateであり全公開RPCの無効化ではない。専用Vault鍵が存在すると登録済み経路は利用可能になり得るため、鍵設置は別の明示承認・アプリ/アクセス制御の準備後とする。鍵名の存在確認も別承認の範囲で行い値は出力しない。
- 専用Vault HMAC/暗号鍵は承認済み32byte独立・自動rotationなし。既存Vault/Worker keyは変更しない。WorkerのIP digest専用secretは別。実鍵値はログ/Issue/commitに残さない。pg_cronの有効化は別承認・影響確認・schedulerの時刻/実行role/名前の衝突チェック。ジョブは毎日03:00 JST（UTCなら0 18 * * *）、owner-only cleanup、既存ジョブを上書きしない、失敗監視。公式: https://supabase.com/docs/guides/cron/quickstart (同名ジョブ作成は上書き), https://supabase.com/docs/guides/database/vault 。設定後は確認のみ。今回実行しない。
- 送信ONはhard CHECKを扱う明示的な別SQLと、Worker/API/鍵/cron/Stage検証完了、実メール送信許可を条件とする。ONのSQLを今回作成・実行しない。

## 停止・復旧
- preflight不一致、対象外FK、RLS/ACL差、DDL error/lock timeout、対象外既存定義差、score/戦績/権限/通知異常、backup不成立はSTOP。COMMIT前エラーはtransaction rollbackを確認（再試行前に原因評価）。COMMIT後は自動rollbackとは扱わない。
- 異常時は別途承認された手順で、まず所有者専用ゲートをOFFにし確定を確認する。claim済み配送・予約・結果不明を確認し、SMTP送信中の途中取消は保証しない。次に必要なら旧Workerへ切り戻し、直接RPCと招待由来の連携承認が停止し、通常連携・戦績・監査が維持されることを確認する。原因調査後、別途承認と安全確認を経て再開する。停止・保留で既存招待の期限を延長しない。DBオブジェクト・稼働中の招待・統合・監査を一括削除しない。全DB復元は後続更新を失い得る最後の手段であり、無損失を保証しない。
- 本番適用・正式Stage・実メール・Vault/cron設定・マージ/デプロイは未承認。PR Draft、Project #2未同期。ChatGPTの今回の実行は本番metadata READ ONLYおよびGitHubへの候補保存のみ。正式SQL候補の実行・構文解析・独立レビューはまだ行っていない。Changelog markdownの取得はcontent-typeエラー、Cron/Vault公式ページは確認済み。


## 2026-11-27 独立レビュー受領・履歴管理案（最新、従前の未決部分を具体化）
PR #7209635919 / Issue #7209633037、証跡HEAD a0f4e6d58425491723fcdc062565ef2e17f819f4。05/06不変、隔離差分試験は限定PASS。正式Migration確定NO-GO、アプリ実装はレビュー済み契約前提の条件付きGO（実装開始の承認や配信承認と混同しない）。
- 承認済み本番READ ONLY範囲で再照合。56対象 cb7dd9058615a43fe0efa1f2378254fb、missing0、30履歴のversion/name MD5 ba15316b20f48b2d35774dcbbcfa521d、一致。schema_migrations: version text PK、statements text[]、name text、created_by/idempotency_key/rollbackはnullable、idempotency_key UNIQUE。過去statements本文や利用者行/秘密値未取得。現行save_friendly_match_score(uuid,uuid,bigint,jsonb,jsonb,integer,integer,uuid) のprosrcは0041の実ファイルと完全一致 (4b5c3e60a1c8772541c5fb285c0a324b)、postgres owner、authenticated可/anon不可。関連11関数の定義hashも取得、friendly_match_operations/lineup_stateの存在とmatch_results UNIQUE確認。実機能実行はしていない。
- 過去H61 178_h61_release_package.py / 180_h61_production_release_runbook.md と同じ管理された手動リリース方式を推奨。番号は次回Codexの無料ローカル環境で Supabase CLI の version/helpを確認し、使い捨て未link workspace内の migration new task08_club_invitations で発番（既存番号を推測しない）。main/既存branch/open PR/承認済み対象履歴との衝突を確認し、最新履歴より後の日時版を固定。CLIで生成した空ファイルを本番へpushしない。正式SQLはmaintenance配下、既存履歴のrepair/過去migration再適用なし。
- 08_release_package_DRAFT.py はオフラインで05の検証済みSHA256を固定、正式guard後にhistory表をSHARE ROW EXCLUSIVEでlock、全30件version/name一致・現行score依存11定義hashを確認してDDLを実行、postflight後に新1行をINSERT（version/name/実行SQL segments、自己登録文と外側BEGIN/COMMITを除く）、score定義と31件履歴を確認し同一COMMIT。失敗時はDDLと新履歴双方がrollbackする設計。生成器は未実行/独立未レビュー。実DBを識別するものではなく、並行DDL停止・対象接続検証・実バックアップは別ゲート。version/name完全一致は過去statements内容の検査ではない。ユーザー承認なしに歴史的ACL・関数を変更しない。
- 最終追加試験はこの履歴登録差分と現行score経路のみ。Codexは既存isolated-http runnerを使用、0040–0043（依存と20261125010835を確認）を適切な順で隔離baselineへ追加し、現行score関数/権限/依存が実本番の確認済み定義に対応することを明記。既存RLSを緩めず実JWT/PostgRESTで保存→値/完了/operationsの確認・同じ操作ID再試行・別グループの連携との両方向競合/失敗時rollbackと再試行を代表1件。実scoreのbody一致が成立しない場合はBLOCKED/差分報告、旧直接更新を代用しない。隔離専用期待値・履歴は明示コピーでのみ変更。全履歴差・新version衝突/登録失敗・登録後postflight強制失敗でDDL/新履歴とも残らず、正常で30→31（ローカルはそのbaseline+1）・記録内容・既存30不変・再適用拒否。05原本・製品SQL/アプリは無変更。過去PASSは再試験不要。番号と生成結果を既存PRへ保存して独立レビュー、正式Migration確定の可否を報告。Stage/本番/実メール/実鍵/cron/merge/deploy禁止。新規不具合以外で試験範囲拡大しない。

## 2026-11-27 形式検証の候補変更

上記の過去SHA・PASSは当時の候補を示す。招待メール形式の修正後の正本・派生SHAは `README.md` の「招待メールの対応形式」を参照する。候補SQLの変更を伴うため、適用前に新ハッシュで隔離検証・独立レビューと既存の安全ゲートを再確認する。配送・匿名再送はOFFのままとし、実環境へ適用しない。

## 2026-11-30 原文検証の候補更新

招待入力の小文字化前検証を追加。最新SHA・過去ticketの来歴を判別できない制約・隔離検証結果はREADMEの「非ASCII正規化前の原文検証」を参照。旧SHAや旧実環境の検証結果を新候補の証明に使わない。切替時は配送OFF、旧ticketの期限と未確定送信の確認、独立レビューおよび別途の実環境承認を要する。

## 招待機能の停止ゲート案（作業途中・未承認）

新しい `operations_enabled` は配送スイッチと独立し、初期値はOFF。解除・再開は所有者専用の `club_invite_private.set_operations_enabled(boolean)` に限定し、共通直列化ロック取得後に切り替える。招待経由の本人連携のみ停止し、通常連携は停止しない。進行中の外部配送は停止操作で取り消せないため、すでにclaim済みの試行の確定を許し、状態を確認する。配送OFFの既存制約は維持する。停止・復旧の実施は別工程の明示承認・独立レビュー・実環境照合が必要で、今回実行しない。競合試験とロック前認可・期限処理の修正は未完了。

## 2026-11-30 共有ロック・配送先の候補更新

上記の過去記録は当時の成果である。対象確認後の直列化・対象限定期限処理、招待専用停止ゲート、配送先表記保持の最新SHAと検証範囲はREADME末尾を参照。初期状態は招待機能OFFかつ配送OFF。停止時には新規claimを拒否し、既にclaim済みの配送については結果確定を許可する。外部SMTPへの送信が既に始まっていれば停止要求は取り消しを保証しない。再開前に未確定試行・予約期限・送信設定・専用鍵の状態を承認済み手順で確認し、通常連携の回帰を確認する。未適用のため実行手順は今後の独立レビューおよび別途承認が必要。


## 登録済み検索の互換性・復旧上の注意（候補）

旧 `find_profile_link_account(uuid,text)` は既存の呼出し・戻り値・owner・ACL・検索上限を維持し、同一正規化メールの複数一致・未確認・停止中・プロフィール欠落を候補なしとする。新しい招待側は候補名と既存の短い識別表示を示し、明示操作後に本人同意付き申請を作る。招待DBが利用できない場合は旧検索画面を残す。候補SQLは改善済み旧検索を招待private schemaに依存しない定義とする。通常運用ではDBゲートOFF→配送・予約状態確認→必要なら旧Workerへ切替→通常検索・連携・監査確認の順とし、private schema削除は行わない。危険な旧LIMIT 1へ戻さない。既存データの一括変更はしない。

メールのローカル部を大文字小文字で区別するサーバーでは、小文字化によるアカウント識別が別メールボックスを同一視し得る。候補確認と本人承認は緩和策であり本人のメールボックス同一性を技術的に証明しない。Issue #262 comment 7270527905のユーザー承認済み残存リスクとして記録する。


## 障害時の依存関係（第2回独立レビュー対応候補）

更新済み `public.find_profile_link_account(uuid,text)` 自体は `club_invite_private` に依存せず、正規化完全一致・一意性・確認済み／利用可能／profiles存在、既存の検索制限、signature・owner・ACL・空search_pathを維持する。この方式により、旧検索を復旧するために招待private schemaを残すことは必要条件ではない。ただし招待機能全体ではprivate schemaに依存する。public招待RPC、`club_invite_guard_registered_merge` triggerとそのguard関数、登録済み連携の `lookup_tickets.result_link_id` marker、`invitations`・`send_attempts`・各制限tableとcleanup/監査が残る。未処理招待やmarker、統合・監査履歴がある場合は停止を維持し、それらを消さない。

通常の復旧は前記のDBゲートOFF→claim済み配送・予約確認（外部SMTPの途中取消は保証されない）→必要に応じ旧Worker切戻し→通常検索・連携・戦績・監査の確認→原因調査・別途承認後に再開。期限は延長しない。`DROP SCHEMA ... CASCADE`、旧LIMIT 1への復元、履歴repair、一括削除は行わない。実環境での復旧SQL実行は別承認が必要。
