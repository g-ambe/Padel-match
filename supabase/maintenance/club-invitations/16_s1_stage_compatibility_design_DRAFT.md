# TASK-08-02 / S1 Stage試合・スコア・編成互換設計（DRAFT）
2026-12-01 JST。Issue #262 / Draft PR #273。S0完了証跡 [Issue](https://github.com/g-ambe/Padel-match/issues/262#issuecomment-7299262744)、[Actions](https://github.com/g-ambe/Padel-match/actions/runs/46564234565)。**設計候補・READ ONLY検証のみ。Stage正式適用・本番操作・マージ・デプロイ禁止。**

## 1. 正本と固定入力
調査開始HEAD `7d594000c933256003aa8577016fc2dc6b39638d`、main `5fd308eea4f7d673c2a3e170c934876634154d94`、AGENTS.md。group-foundation 104/106/107/108/109/110/111/112、既存S0/S1〜S5承認コメントを参照。原本は変更しない。以下はGit blob SHA（SHA256ではない）。候補生成時に原本内容のSHA256も固定する。
| 原本 supabase/migrations/ | blob |
|---|---|
| 0040_event_fixed_pairs.sql | d2a000469bfe25f10a97f1f4e3bfa3c8e3c431e0 |
| 0041_atomic_round_lineups.sql | c19e4cca34a5174460b64ef225d8ef487155f518 |
| 0042_round_lineup_safety.sql | 378123d232097a50e617cc521e972880cdeabfb6 |
| 0043_match_results_one_per_match.sql | 647d91ef9d0baf6acf230540acef3aa0a60768d6 |
| 20261125010835_nonfixed_round_lineup_protection.sql | 0cc616b5cd5a6221524255ac67e071bd787d76e5 |

## 2. 実Stageの再確認
Stage ref zzjwpresqkefnyjyisgd のみ。106原本をREAD ONLY再実行し、基底6/RLS6、ALL 0、指定旧名policy0、旧guard0、結果重複0、固定/lineup schema・5表不在。106のexternal_backup_restoration_verified=falseは固定リテラルでありS0実証跡は別管理。新規15_s1_stage_preflight_readonly.sqlの実行結果：
- read_only=on、履歴74件、hash 02059ebfb06f8133732dbacf26716d67。
- 既存policy15、trigger6、S1対象schema0、table0、旧名policy0、旧guard0、結果重複0。
- 対象52オブジェクト、集約fingerprint c20c7fdd46a91100b6e8d13ccc033cc6（同一Stage・同じSQL/検索パスで比較）。ロールOIDを含むので、隔離環境への復元前後はロール名で正規化した別照合を使う。このハッシュだけで全DBの安全性は証明しない。
- eventsの既存UPDATEは security_minimal_events_update AS PERMISSIVE TO authenticated、USING/WITH CHECK security_private.can_operate_event(id,false) のみ。旧6トリガー: events security_minimal_event、event_participants profile_link_participant_reference/security_minimal_parentage、match_results security_minimal_complete/security_minimal_normalize/security_minimal_parentage。全有効O。保存済み定義・列ACLを保持。
- Stageの can_operate_event(p_event,p_active) は非削除、必要時active、teamはsuper_user/creator/main_admin/sub_admin、それ以外はevent_role IS NOT NULL。0040/0041の新設SECURITY DEFINERのcan_operateは別の所属/本人判定。新規RPC・新規テーブルRLSがStage既存認可を広げないことを必ず検証する。旧ACLだけ保存しても不十分。

## 3. 実行候補の組立方針（まだDDL候補未作成）
1. 15の前提に加え、全対象RPC署名/型/インデックス/制約/schemaの衝突、権限継承、実効ACL・private schema公開範囲、Stage role、現行Data API設定、依存関数、既存件数/値ハッシュを照合。S0取得後の書込有無も確認し、移行直前に最新の復元可能な暗号化バックアップを確保する（履歴変更後に旧S0固定ハッシュを無断更新しない）。
2. H25の互換案を再現候補とする。4つのSECURITY INVOKER関数 events_identity_private.guard_event_identity / events_operation_private.guard_member_fields / participants_identity_private.guard_identity / match_identity_private.guard_identity と7トリガー（events2/participants1/rounds1/matches1/players1/results1）。原本の正確な関数/トリガー定義・依存関数は別途取得・固定する。名前だけの空ガード禁止。private schemaの公開禁止。既存Stage6トリガーは削除・無効化しない。旧名policy rls10_events_update_members は AS RESTRICTIVE TO authenticated、既存Stage predicateと同一のUSING/WITH CHECK。OR型PERMISSIVE追加禁止。過去の8/8は限定ROLLBACK試験のみ。
3. 全体を1トランザクション、lock_timeout 5s、原本の各statement_timeoutを尊重。対象6表を決められた順でロックしロック後に前提再検査。原本0040→0041→0042→0043→20261125010835を順番固定し外側BEGIN/COMMITだけ除去。0040内部のRLS/ACL/トリガー差分ガードを保持。0042 editing_enabled=false、0043 重複0、20261125010835のprosrc MD5 010f705b9679387987c4cf8de06a7074 / 08dc4dc64dc91cbc4bd043690bfc603c を実測一致させる。NOTIFYはcommitまで配信されない。違いがあれば停止し原本ガードを緩和しない。
4. 新設RPCと新設表の実効認可をStage既存のevent_role/can_operate_eventと正負例で比較。fixed_pair/lineupのcan_operateがStage認可より広い場合は、両方の条件を満たす最小Stage専用追加制限を別候補として設計・検証。active要否は各RPC契約（読取/生成/得点/終了/削除）別に決め、全RPC一律active条件は推測で追加しない。SECURITY DEFINERのcurrent_userで旧トリガーがスキップされる経路も検査。既存の匿名/認証済み基底表GRANTを広げない。正規操作が失敗するなら必要最小RPC/列契約を別レビューする。
5. 既存履歴74件のversion/nameを保持。候補の正式Stage migration識別子、衝突検査、記録方法は隔離試験・独立レビューで確定。履歴repair/旧versionの偽装/無条件db push/reset禁止。原本や本番migration履歴を機械コピーしない。候補SQLはmaintenance配下、正式migration登録は別承認。二重適用はfail closed。

## 4. 隔離試験と受入
S0の同一暗号化Draft archiveを再取得し、SHA・Stage ref・PG17・source SHAを照合。既存隔離復元エンジンのネットワーク遮断/スコープ付きcleanupを再利用。秘密鍵・平文・実データはログ/成果物/公開repoに出さない。試験用Auth/グループ/試合は隔離環境内で合成、外部SMTP/cron/実Stage/本番通信なし。次の項目を独立に記録：
- 元の既存表の行数・全値・定義/RLS/ACL/旧trigger、履歴、プロフィール紐付け・公式戦績・共有状態が不変。新規5表・必要RPC・7ガードと新規制約、追加の新規表権限のみ許可。既存score系11定義は取得・固定して維持。
- 正規メンバー/管理者/作成者/グループなし本人/ゲスト、部外者/退会済/非本人/匿名/別開催・別グループ、権限境界・新RPC全入口、ID/親参照改ざん、直接書込拒否、固定ペア履歴・休み・途中参加、通常/チーム対決/混合/公式、得点・GP/同点、重複スコア、入替・削除/番号詰め、得点済みカード保護、古い履歴拒否、操作ID再送・競合/古い期待値。既存仕様を変更せず、実HEADの消費者を追跡しSQL role試験と実Auth/HTTP/browser試験を区別する。
- editing_enabled=falseの本導入状態で回帰、隔離内だけONの編成正負例を別実施。StageでのONは別承認。強制エラー時の原子rollback、lock timeout、再適用拒否と無変更の確認。実StageでのDDL rollback試験も別承認（DDLなのでREAD ONLYではない）。
- 独立レビューが全項目を確認し、候補hash・Stage専用接続・履歴・停止手順・旧Worker互換と復旧手順を固定してからStage適用を別途承認。commit後は安易なDROPで戻さず書込停止/証跡保全/復旧計画へ。S2以降、招待SQL、delivery、prodは対象外。

## 5. 現状
PASS: 実Stage READ ONLY 106、新規15の実行、S0復元証跡。
未実施: 互換4関数/7トリガー原本の確定、全依存衝突/RPC契約調査、実行可能DDL候補、隔離S1試験、独立レビュー、実Auth/HTTP、Stage確定適用。現時点は**S1設計着手・実適用NO-GO**。アプリ変更なしのためTS/Cloudflare buildは今回のREAD ONLY/Markdownのみの変更に対して未実行。公開repo Draft誤公開リスク、S0対象外Vault/Storage実体/R2/platform設定の制約を引き継ぐ。Project #2未同期。
