"""S1: replay exactly the verified S0 archive into a new offline disposable DB.
No live DB URL, no release writes, no arbitrary SQL, no commit path.
"""
import hashlib
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile

import cloud_backup as b
import stage_backup as s

RELEASE = 464221153
ASSET = 815512216
SOURCE = "7d594000c933256003aa8577016fc2dc6b39638d"
DIGEST = "574aa89dcd8af9c8a5aad716fe4e5f39cacb7ee44c41148c1cb853cc9291d9f0"
TAG = "stage-db-backup-46564234565-1"
SIZE = 411088
TABLES = 73
CANDIDATE = Path(__file__).resolve().parent.parent / "club-invitations" / "18_s1_isolated_rollback_CANDIDATE.sql"
CANDIDATE_SHA256 = "f36895fb6ec1f6b6ae1ec957f49e00531a2f7096100f0fe51a7b30b604ae0e9f"
LEGACY_CANDIDATE = CANDIDATE.parent / "s1-compat" / "01_legacy_cutover_CANDIDATE.sql"
LEGACY_SHA256 = "cd29743a4f213b234eb3d964938b6120e571e85a0dcfe071b20a5c15a8bcbf0f"
PARITY_PREFLIGHT = CANDIDATE.parent / "23_s2_s3_isolated_preflight.sql"
PARITY_SHA256 = "09447f116275095273c24163712f178adf25a5a2c5c1a5647ec1216e5cc144b4"
S2_CANDIDATE = CANDIDATE.parent / "s2-profile" / "01_profile_media_CANDIDATE.sql"
S2_SHA256 = "251a292caed673acc8ffa00ea6e3463a554b02cbd88bde3a9ed61f4747338d69"
S3_CANDIDATE = CANDIDATE.parent / "s3-groups" / "01_public_choice_CANDIDATE.sql"
S3_SHA256 = "f5ba6c180e6a7f53019b02efcc6786786c564e5b9dcaa5a5bf3508488346572a"
S3_STAGE_BRIDGE = CANDIDATE.parent / "s3-groups" / "00_stage_named_bridge_CANDIDATE.sql"
S3_STAGE_BRIDGE_SHA256 = "86eddb61a44a88f2d07fbfe18bbd711940ecdfdff6edb266338a9d1f3f735f96"
FUNCTIONAL_PROBE = CANDIDATE.parent / "s1-compat" / "02_real_function_probe.sql"
FUNCTIONAL_SHA256 = "f8fe087710c04e407f3dfbd7671cf1254868039bbfa8bfe5af4ec9760f57a589"
MARKER = "S1_DDL_REHEARSAL_ROLLED_BACK_NOT_RELEASE_APPROVAL"
FORBIDDEN = ("SUPABASE_DB_URL", "PADEL_BACKUP_DB_URL", s.DB_SECRET,
             "DATABASE_URL", "SUPABASE_ACCESS_TOKEN", "PADEL_BACKUP_PASSPHRASE")
STATUS = "復元確認：成功（件数・値・RLS・権限・定義照合）"

# Return only predefined booleans and fixed function identifiers. Definitions are
# inspected inside the offline DB and never emitted, saved or included in errors.
LEGACY_INSPECTION = r"""SELECT coalesce(json_agg(json_build_object(
 'name', n.nspname || '.' || p.proname,
 'arguments', pg_get_function_identity_arguments(p.oid),
 'definition_md5', md5(pg_get_functiondef(p.oid)),
 'security_definer', p.prosecdef,
 'authenticated_execute', has_function_privilege('authenticated',p.oid,'EXECUTE'),
 'anon_execute', has_function_privilege('anon',p.oid,'EXECUTE'),
 'service_execute', has_function_privilege('service_role',p.oid,'EXECUTE'),
 'uses_auth_uid', lower(pg_get_functiondef(p.oid)) LIKE '%auth.uid%',
 'uses_event_authorization', lower(pg_get_functiondef(p.oid)) LIKE '%can_operate_event%',
 'locks_for_update', lower(pg_get_functiondef(p.oid)) LIKE '%for update%',
 'uses_advisory_lock', lower(pg_get_functiondef(p.oid)) LIKE '%advisory%',
 'mentions_auto', lower(pg_get_functiondef(p.oid)) LIKE '%auto%',
 'mentions_manual', lower(pg_get_functiondef(p.oid)) LIKE '%manual%',
 'writes_rounds', lower(pg_get_functiondef(p.oid)) ~ '(insert[[:space:]]+into|update|delete[[:space:]]+from)[[:space:]]+(public\.)?rounds',
 'writes_matches', lower(pg_get_functiondef(p.oid)) ~ '(insert[[:space:]]+into|update|delete[[:space:]]+from)[[:space:]]+(public\.)?matches',
 'writes_players', lower(pg_get_functiondef(p.oid)) ~ '(insert[[:space:]]+into|update|delete[[:space:]]+from)[[:space:]]+(public\.)?match_players',
 'writes_results', lower(pg_get_functiondef(p.oid)) ~ '(insert[[:space:]]+into|update|delete[[:space:]]+from)[[:space:]]+(public\.)?match_results',
 'calls_legacy_create', lower(pg_get_functiondef(p.oid)) LIKE '%security_private.create_round%',
 'calls_legacy_delete', lower(pg_get_functiondef(p.oid)) LIKE '%security_private.delete_match%',
 'mentions_revision', lower(pg_get_functiondef(p.oid)) LIKE '%revision%',
 'mentions_request', lower(pg_get_functiondef(p.oid)) LIKE '%request_id%',
 'mentions_fixed_pair', lower(pg_get_functiondef(p.oid)) LIKE '%fixed_pair%'
) ORDER BY n.nspname,p.proname,pg_get_function_identity_arguments(p.oid)),'[]'::json)
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
WHERE p.prokind='f' AND ((n.nspname='public' AND p.proname IN
 ('create_friendly_round','delete_friendly_match','save_friendly_match_score'))
 OR (n.nspname='security_private' AND p.proname IN
 ('create_round','delete_match','can_operate_event')))"""


def inspect_legacy(target):
    report = target.query(LEGACY_INSPECTION)
    if not isinstance(report, list) or len(report) < 4:
        raise b.BackupError("s1_legacy_inspection_incomplete")
    print("S1 legacy metadata: " + json.dumps(report, ensure_ascii=True), flush=True)


def inspect_parity(target):
    data = PARITY_PREFLIGHT.read_bytes()
    if hashlib.sha256(data).hexdigest() != PARITY_SHA256:
        raise b.BackupError("s1_parity_checksum_mismatch")
    report = json.loads(target.sql(data.decode("utf-8")))
    expected = {"s2": {"private_profile", "media_objects", "media_operations", "media_attempts", "facility_master", "facility_selection"},
                "s3": {"clubs", "members", "player_profiles", "public_directory", "member_roster", "membership_list", "named_join", "member_rls", "profiles_rls"}}
    if (not isinstance(report, dict) or set(report) != set(expected)
        or any(not isinstance(report[k], dict) or set(report[k]) != v for k, v in expected.items())
        or any(value is not None and type(value) is not bool for group in report.values() for value in group.values())):
        raise b.BackupError("s1_parity_report_invalid")
    print("S2/S3 isolated metadata: " + json.dumps(report, ensure_ascii=True), flush=True)


def reject_credentials(action):
    if any(k in os.environ for k in FORBIDDEN):
        raise b.BackupError("s1_live_credentials_forbidden")
    if action == "download" and s.KEY_SECRET in os.environ:
        raise b.BackupError("s1_download_key_forbidden")
    if action == "rehearse" and any(k in os.environ for k in ("GH_TOKEN", "GITHUB_TOKEN")):
        raise b.BackupError("s1_rehearsal_token_forbidden")


def verify_record(record):
    expected = {"project_ref": s.STAGE, "server_major": 17,
                "synthetic_only": False, "backup_tag": TAG,
                "backup_source_sha": SOURCE, "sha256": DIGEST,
                "bytes": SIZE, "table_count": TABLES}
    if any(record.get(k) != v for k, v in expected.items()):
        raise b.BackupError("s1_archive_record_mismatch")
    return record


def verify_release(release):
    record = verify_record(s.release_record(release))
    if release.get("id") != RELEASE or STATUS not in release["body"].splitlines():
        raise b.BackupError("s1_verified_release_required")
    if len(release.get("assets", [])) != 1:
        raise b.BackupError("s1_unexpected_asset_count")
    asset = release["assets"][0]
    if (asset.get("id"), asset.get("name"), asset.get("state"), asset.get("size")) != (
            ASSET, "backup.tar.gpg", "uploaded", SIZE):
        raise b.BackupError("s1_asset_mismatch")
    return record


def candidate_bytes():
    data = CANDIDATE.read_bytes()
    if hashlib.sha256(data).hexdigest() != CANDIDATE_SHA256:
        raise b.BackupError("s1_candidate_checksum_mismatch")
    # The exact pinned bytes are authoritative; no caller-provided SQL.
    lines = [x.strip().lower() for x in data.decode("utf-8").splitlines()]
    if lines.count("begin;") != 1 or lines.count("rollback;") != 1 or "commit;" in lines:
        raise b.BackupError("s1_candidate_transaction_invalid")
    return data


def combined_candidate_bytes():
    data = candidate_bytes()
    legacy = LEGACY_CANDIDATE.read_bytes()
    if hashlib.sha256(legacy).hexdigest() != LEGACY_SHA256:
        raise b.BackupError("s1_legacy_checksum_mismatch")
    s2 = S2_CANDIDATE.read_bytes()
    if hashlib.sha256(s2).hexdigest() != S2_SHA256:
        raise b.BackupError("s1_s2_checksum_mismatch")
    probe = FUNCTIONAL_PROBE.read_bytes()
    if hashlib.sha256(probe).hexdigest() != FUNCTIONAL_SHA256:
        raise b.BackupError("s1_functional_checksum_mismatch")
    s3 = S3_CANDIDATE.read_bytes()
    if hashlib.sha256(s3).hexdigest() != S3_SHA256:
        raise b.BackupError("s1_s3_checksum_mismatch")
    bridge = S3_STAGE_BRIDGE.read_bytes()
    if hashlib.sha256(bridge).hexdigest() != S3_STAGE_BRIDGE_SHA256:
        raise b.BackupError("s1_s3_bridge_checksum_mismatch")
    boundary = b"\nROLLBACK;\n\\echo "
    if data.count(boundary) != 1:
        raise b.BackupError("s1_candidate_transaction_invalid")
    return data.replace(boundary, b"\n" + legacy + b"\n" + probe + b"\n" + s2 + b"\n" + bridge + b"\n" + s3 + boundary, 1)


def download():
    s.configure("download")
    os.environ.update(BACKUP_RELEASE_ID=str(RELEASE), BACKUP_ASSET_ID=str(ASSET),
                      BACKUP_SHA256=DIGEST)
    before = verify_release(b.api("/releases/" + str(RELEASE)))
    root = b.workdir()
    try:
        b.download()
        after = verify_release(b.api("/releases/" + str(RELEASE)))
        if before != after:
            raise b.BackupError("s1_release_changed")
        b.json_file(root / "record.json", before)
        verify_record(s.check_archive(root))
        if (root / "backup.tar.gpg").stat().st_size != SIZE:
            raise b.BackupError("s1_archive_size_mismatch")
    except Exception:
        # Only a fresh directory created by this invocation may be removed.
        # Runner cleanup handles incomplete downloads; never delete an existing path.
        raise
    return {"s1_archive_downloaded": True, "s0_release_unchanged": True}


def assert_offline(target, project):
    if target.container != "supabase_db_" + project or b.PROJECT != project:
        raise b.BackupError("s1_unexpected_container")
    networks = json.loads(b.run(b.DOCKER + ["inspect", target.container, "--format",
        "{{json .NetworkSettings.Networks}}"], phase="s1_network_check", env=b.clean_env()))
    if networks:
        raise b.BackupError("s1_network_not_empty")
    if target.query("SELECT to_json(current_setting('session_replication_role'))") != "origin":
        raise b.BackupError("s1_replication_role_mismatch")


def verify_rollback(target, files, manifest):
    tables = manifest["tables"]
    schemas = manifest["function_schemas"]
    if b.row_fingerprints(target.query, tables) != json.loads((files / "rows.json").read_text()):
        raise b.BackupError("s1_rollback_rows_mismatch")
    if b.catalog(target.query, tables, schemas) != json.loads((files / "catalog.json").read_text()):
        raise b.BackupError("s1_rollback_catalog_mismatch")
    if target.query(b.ROLE_METADATA) != json.loads((files / "roles.json").read_text()):
        raise b.BackupError("s1_rollback_roles_mismatch")
    history = target.query(s.HISTORY)
    if history != {"count": 74, "hash": s.BASELINE, "read_only": "on"}:
        raise b.BackupError("s1_rollback_history_mismatch")
    b.verify_foreign_keys(target, tables)


def rehearse():
    data = combined_candidate_bytes()
    s.configure("restore")
    b.passphrase()
    root = b.workdir()
    s.validate_restore_root(root)
    verify_record(s.check_archive(root))
    if (root / "backup.tar.gpg").stat().st_size != SIZE:
        raise b.BackupError("s1_archive_size_mismatch")
    project = s.new_restore_project()
    if any(s.project_objects(k, project) for k in ("container", "volume", "network")):
        raise b.BackupError("s1_container_collision")
    b.PROJECT = project
    # Private per-run scratch for GPG/CLI. No plaintext artifact is published.
    prior_temp = os.environ["RUNNER_TEMP"]
    with tempfile.TemporaryDirectory(prefix="padel-s1-private-", dir=prior_temp) as scratch:
        os.environ["RUNNER_TEMP"] = scratch
        try:
            try:
                files, manifest = b.unpack(root)
            finally:
                os.environ.pop("PADEL_BACKUP_PASSPHRASE", None)
            if len(manifest["tables"]) != TABLES:
                raise b.BackupError("s1_manifest_table_count_mismatch")
            target = s.start_stage_isolated_database(root)
            assert_offline(target, project)
            result = b.restore_files(target, files, manifest)
            if not all(result.get(k) is True for k in ("restore_verified", "rows_and_values_match", "rls_acl_definitions_match")):
                raise b.BackupError("s1_s0_restore_not_verified")
            print("S1: verified S0 archive restored offline", flush=True)
            inventory = target.query(b.INVENTORY)
            postgres = b.LocalRestore(target.container, user="postgres")
            assert_offline(postgres, project)
            inspect_legacy(postgres)
            inspect_parity(postgres)
            output = b.run(postgres.prefix + b.PSQL, phase="s1_candidate_failed",
                env=b.clean_env(), data=b"SET padel.s1_isolated_rehearsal='s0-restored-offline';\n" + data,
                timeout=900)
            if MARKER not in output.decode("utf-8").splitlines():
                raise b.BackupError("s1_rollback_marker_missing")
            if "S1_SYNTHETIC_NEW_RPC_SMOKE_PASS" not in output.decode("utf-8").splitlines():
                raise b.BackupError("s1_functional_marker_missing")
            assert_offline(target, project)
            if target.query(b.INVENTORY) != inventory:
                raise b.BackupError("s1_rollback_inventory_mismatch")
            verify_rollback(target, files, manifest)
            print("S1: rollback rows, catalog, roles, history, foreign keys verified", flush=True)
        finally:
            os.environ.pop("PADEL_BACKUP_PASSPHRASE", None)
            try:
                s.cleanup(project)
            finally:
                try:
                    s.remove_plaintext(root, {"backup.tar.gpg", "record.json"})
                finally:
                    os.environ["RUNNER_TEMP"] = prior_temp
    return {"s1_ddl_rehearsal_rolled_back": True, "rows_and_values_match": True,
            "rls_acl_definitions_match": True, "history_match": True,
            "table_count": TABLES, "legacy_rpc_compatibility_verified": False,
            "stage_apply_authorized": False}


def main():
    os.umask(0o077)
    try:
        if len(sys.argv) != 2 or sys.argv[1] not in ("download", "rehearse"):
            raise b.BackupError("s1_unknown_action")
        action = sys.argv[1]
        reject_credentials(action)
        print(json.dumps({"download": download, "rehearse": rehearse}[action](),
                         ensure_ascii=False))
        return 0
    except Exception as exc:
        # Never emit raw SQL, traceback, database values, URLs or secret values.
        import re
        reason = str(exc)
        code = reason if isinstance(exc, b.BackupError) and re.fullmatch(
            r"s1_[a-z_]+(?:/[0-9A-Z]{5})?", reason) else "validation_or_operation_failed"
        print("S1 stopped: " + code, file=sys.stderr)
        return 1
    finally:
        os.environ.pop("PADEL_BACKUP_PASSPHRASE", None)
        os.environ.pop(s.KEY_SECRET, None)


if __name__ == "__main__":
    raise SystemExit(main())
