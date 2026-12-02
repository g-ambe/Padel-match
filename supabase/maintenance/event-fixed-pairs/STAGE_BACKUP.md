# S0 Stage専用バックアップ（未実行・検証候補）

対象は padel-hub-staging (zzjwpresqkefnyjyisgd)、Issue #262 / Draft PR #273。既存本番用 Python は変更しない。stage_backup.py は別プロセスの中だけで既存エンジンの対象refを固定し、Stage専用入力を内部変数に移す。本番用の環境変数が存在すれば停止する。Stageの74履歴・MD5 02059ebfb06f8133732dbacf26716d67 を取得と同一スナップショットで照合。差異を自動承認しない。接続先は東京regionのSession pooler 5432とStage username、またはStage direct hostのみ。DashboardのConnectとCA配布元/指紋（既存固定SHA）を実行前に照合し、不一致は停止する。

## 実行前の手動準備（別途承認）
GitHub Environment stage-backup を作成し、対象branch task-08-02/club-invitations だけのdeployment branch制限を設定。Environment secrets PADEL_STAGE_BACKUP_DB_URL と PADEL_STAGE_BACKUP_PASSPHRASE（32文字以上のランダム値・別保管）を安全な画面で登録。Productionの秘密値は流用しない。Environmentの利用/branch制限が利用できない場合はGitHub実行せずローカル方式にする。Repo/Actions費用とDraft Releaseの非公開保管を確認。実行前にHEAD・変更差分・環境・CA・復旧範囲・費用の承認を得る。

既存Actions「クラウドDBバックアップ・隔離復元」から対象branchを選び、stage_confirm に padel-hub-staging を指定。main/空欄は従来の本番用動作なので絶対に選ばない。UIがbranchの入力を表示しない場合は gh workflow run cloud-db-backup.yml --ref task-08-02/club-invitations -f stage_confirm=padel-hub-staging の可否を確認し、失敗なら起動せず停止。mainへマージして起動可能にする必要はない。Stage専用の秘密情報なし合成試験・保管試験 job と Stage backup/restore job だけが走ることを確認。合成試験または実API保管試験が失敗した場合は Stage backup job は実行されない。実行中に不明なエラーが出たら再実行せず調査。

## 検証と保全
backup jobで暗号化アーカイブのみ stage-db-backup-* のDraft Releaseへ保管。別jobでrelease/tag/ref/外部SHA/内部SHAを照合し、既存エンジンのnetworkなしPG17へ復元、行/値/権限/定義/role/FKを照合する。restoreは毎回ランダムな専用コンテナ名を使用し、終了時に同名projectのコンテナ/volume/networkのみ清掃、平文を消去。GitHubへ平文や秘密情報を送らない。認証行は暗号化対象の一部でありIssue/ログに公開しない。Vault、外部R2/Storage実体、平台設定など既存エンジン除外項目は保全対象外。DB復元確認はクラウド環境の完全復旧保証ではない。

ローカル代替: 使い捨てLinux/WSL、Docker、GPG、Python 3.12+、既存エンジンの固定CLIを用意。repo外の新規権限限定一時ディレクトリにRUNNER_TEMP・PADEL_BACKUP_WORKDIR、PADEL_BACKUP_CA_FILE、SUPABASE_BINを設定。Stage用URLと暗号鍵をシェル履歴に残さず設定し readiness / prepare-ca / install-cli / create を実行（準備コマンドには秘密を渡さない）。backup.tar.gpg と record.json を別の新規権限限定repo外ディレクトリにコピーし、独立した使い捨て環境で暗号鍵だけを設定して restore。verify-fullを緩めない。復元作業ディレクトリは所有者限定（0700）、通常ファイルの archive と record の2個だけを入れる。復元後 verification.json と record.json のref・SHA・true判定を確認し、暗号化保管・復元証跡のみを記録。古い平文が残る失敗時は安全に削除する。実行は別承認後のみ。

## 状態
実装候補。実Stage接続・バックアップ・実復元・Secrets設定・Actions起動は未実施。合成ガード試験と実Docker復元試験を区別する。既存本番用処理・本番用Secrets・招待SQL・アプリは不変。正式Stage適用は同一バックアップ復元成功後に別途判断。

## 合成CI（実Secrets登録前）
PR #273の更新時は `stage_isolated_checks` のみ起動する。既存probe・backupの単体試験、Stage guard、実PG17の架空データからStage adapter→同一snapshot→CLI/pg_dump→GPG→別のnetworkなしPG17復元→厳密照合・清掃を確認。接続/TLSは合成source用に差し替え、本番/Stageへの通信なし。加えて実Supabase CLIによる隔離DB起動・外向き通信遮断・清掃を別試験する。PR用jobにSecrets/Environment/書込権限なし。実クラウドの復元結果とは区別する。コンテナ削除は `docker rm -f -v` で匿名volumeも削除し、専用project名に紐づく残留を検査する。検証失敗時にはDraft Releaseを未完了と記録し、成功扱いしない。

## CLI v3.0.0識別子制約
初回CIの `isolated_network_inventory_failed` に対応。固定CLI v3.0.0の `apps/cli/src/shared/config/project-id.ts` は `MAX_PROJECT_ID_LENGTH = 40`、`docker-ids.ts` はsanitize後のproject IDをコンテナ名に使用する。Stageの従来59文字のIDを `padel_stage_` + 24 hex（合計36文字）へ変更し、ローカル起動時に `SUPABASE_PROJECT_ID` とconfigのIDを一致させる。実験的stack modeは拒否。既存本番エンジンは不変。ネットワーク遮断確認は維持する。初回CIでは本番既存11+11、Stage guard7件、合成PG roundtripはPASS、実CLI起動後のinspectのみFAIL。修正後CIの成功が必要。

## 独立レビュー指摘：Draft Releaseの保管権限
GitHub公式のRelease API仕様では、default branchとWorkflow差分があるcommitをtarget_commitishに指定するにはWorkflows writeが必要。標準GITHUB_TOKENには付与できない。Stage専用Releaseのtarget_commitishをmainに固定し、実行したPR commit SHAをbackup_source_shaとして別途記録・download/mark時に照合する。mainへのマージ、新規PAT、権限拡大は不要。本番ジョブは変更しない。

実データ取得前に、対象branchで `stage_confirm=padel-hub-staging-storage-probe` を明示して手動起動する。GUIに入力欄がなければ `gh workflow run cloud-db-backup.yml --ref task-08-02/club-invitations -f stage_confirm=padel-hub-staging-storage-probe` を使用。失敗したら停止し、main/空入力で代替しない。Stage用Secrets・Environmentなし、同じcontents:writeの標準GITHUB_TOKENのみ。架空の非機密ファイルを `stage-storage-probe-*` のDraftに作成・upload・再取得・SHA/値/実行SHA/タグ照合・更新・対象Draftだけ削除。失敗時に残ったダミーDraftは公開せず個別確認する。実バックアップや復元成功の証跡にしない。実Stage実行でも同じ保管試験を先行必須化。保管試験はPR自動CIでは起動しない。公開repoのDraftはpush権限者のみ閲覧可だが誤公開リスクがあるため強い別保管鍵を維持。実API保管試験成功まで実DB接続NO-GO。

## 実API試験で観測したDraftタグの扱い
run 46545228994 の実保管試験は Release ID 464113375 に架空ファイルをuploaded状態で保管し、本文も「保管試験：成功（架空ファイルのみ）」へ更新済みだったが、API上のtag_nameが `untagged-144002de24d8a4e5741c` に変わったため厳密なタグ一致で停止。旧ダミーDraftは残存、実DBデータなし。GitHub内部の未公開Draft識別子（untagged-＋20桁hex）と論理タグを分離する。backup_tagをrecordに記録し、Stage ref・synthetic flag・source SHA・run・title・draft・main target・release ID・asset ID・SHAを引き続き照合し、無関係なタグ/公開状態を拒否。PATCHで内部タグが変化しても論理識別が一致する場合のみ継続。公開やGit tag作成で回避しない。旧形式のダミーDraftは自動削除対象に含めず個別確認。API各工程の固定名とStage guardコードのみログ出力する。実データ・秘密値のログ出力なし。修正後の合成CIと新規手動ダミー試験成功まで実backup禁止。
