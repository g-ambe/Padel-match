"""S1 guard tests: synthetic metadata only, no API or real DB."""
import json
import os
import unittest
from unittest.mock import Mock, patch

import cloud_backup as b
import stage_backup as s
import s1_isolated_rehearsal as x


def release_fixture():
    record = {"project_ref": s.STAGE, "server_major": 17, "synthetic_only": False,
              "backup_tag": x.TAG, "backup_source_sha": x.SOURCE, "sha256": x.DIGEST,
              "bytes": x.SIZE, "table_count": x.TABLES}
    return {"id": x.RELEASE, "draft": True, "target_commitish": "main",
            "tag_name": "untagged-" + "a" * 20,
            "name": s.release_title("46564234565", False),
            "body": "synthetic fixture\n\n" + x.STATUS + "\n\n" + json.dumps(record),
            "assets": [{"id": x.ASSET, "name": "backup.tar.gpg",
                        "state": "uploaded", "size": x.SIZE}]}


class GuardTests(unittest.TestCase):
    def test_exact_candidate(self):
        self.assertIn(x.MARKER.encode(), x.candidate_bytes())

    def test_cutover_is_inside_rollback(self):
        data = x.combined_candidate_bytes()
        self.assertLess(data.index(b'CREATE FUNCTION security_private.create_round('), data.rindex(b'ROLLBACK;'))
        self.assertEqual(data.count(b'\nROLLBACK;\n'), 1)

    def test_legacy_inspection_requires_metadata(self):
        target = Mock()
        target.query.return_value = []
        with self.assertRaises(b.BackupError):
            x.inspect_legacy(target)
        target.query.assert_called_once_with(x.LEGACY_INSPECTION)

    def test_legacy_query_never_returns_function_body(self):
        self.assertNotIn("'definition',", x.LEGACY_INSPECTION)
        self.assertIn("md5(pg_get_functiondef(p.oid))", x.LEGACY_INSPECTION)

    def test_verified_release(self):
        self.assertEqual(x.verify_release(release_fixture())["sha256"], x.DIGEST)

    def test_published_release_denied(self):
        item = release_fixture()
        item["draft"] = False
        with self.assertRaises(b.BackupError):
            x.verify_release(item)

    def test_unverified_release_denied(self):
        item = release_fixture()
        item["body"] = item["body"].replace(x.STATUS, "復元確認：未完了")
        with self.assertRaises(b.BackupError):
            x.verify_release(item)

    def test_wrong_asset_denied(self):
        item = release_fixture()
        item["assets"][0]["id"] += 1
        with self.assertRaises(b.BackupError):
            x.verify_release(item)

    def test_wrong_record_denied(self):
        for field, value in [("project_ref", s.PROD), ("backup_source_sha", "a"*40),
                             ("sha256", "0"*64), ("synthetic_only", True),
                             ("backup_tag", "stage-db-backup-1-1"), ("table_count", 1)]:
            with self.subTest(field=field):
                rec = x.verify_release(release_fixture())
                rec[field] = value
                with self.assertRaises(b.BackupError):
                    x.verify_record(rec)

    def test_live_credentials_denied(self):
        for name in x.FORBIDDEN:
            with self.subTest(name=name), patch.dict(os.environ, {name: "synthetic"}, clear=True):
                with self.assertRaises(b.BackupError):
                    x.reject_credentials("rehearse")

    def test_credentials_separated(self):
        with patch.dict(os.environ, {s.KEY_SECRET: "synthetic"}, clear=True):
            with self.assertRaises(b.BackupError):
                x.reject_credentials("download")
            x.reject_credentials("rehearse")
        with patch.dict(os.environ, {"GH_TOKEN": "synthetic"}, clear=True):
            with self.assertRaises(b.BackupError):
                x.reject_credentials("rehearse")
            x.reject_credentials("download")

    def test_wrong_container_denied(self):
        with patch.object(b, "PROJECT", "padel_stage_fixture"):
            with self.assertRaises(b.BackupError):
                x.assert_offline(Mock(container="other"), "padel_stage_fixture")

    def test_network_denied(self):
        project = "padel_stage_fixture"
        target = Mock(container="supabase_db_" + project)
        with patch.object(b, "PROJECT", project), patch.object(b, "run", return_value=b'{"bridge":{}}'):
            with self.assertRaises(b.BackupError):
                x.assert_offline(target, project)
            target.query.assert_not_called()

    def test_replica_role_denied(self):
        project = "padel_stage_fixture"
        target = Mock(container="supabase_db_" + project)
        target.query.return_value = "replica"
        with patch.object(b, "PROJECT", project), patch.object(b, "run", return_value=b"{}"):
            with self.assertRaises(b.BackupError):
                x.assert_offline(target, project)


if __name__ == "__main__":
    unittest.main()
