"""Stage-only backup adapter. Run in a fresh process; never use production secrets."""
import hashlib
import json
import os
import re
import shutil
import sys
import uuid
from urllib.parse import urlsplit

import cloud_backup as b
import cloud_connection_probe as p

STAGE = "zzjwpresqkefnyjyisgd"
PROD = "ntczrmvffmpjzilfebyi"
BASELINE = "02059ebfb06f8133732dbacf26716d67"
TAG = "stage-db-backup-"
DB_SECRET = "PADEL_STAGE_BACKUP_DB_URL"
KEY_SECRET = "PADEL_STAGE_BACKUP_PASSPHRASE"
HISTORY = """SELECT json_build_object('count',count(*),'hash',md5(coalesce(jsonb_agg(jsonb_build_array(version,name) ORDER BY version),'[]'::jsonb)::text),'read_only',current_setting('transaction_read_only')) FROM supabase_migrations.schema_migrations"""


def configure(action):
    if p.PROJECT_REF != PROD or b.probe is not p:
        raise b.BackupError("unexpected_backup_engine")
    if "SUPABASE_DB_URL" in os.environ or "PADEL_BACKUP_PASSPHRASE" in os.environ or "PADEL_BACKUP_DB_URL" in os.environ:
        raise b.BackupError("production_secret_environment_forbidden")
    db = os.environ.pop(DB_SECRET, "")
    key = os.environ.pop(KEY_SECRET, "")
    p.PROJECT_REF = STAGE
    # Stage credentials are consumed only by the actions that need them.
    if action in ("create", "readiness"):
        os.environ["SUPABASE_DB_URL"] = db
    if action in ("create", "readiness", "restore"):
        os.environ["PADEL_BACKUP_PASSPHRASE"] = key


def stage_connection(value):
    try:
        host = urlsplit(value.strip()).hostname or ""
    except ValueError:
        raise b.BackupError("stage_connection_invalid") from None
    if p.PROJECT_REF != STAGE or not (
        host == f"db.{STAGE}.supabase.co"
        or re.fullmatch(r"aws-[0-9]+-ap-northeast-1\.pooler\.supabase\.com", host)
    ):
        raise b.BackupError("stage_host_required")
    # Existing validator also checks exact Stage username, port 5432, DB,
    # password, and replaces URL TLS options with verify-full.
    return p.connection_environment(value)


def verify_history(snapshot):
    if snapshot.query(HISTORY) != {"count": 74, "hash": BASELINE, "read_only": "on"}:
        raise b.BackupError("stage_history_changed_stop")


def remove_plaintext(root, keep):
    for item in root.iterdir():
        if item.name not in keep:
            if item.is_dir() and not item.is_symlink():
                shutil.rmtree(item)
            else:
                item.unlink()


def readiness():
    b.passphrase()
    stage_connection(os.environ.get("SUPABASE_DB_URL", ""))
    return {"stage_configuration_ready": True, "project_ref": STAGE}


def create():
    readiness()
    ca = p.custom_ca_file()
    if not ca:
        raise b.BackupError("official_ca_required")
    env = b.clean_env()
    env.update(stage_connection(os.environ["SUPABASE_DB_URL"]))
    env["PGSSLROOTCERT"] = "/run/padel-supabase-ca.crt"
    env["PGOPTIONS"] = "-c default_transaction_read_only=on"
    root = b.workdir()
    root.mkdir(mode=0o700, exist_ok=False)
    try:
        with b.Snapshot(b.source_prefix(ca), env) as snapshot:
            verify_history(snapshot)
            info = b.collect(snapshot, root)
        result = b.seal(root, info)
        check_archive(root)
        remove_plaintext(root, {"backup.tar.gpg", "record.json"})
        return dict(result, project_ref=STAGE)
    except BaseException:
        shutil.rmtree(root)
        raise


def check_archive(root):
    record = json.loads((root / "record.json").read_text())
    archive = root / "backup.tar.gpg"
    if record.get("project_ref") != STAGE or record.get("server_major") != 17:
        raise b.BackupError("stage_archive_identity_mismatch")
    if hashlib.sha256(archive.read_bytes()).hexdigest() != record.get("sha256"):
        raise b.BackupError("stage_archive_checksum_mismatch")
    return record


def release_record(release):
    if not release.get("draft") or not re.fullmatch(TAG+r"[0-9]+-[0-9]+", release.get("tag_name", "")):
        raise b.BackupError("stage_draft_release_required")
    record = json.loads(release["body"].rsplit("\n\n", 1)[1])
    if record.get("project_ref") != STAGE or record.get("server_major") != 17:
        raise b.BackupError("stage_release_identity_mismatch")
    return record


def publish():
    root = b.workdir()
    record = check_archive(root)
    run_id, attempt = os.environ["GITHUB_RUN_ID"], os.environ["GITHUB_RUN_ATTEMPT"]
    sha = os.environ["BACKUP_SOURCE_SHA"]
    if not run_id.isdigit() or not attempt.isdigit() or not re.fullmatch(r"[0-9a-f]{40}", sha):
        raise b.BackupError("stage_run_identity_invalid")
    body = "Stage専用・暗号化DBバックアップ。公開禁止。\n\n復元確認：未完了\n\n" + json.dumps(record, sort_keys=True)
    release = b.api("/releases", "POST", {"tag_name": TAG+run_id+"-"+attempt, "target_commitish": sha, "name": "Stage DBバックアップ（非公開） "+run_id, "body": body, "draft": True, "prerelease": False})
    release_record(release)
    rid = int(release["id"])
    asset = json.loads(b.github(["api", "--method", "POST", "https://uploads.github.com/repos/"+b.REPOSITORY+"/releases/"+str(rid)+"/assets?name=backup.tar.gpg", "--header", "Content-Type: application/octet-stream", "--input", str(root/"backup.tar.gpg")]))
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        out.write(f"release_id={rid}\nasset_id={int(asset['id'])}\nsha256={record['sha256']}\n")
    return {"stage_backup_stored": True, "draft": True, "release_id": rid}


def download():
    release = b.api("/releases/"+str(int(os.environ["BACKUP_RELEASE_ID"])))
    record = release_record(release)
    if record["sha256"] != os.environ["BACKUP_SHA256"]:
        raise b.BackupError("stage_release_checksum_mismatch")
    result = b.download()
    b.json_file(b.workdir()/"record.json", record)
    check_archive(b.workdir())
    return result


def docker_names(kind):
    args = ["ps", "-a", "--format", "{{.Names}}"] if kind == "container" else [kind, "ls", "--format", "{{.Name}}"]
    return b.run(b.DOCKER+args, phase="stage_restore_inventory_failed", env=b.clean_env()).decode().splitlines()


def project_objects(kind, project):
    return [name for name in docker_names(kind) if name.endswith("_"+project)]


def cleanup(project):
    for kind, args in (("container", ["rm","-f","-v"]), ("volume", ["volume","rm"]), ("network", ["network","rm"])):
        names = project_objects(kind, project)
        if names:
            b.run(b.DOCKER+args+names, phase="stage_restore_cleanup_failed", env=b.clean_env())
        if project_objects(kind, project):
            raise b.BackupError("stage_restore_cleanup_incomplete")


def validate_restore_root(root):
    if root.is_symlink() or not root.is_dir() or root.stat().st_mode & 0o077:
        raise b.BackupError("stage_restore_directory_must_be_private")
    if {item.name for item in root.iterdir()} != {"backup.tar.gpg", "record.json"}:
        raise b.BackupError("stage_restore_directory_must_contain_only_archive_and_record")
    if any(item.is_symlink() or not item.is_file() for item in root.iterdir()):
        raise b.BackupError("stage_restore_files_must_be_regular")


def new_restore_project():
    # CLI v3.0.0 sanitizes project IDs to at most 40 characters.
    # Keep all 96 random bits in the actual Docker resource names.
    return "padel_stage_"+uuid.uuid4().hex[:24]


def start_stage_isolated_database(root):
    # v3 environment values override config.toml. Pin the same local ID in
    # both places, and reject experimental stack mode rather than guessing.
    if os.environ.get("SUPABASE_EXPERIMENTAL_STACK"):
        raise b.BackupError("stage_experimental_stack_not_supported")
    previous = os.environ.get("SUPABASE_PROJECT_ID")
    os.environ["SUPABASE_PROJECT_ID"] = b.PROJECT
    try:
        return b.start_isolated_database(root)
    finally:
        if previous is None:
            os.environ.pop("SUPABASE_PROJECT_ID", None)
        else:
            os.environ["SUPABASE_PROJECT_ID"] = previous


def restore():
    b.passphrase()
    root = b.workdir()
    validate_restore_root(root)
    check_archive(root)
    # No caller-chosen container, and no reuse of an existing restore project.
    project = new_restore_project()
    if any(project_objects(kind, project) for kind in ("container","volume","network")):
        raise b.BackupError("stage_restore_project_exists")
    b.PROJECT = project
    try:
        files, manifest = b.unpack(root)
        target = start_stage_isolated_database(root)
        result = b.restore_files(target, files, manifest)
    finally:
        try:
            cleanup(project)
        finally:
            remove_plaintext(root, {"backup.tar.gpg", "record.json"})
    result = dict(result, project_ref=STAGE, sha256=check_archive(root)["sha256"])
    b.json_file(root/"verification.json", result)
    return result


def mark():
    rid = int(os.environ["BACKUP_RELEASE_ID"])
    release = b.api("/releases/"+str(rid))
    record = release_record(release)
    path = b.workdir()/"verification.json"
    success = False
    if path.is_file():
        result = json.loads(path.read_text())
        success = all(result.get(k) is True for k in ("restore_verified","rows_and_values_match","rls_acl_definitions_match")) and result.get("project_ref")==STAGE and result.get("sha256")==record["sha256"]
    status = "成功（件数・値・RLS・権限・定義照合）" if success else "未完了・失敗"
    body = re.sub(r"復元確認：[^\n]*", "復元確認："+status, release["body"], count=1)
    b.api("/releases/"+str(rid), "PATCH", {"body":body,"draft":True,"name":"Stage DBバックアップ（非公開・"+status+"）"})
    if not success:
        raise b.BackupError("stage_restore_not_verified")
    return {"stage_restore_verified":True, "draft":True}


def main():
    os.umask(0o077)
    actions = {"readiness":readiness,"prepare-ca":p.prepare_ca,"install-cli":b.install_cli,"create":create,"publish":publish,"download":download,"restore":restore,"mark":mark}
    try:
        if len(sys.argv)!=2 or sys.argv[1] not in actions:
            raise b.BackupError("unknown_stage_action")
        action=sys.argv[1]
        configure(action)
        result=actions[action]()
        if result is not None:
            print(json.dumps(result,ensure_ascii=False))
        return 0
    except (b.BackupError,p.ProbeError):
        print("Stage backup stopped: validation or operation failed",file=sys.stderr)
    except Exception:
        print("Stage backup stopped: unexpected failure",file=sys.stderr)
    return 1


if __name__=="__main__":
    raise SystemExit(main())
