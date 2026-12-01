"""S1 permission experiment: dummy Draft only, no database or decryption."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import cloud_backup as b
import stage_backup as s

PAYLOAD = b"PADEL S1 DRAFT READ PERMISSION PROBE - SYNTHETIC ONLY\n"
DIGEST = hashlib.sha256(PAYLOAD).hexdigest()
FORBIDDEN = ("SUPABASE_DB_URL", "PADEL_BACKUP_DB_URL", s.DB_SECRET,
             s.KEY_SECRET, "PADEL_BACKUP_PASSPHRASE", "DATABASE_URL",
             "SUPABASE_ACCESS_TOKEN")


def guard():
    if any(k in os.environ for k in FORBIDDEN):
        raise b.BackupError("s1_probe_secret_forbidden")
    if (os.environ.get("GITHUB_REPOSITORY") != b.REPOSITORY
            or os.environ.get("GITHUB_REF") != "refs/heads/task-08-02/club-invitations"
            or os.environ.get("GITHUB_EVENT_NAME") != "workflow_dispatch"):
        raise b.BackupError("s1_probe_workflow_identity_invalid")


def expected_tag():
    run, attempt = os.environ["GITHUB_RUN_ID"], os.environ["GITHUB_RUN_ATTEMPT"]
    if not run.isdigit() or not attempt.isdigit():
        raise b.BackupError("s1_probe_run_identity_invalid")
    return s.PROBE_TAG + run + "-" + attempt


def ids():
    rid, aid = (int(os.environ[k]) for k in ("BACKUP_RELEASE_ID", "BACKUP_ASSET_ID"))
    # Never allow the known real S0 release or asset to enter this experiment.
    if rid <= 0 or aid <= 0 or rid == 464221153 or aid == 815512216:
        raise b.BackupError("s1_probe_ids_invalid")
    return rid, aid


def verify(release, rid, aid):
    rec = s.release_record(release, synthetic=True)
    if (release.get("id") != rid or rec.get("backup_tag") != expected_tag()
            or rec.get("backup_source_sha") != s.source_sha()
            or rec.get("sha256") != DIGEST):
        raise b.BackupError("s1_probe_identity_mismatch")
    assets = release.get("assets", [])
    if len(assets) != 1 or (assets[0].get("id"), assets[0].get("name"),
            assets[0].get("state"), assets[0].get("size")) != (
            aid, "backup.tar.gpg", "uploaded", len(PAYLOAD)):
        raise b.BackupError("s1_probe_asset_mismatch")
    return rec


def get(path, phase, binary=False):
    # Capture errors, never emit API bodies, bearer tokens or redirect URLs.
    cmd = ["gh", "api", "--method", "GET", "repos/" + b.REPOSITORY + path]
    if binary:
        cmd += ["--header", "Accept: application/octet-stream"]
    try:
        result = subprocess.run(cmd, capture_output=True, timeout=120, check=False)
    except (OSError, subprocess.TimeoutExpired):
        raise b.BackupError("s1_probe_" + phase + "_transport_failed") from None
    if result.returncode:
        match = re.search(rb"\bHTTP (403|404)\b", result.stderr)
        code = match.group(1).decode() if match else "other"
        raise b.BackupError("s1_probe_" + phase + "_http_" + code)
    return result.stdout if binary else json.loads(result.stdout)


def create():
    with tempfile.TemporaryDirectory(prefix="padel-s1-dummy-") as tmp:
        root = Path(tmp)
        (root / "backup.tar.gpg").write_bytes(PAYLOAD)
        b.json_file(root / "record.json", {"project_ref": s.STAGE, "server_major": 17,
                                            "sha256": DIGEST})
        result = s.publish_archive(root, synthetic=True)
        # Output only the IDs of the just-created synthetic fixture.
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
            for key in ("release_id", "asset_id"):
                out.write(f"{key}={int(result[key])}\n")
    return {"s1_dummy_created": True, "synthetic_only": True}


def read():
    rid, aid = ids()
    path = "/releases/" + str(rid)
    before = verify(get(path, "metadata"), rid, aid)
    print("S1 dummy: read-only metadata GET verified", flush=True)
    data = get("/releases/assets/" + str(aid), "asset", binary=True)
    if data != PAYLOAD or hashlib.sha256(data).hexdigest() != DIGEST:
        raise b.BackupError("s1_probe_payload_mismatch")
    print("S1 dummy: read-only asset GET verified", flush=True)
    if verify(get(path, "metadata_after"), rid, aid) != before:
        raise b.BackupError("s1_probe_record_changed")
    return {"s1_dummy_read_verified": True, "synthetic_only": True}


def cleanup():
    rid, aid = ids()
    path = "/releases/" + str(rid)
    verify(get(path, "cleanup_metadata"), rid, aid)
    # Only this attempt's exact synthetic Draft with the fixed dummy hash/asset.
    b.github(["api", "--method", "DELETE", "repos/" + b.REPOSITORY + path])
    return {"s1_dummy_deleted": True, "synthetic_only": True}


def main():
    os.umask(0o077)
    try:
        if len(sys.argv) != 2 or sys.argv[1] not in ("create", "read", "cleanup"):
            raise b.BackupError("s1_probe_action_invalid")
        guard()
        s.configure("storage-probe")
        print(json.dumps({"create": create, "read": read, "cleanup": cleanup}[sys.argv[1]]()))
        return 0
    except Exception as exc:
        reason = str(exc)
        code = reason if isinstance(exc, b.BackupError) and re.fullmatch(
            r"s1_probe_[a-z_0-9]+", reason) else "s1_probe_validation_or_operation_failed"
        print(code, file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
