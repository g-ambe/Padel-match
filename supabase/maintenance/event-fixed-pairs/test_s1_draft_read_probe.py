"""Synthetic permission-probe unit tests. No network or real release access."""
import json
import os
import subprocess
import unittest
from unittest.mock import patch

import cloud_backup as b
import stage_backup as s
import s1_draft_read_probe as x

ENV = {"GITHUB_REPOSITORY": b.REPOSITORY, "GITHUB_REF": "refs/heads/task-08-02/club-invitations",
       "GITHUB_EVENT_NAME": "workflow_dispatch", "GITHUB_RUN_ID": "123",
       "GITHUB_RUN_ATTEMPT": "2", "BACKUP_SOURCE_SHA": "a"*40,
       "BACKUP_RELEASE_ID": "101", "BACKUP_ASSET_ID": "102"}


def fixture():
    rec = {"project_ref": s.STAGE, "server_major": 17, "synthetic_only": True,
           "backup_tag": s.PROBE_TAG+"123-2", "backup_source_sha": "a"*40, "sha256": x.DIGEST}
    return {"id": 101, "draft": True, "target_commitish": "main",
            "tag_name": rec["backup_tag"], "name": s.release_title("123", True),
            "body": "synthetic\n\n"+json.dumps(rec),
            "assets": [{"id": 102, "name": "backup.tar.gpg", "state": "uploaded",
                        "size": len(x.PAYLOAD)}]}


class ProbeTests(unittest.TestCase):
    def setUp(self):
        self.env = patch.dict(os.environ, ENV, clear=True)
        self.env.start()
        self.addCleanup(self.env.stop)

    def test_guard_and_ids(self):
        x.guard()
        self.assertEqual(x.ids(), (101, 102))

    def test_guard_rejects_secrets(self):
        for k in x.FORBIDDEN:
            with patch.dict(os.environ, {k: ""}), self.assertRaises(b.BackupError):
                x.guard()

    def test_guard_rejects_wrong_ref(self):
        with patch.dict(os.environ, {"GITHUB_REF": "refs/heads/main"}), self.assertRaises(b.BackupError):
            x.guard()

    def test_real_ids_rejected(self):
        for key, val in [("BACKUP_RELEASE_ID", "464221153"), ("BACKUP_ASSET_ID", "815512216")]:
            with patch.dict(os.environ, {key: val}), self.assertRaises(b.BackupError):
                x.ids()

    def test_read_exact_fixture(self):
        with patch.object(x, "get", side_effect=[fixture(), x.PAYLOAD, fixture()]) as get:
            self.assertTrue(x.read()["s1_dummy_read_verified"])
            self.assertEqual(get.call_count, 3)

    def test_bad_payload(self):
        with patch.object(x, "get", side_effect=[fixture(), b"wrong"]):
            with self.assertRaisesRegex(b.BackupError, "s1_probe_payload_mismatch"):
                x.read()

    def test_denial_classified(self):
        for code in (403, 404, 500):
            with patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 1, b"", f"gh: failed (HTTP {code})".encode())):
                with self.assertRaisesRegex(b.BackupError, "s1_probe_metadata_http_"+(str(code) if code != 500 else "other")):
                    x.get("/releases/101", "metadata")

    def test_get_only(self):
        with patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 0, x.PAYLOAD, b"")) as run:
            self.assertEqual(x.get("/releases/assets/102", "asset", True), x.PAYLOAD)
            self.assertEqual(run.call_args.args[0][2:4], ["--method", "GET"])

    def test_cleanup_exact_fixture(self):
        with patch.object(x, "get", return_value=fixture()), patch.object(b, "github") as gh:
            self.assertTrue(x.cleanup()["s1_dummy_deleted"])
            gh.assert_called_once_with(["api", "--method", "DELETE", "repos/"+b.REPOSITORY+"/releases/101"])

    def test_cleanup_rejects_other_attempt(self):
        with patch.dict(os.environ, {"GITHUB_RUN_ATTEMPT": "3"}), patch.object(x, "get", return_value=fixture()), patch.object(b, "github") as gh:
            with self.assertRaises(b.BackupError):
                x.cleanup()
            gh.assert_not_called()

    def test_cleanup_rejects_published(self):
        item = fixture()
        item["draft"] = False
        with patch.object(x, "get", return_value=item), patch.object(b, "github") as gh:
            with self.assertRaises(b.BackupError):
                x.cleanup()
            gh.assert_not_called()


if __name__ == "__main__":
    unittest.main()
