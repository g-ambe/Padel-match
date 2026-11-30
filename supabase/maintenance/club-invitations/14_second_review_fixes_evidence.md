# TASK-08-02 第2回独立差分レビュー残件・実装者による差分検証

Issue #262 comment 7271172547、Draft PR #273、開始HEAD `f34ae5c0f0b7ec4fa241f5f9d9e93707295107dd`。3件のみ対応した。これは実装者の検証であり、独立差分再レビューやStage／本番の承認ではない。

## 修正

1. 初回予約はticketの対象・認可・宛先原文digestに加え、未消費・有効期限内・操作ID未使用、または既存試行の操作ID・request fingerprint・actor fingerprintが完全一致する再試行だけを、共有直列化ロック前とロック後／対象期限処理前に検査する。行ロック下の既存CAS・送信枠検査を維持。正当に受け付けた同一予約はticket期限後も再試行できる。
2. お知らせはアカウント単位で子画面を再マウントし、確認済みの本人IDとtokenに固定した取得結果だけを描画する。Auth変更時には進行中の旧要求・旧エラー・招待・通常通知・未読件数を無効化。連携申請とオーナー引継ぎの子パネルも本人確認後に表示。通常通知の既読更新は確認済みtokenと対象IDで限定する。
3. `find_profile_link_account(uuid,text)` の改善済み定義を招待private schemaに依存しないよう整理。正規化完全一致・一意性・確認済み／利用可能／profiles存在、検索制限、signature・owner・ACL・空search_pathを維持。RunbookにDB停止→配送状態確認→必要なら旧Worker切戻し→通常連携・戦績・監査確認の順を記載。未処理招待、registered-link marker、trigger、監査履歴等の依存関係を残し、`DROP SCHEMA ... CASCADE`、旧LIMIT 1復元、履歴repairや一括削除を通常復旧としない。

## 差分試験

- 架空GoTrue/PostgRESTと使い捨てPostgreSQLで共有ロックを他セッションが保持中、期限切れ未消費・消費済み別操作・request／actor fingerprint不一致・操作ID衝突・旧NULL digestを非待機で拒否し、予約・ticket消費数を増やさないことを確認。ticket期限を越えた正当な完全一致replayは同じ結果を返し、待機中の期限切れとDB停止は再検証される。同時予約・検索／送信枠の関連試験もPASS。
- 本人確認済み架空tokenとローカルブラウザでA→B、A→ログアウト、A→B→Aの遅延B応答、旧エラー、通常通知・未読件数・招待・連携申請の非混入を確認。375px／1280pxで既読処理後も保留招待を再開できることを確認。
- 隔離formal試験で旧RPCのsignature・SECURITY DEFINER・空search_path・owner・ACLと招待private非依存を確認。架空DB内で招待schemaを一時改名したrollback専用transactionでも旧検索が動作し、DBゲートOFFで通常検索・通常連携・架空戦績を確認。既存依存triggerは削除していない。04/05の共通本文一致、08から09のバイト一致、postflight、履歴不一致・重複・途中失敗の原子rollbackと正常commitを確認。
- TypeScript・関連Nodeテスト・Next standalone＋OpenNext build PASS。型チェックをNext buildと同時開始した最初の実行は `.next/types` の再生成競合で失敗し、build終了後の単独再実行はPASS。実メール・本番／正式Stage・実鍵・cronには接続していない。隔離DBは本番と同一ではない。

SHA256: 04 `aa4ba342c8cec280c2bd6ab1c5aade0e2533b53fa57d380f0b43e1541d7e0aa6`; 05 `f3f8044e12f1dbefc9f7fcdb5bf525e30b1bcfa0866eba99aa18d1af1fe9e1f9`; 09 `8b43aa0e9d863433fac7b22f0e840a0d41bec590bc26a42a1d101b807388f7ff`。

配送直前のAuth登録競合は今回の対象外であり、配送ON前に別途設計・検証・ユーザー判断が必要。SMTP中のDBロック維持は行わない。独立差分再レビュー・実環境カタログ照合・別途承認は未実施。Draft、DBゲート初期OFF、配送／匿名再送OFFを維持。
