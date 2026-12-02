"""Stage-only backup adapter. Run in a fresh process; never use production secrets."""
import hashlib
import json
import os
import re
import shutil
import sys
import tempfile
import uuid
from urllib.parse import urlsplit

import cloud_backup as b
import cloud_connection_probe as p

STAGE = "zzjwpresqkefnyjyisgd"
PROD = "ntczrmvffmpjzilfebyi"
BASELINE = "02059ebfb06f8133732dbacf26716d67"
TAG = "stage-db-backup-"
PROBE_TAG = "stage-storage-probe-"
RELEASE_TARGET = "main"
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


def source_sha():
    sha = os.environ["BACKUP_SOURCE_SHA"]
    if not re.fullmatch(r"[0-9a-f]{40}", sha):
        raise b.BackupError("stage_source_sha_invalid")
    return sha


def release_title(run_id, synthetic):
    return ("Stage 保管試験・架空ファイルのみ" if synthetic else "Stage DBバックアップ（非公開）")+" "+run_id


def storage_call(phase, call, *args, **kwargs):
    # Fixed stage names only: never log API bodies, signed URLs or credentials.
    print("Stage storage: "+phase+" started",flush=True)
    result=call(*args,**kwargs)
    print("Stage storage: "+phase+" completed",flush=True)
    return result


def release_record(release, *, synthetic=False):
    prefix = PROBE_TAG if synthetic else TAG
    if release.get("draft") is not True or release.get("target_commitish") != RELEASE_TARGET:
        raise b.BackupError("stage_draft_release_required")
    record = json.loads(release["body"].rsplit("\n\n", 1)[1])
    match = re.fullmatch(prefix+r"([0-9]+)-([0-9]+)", record.get("backup_tag", ""))
    if (record.get("project_ref") != STAGE or record.get("server_major") != 17
            or record.get("synthetic_only") is not synthetic or not match
            or not re.fullmatch(r"[0-9a-f]{40}", record.get("backup_source_sha", ""))
            or not re.fullmatch(r"[0-9a-f]{64}", record.get("sha256", ""))):
        raise b.BackupError("stage_release_identity_mismatch")
    # GitHub may represent an unpublished draft by an internal untagged ID,
    # including after PATCH. Never publish/create a Git tag to work around it.
    # Bind the requested tag to the record and expected title; every subsequent
    # operation additionally checks the immutable release ID and exact asset.
    actual_tag=release.get("tag_name","")
    if actual_tag!=record["backup_tag"] and not re.fullmatch(r"untagged-[0-9a-f]{20}",actual_tag):
        raise b.BackupError("stage_release_tag_mismatch")
    if release.get("name")!=release_title(match.group(1),synthetic):
        raise b.BackupError("stage_release_title_mismatch")
    return record


def publish_archive(root, *, synthetic=False):
    record = check_archive(root)
    run_id, attempt = os.environ["GITHUB_RUN_ID"], os.environ["GITHUB_RUN_ATTEMPT"]
    sha = source_sha()
    if not run_id.isdigit() or not attempt.isdigit():
        raise b.BackupError("stage_run_identity_invalid")
    tag = (PROBE_TAG if synthetic else TAG)+run_id+"-"+attempt
    record = dict(record, backup_source_sha=sha, synthetic_only=synthetic, backup_tag=tag)
    title = release_title(run_id,synthetic)
    body = ("合成保管試験のみ。実DBバックアップではありません。" if synthetic else "Stage専用・暗号化DBバックアップ。公開禁止。")
    body += "\n\n"+("保管試験：未完了" if synthetic else "復元確認：未完了")+"\n\n"+json.dumps(record, sort_keys=True)
    # The release's Git anchor is main, not the workflow-changing PR commit.
    # Keep the exact executing SHA independently in the release record.
    release = storage_call("create_draft",b.api,"/releases", "POST", {"tag_name":tag,"target_commitish":RELEASE_TARGET,"name":title,"body":body,"draft":True,"prerelease":False})
    if release_record(release,synthetic=synthetic)!=record:
        raise b.BackupError("stage_release_create_mismatch")
    rid = int(release["id"])
    asset = json.loads(storage_call("upload_asset",b.github,["api","--method","POST","https://uploads.github.com/repos/"+b.REPOSITORY+"/releases/"+str(rid)+"/assets?name=backup.tar.gpg","--header","Content-Type: application/octet-stream","--input",str(root/"backup.tar.gpg")]))
    if asset.get("name")!="backup.tar.gpg" or asset.get("state")!="uploaded":
        raise b.BackupError("stage_asset_upload_incomplete")
    return {"release_id":rid,"asset_id":int(asset["id"]),"sha256":record["sha256"]}


def publish():
    stored = publish_archive(b.workdir())
    with open(os.environ["GITHUB_OUTPUT"],"a",encoding="utf-8") as out:
        for key,value in stored.items():
            out.write(f"{key}={value}\n")
    return {"stage_backup_stored":True,"draft":True,"release_id":stored["release_id"]}


def checked_release(*, synthetic=False):
    rid = int(os.environ["BACKUP_RELEASE_ID"])
    release = storage_call("get_draft",b.api,"/releases/"+str(rid))
    record = release_record(release,synthetic=synthetic)
    prefix = PROBE_TAG if synthetic else TAG
    if (int(release["id"])!=rid or record["backup_source_sha"]!=source_sha()
            or record["sha256"]!=os.environ["BACKUP_SHA256"]
            or not record["backup_tag"].startswith(prefix+os.environ["GITHUB_RUN_ID"]+"-")):
        raise b.BackupError("stage_release_run_identity_mismatch")
    asset_id = int(os.environ["BACKUP_ASSET_ID"])
    if not any(a["id"]==asset_id and a["name"]=="backup.tar.gpg" and a["state"]=="uploaded"
               for a in release["assets"]):
        raise b.BackupError("stage_release_asset_identity_mismatch")
    return release,record


def download(*, synthetic=False):
    _,record = checked_release(synthetic=synthetic)
    result = storage_call("download_asset",b.download)
    b.json_file(b.workdir()/"record.json",record)
    check_archive(b.workdir())
    return result


def update_draft(release, record, *, status, synthetic=False):
    marker = "保管試験：" if synthetic else "復元確認："
    body,count = re.subn(r"(?m)^"+marker+r"[^\n]*",marker+status,release["body"],count=1)
    if count!=1:
        raise b.BackupError("stage_release_status_marker_missing")
    updated = storage_call("update_draft",b.api,"/releases/"+str(int(release["id"])),"PATCH",{"body":body,"draft":True,"target_commitish":RELEASE_TARGET})
    if (release_record(updated,synthetic=synthetic)!=record or updated["body"]!=body
            or updated["id"]!=release["id"]):
        raise b.BackupError("stage_release_update_mismatch")
    return updated


def storage_probe():
    # Explicitly dispatched, no DB access, real API permissions, dummy bytes.
    # Never treat a probe record as a backup or a verified database restore.
    if any(os.environ.get(k) for k in ("SUPABASE_DB_URL","PADEL_BACKUP_PASSPHRASE",DB_SECRET,KEY_SECRET)):
        raise b.BackupError("stage_probe_secret_environment_forbidden")
    with tempfile.TemporaryDirectory(prefix="padel-stage-storage-probe-") as tmp:
        from pathlib import Path
        root=Path(tmp)
        fixture=root/"fixture"
        fixture.mkdir(mode=0o700)
        payload=b"PADEL STAGE STORAGE PROBE - SYNTHETIC ONLY - NOT A DATABASE BACKUP\n"
        (fixture/"backup.tar.gpg").write_bytes(payload)
        b.json_file(fixture/"record.json",{"project_ref":STAGE,"server_major":17,"sha256":hashlib.sha256(payload).hexdigest()})
        stored=publish_archive(fixture,synthetic=True)
        env={"PADEL_BACKUP_WORKDIR":str(root/"download"),"BACKUP_RELEASE_ID":str(stored["release_id"]),"BACKUP_ASSET_ID":str(stored["asset_id"]),"BACKUP_SHA256":stored["sha256"]}
        previous={k:os.environ.get(k) for k in env}
        os.environ.update(env)
        try:
            download(synthetic=True)
            if (b.workdir()/"backup.tar.gpg").read_bytes()!=payload:
                raise b.BackupError("stage_probe_payload_mismatch")
            release,record=checked_release(synthetic=True)
            update_draft(release,record,status="成功（架空ファイルのみ）",synthetic=True)
            # Only the verified, exact dummy Draft is eligible for deletion.
            release,_=checked_release(synthetic=True)
            storage_call("delete_dummy_draft",b.github,["api","--method","DELETE","repos/"+b.REPOSITORY+"/releases/"+str(int(release["id"]))])
        finally:
            for k,value in previous.items():
                if value is None:
                    os.environ.pop(k,None)
                else:
                    os.environ[k]=value
    return {"stage_storage_probe_verified":True,"synthetic_only":True,"draft_deleted":True}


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
    release,record=checked_release()
    path=b.workdir()/"verification.json"
    success=False
    if path.is_file():
        result=json.loads(path.read_text())
        success=all(result.get(k) is True for k in ("restore_verified","rows_and_values_match","rls_acl_definitions_match")) and result.get("project_ref")==STAGE and result.get("sha256")==record["sha256"]
    update_draft(release,record,status="成功（件数・値・RLS・権限・定義照合）" if success else "未完了・失敗")
    if not success:
        raise b.BackupError("stage_restore_not_verified")
    return {"stage_restore_verified":True,"draft":True}


def main():
    os.umask(0o077)
    actions = {"readiness":readiness,"prepare-ca":p.prepare_ca,"install-cli":b.install_cli,"create":create,"publish":publish,"download":download,"restore":restore,"mark":mark,"storage-probe":storage_probe}
    try:
        if len(sys.argv)!=2 or sys.argv[1] not in actions:
            raise b.BackupError("unknown_stage_action")
        action=sys.argv[1]
        configure(action)
        result=actions[action]()
        if result is not None:
            print(json.dumps(result,ensure_ascii=False))
        return 0
    except (b.BackupError,p.ProbeError) as exc:
        reason=str(exc)
        # Only known-shape Stage guard codes, never raw external errors.
        code=reason if re.fullmatch(r"stage_[a-z_]+",reason) else "validation_or_operation_failed"
        print("Stage backup stopped: "+code,file=sys.stderr)
    except Exception:
        print("Stage backup stopped: unexpected failure",file=sys.stderr)
    return 1


if __name__=="__main__":
    raise SystemExit(main())
