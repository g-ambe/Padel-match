"""No real connection, credentials or backup artifacts."""
import hashlib
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import cloud_backup as b
import cloud_connection_probe as p
import stage_backup as s


class StageGuardTests(unittest.TestCase):
    def setUp(self):
        self.ref = p.PROJECT_REF
        self.env = patch.dict(os.environ, {}, clear=True)
        self.env.start()
        self.addCleanup(self.env.stop)
        self.addCleanup(setattr,p,"PROJECT_REF",self.ref)

    def test_stage_only_and_no_fallback(self):
        with patch.dict(os.environ,{"SUPABASE_DB_URL":"fake-production"}):
            with self.assertRaises(b.BackupError):
                s.configure("create")
        os.environ[s.DB_SECRET]="postgresql://postgres.synthetic:fake@aws-1-ap-northeast-1.pooler.supabase.com/postgres"
        os.environ[s.KEY_SECRET]="synthetic-key"
        s.configure("create")
        self.assertEqual(p.PROJECT_REF,s.STAGE)
        self.assertNotIn(s.DB_SECRET,os.environ)
        self.assertNotIn(s.KEY_SECRET,os.environ)
        self.assertEqual(os.environ["PADEL_BACKUP_PASSPHRASE"],"synthetic-key")

    def test_urls(self):
        p.PROJECT_REF=s.STAGE
        direct=f"postgresql://postgres:fake@db.{s.STAGE}.supabase.co:5432/postgres?sslmode=disable"
        pool=f"postgresql://postgres.{s.STAGE}:fake@aws-1-ap-northeast-1.pooler.supabase.com:5432/postgres"
        for url in (direct,pool):
            self.assertEqual(s.stage_connection(url)["PGSSLMODE"],"verify-full")
        for url in (direct.replace(s.STAGE,s.PROD),pool.replace(s.STAGE,s.PROD),pool.replace(":5432",":6543"),pool.replace("ap-northeast-1","us-east-1"),direct.replace("supabase.co","example.test"),""):
            with self.subTest(url=url),self.assertRaises((b.BackupError,p.ProbeError)):
                s.stage_connection(url)

    def test_history(self):
        class Snapshot:
            def query(self, sql):
                return self.result
        snapshot=Snapshot()
        snapshot.result={"count":74,"hash":s.BASELINE,"read_only":"on"}
        s.verify_history(snapshot)
        for key,value in (("count",75),("hash","different"),("read_only","off")):
            with self.subTest(key=key):
                snapshot.result={"count":74,"hash":s.BASELINE,"read_only":"on",key:value}
                with self.assertRaises(b.BackupError):
                    s.verify_history(snapshot)

    def test_archive_and_release_guard(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            (root/"backup.tar.gpg").write_bytes(b"synthetic")
            record={"project_ref":s.STAGE,"server_major":17,"sha256":hashlib.sha256(b"synthetic").hexdigest()}
            (root/"record.json").write_text(json.dumps(record))
            self.assertEqual(s.check_archive(root),record)
            stored=dict(record,backup_source_sha="a"*40,synthetic_only=False,backup_tag=s.TAG+"1-1")
            release={"draft":True,"target_commitish":"main","tag_name":s.TAG+"1-1","name":s.release_title("1",False),"body":"test\n\n"+json.dumps(stored)}
            self.assertEqual(s.release_record(release),stored)
            self.assertEqual(s.release_record({**release,"tag_name":"untagged-"+"f"*20}),stored)
            for bad in ({**release,"draft":False},{**release,"target_commitish":"a"*40},{**release,"tag_name":"db-backup-1-1"},{**release,"body":"test\n\n"+json.dumps({**stored,"project_ref":s.PROD})},{**release,"body":"test\n\n"+json.dumps({**stored,"synthetic_only":True})}):
                with self.assertRaises(b.BackupError):
                    s.release_record(bad)
            (root/"record.json").write_text(json.dumps({**record,"project_ref":s.PROD}))
            with self.assertRaises(b.BackupError):
                s.check_archive(root)
            (root/"record.json").write_text(json.dumps(record))
            (root/"backup.tar.gpg").write_bytes(b"tampered")
            with self.assertRaises(b.BackupError):
                s.check_archive(root)

    def test_storage_target_is_main_and_source_sha_is_separate(self):
        with tempfile.TemporaryDirectory() as tmp,patch.dict(os.environ,{"GITHUB_RUN_ID":"12","GITHUB_RUN_ATTEMPT":"1","BACKUP_SOURCE_SHA":"a"*40}):
            root=Path(tmp)
            payload=b"dummy"
            (root/"backup.tar.gpg").write_bytes(payload)
            (root/"record.json").write_text(json.dumps({"project_ref":s.STAGE,"server_major":17,"sha256":hashlib.sha256(payload).hexdigest()}))
            def create(path,method,body):
                self.assertEqual(path,"/releases")
                self.assertEqual(method,"POST")
                self.assertEqual(body["target_commitish"],"main")
                self.assertTrue(body["draft"])
                self.assertEqual(s.release_record(body,synthetic=True)["backup_source_sha"],"a"*40)
                with self.assertRaises(b.BackupError):
                    s.release_record(body)
                return dict(body,id=3)
            with patch.object(b,"api",side_effect=create),patch.object(b,"github",return_value=b'{"id":4,"name":"backup.tar.gpg","state":"uploaded"}'):
                self.assertEqual(s.publish_archive(root,synthetic=True)["asset_id"],4)

    def test_storage_refuses_other_run_source_and_asset(self):
        record={"project_ref":s.STAGE,"server_major":17,"sha256":"b"*64,"backup_source_sha":"a"*40,"synthetic_only":False,"backup_tag":s.TAG+"12-1"}
        release={"id":3,"draft":True,"target_commitish":"main","tag_name":"untagged-"+"f"*20,"name":s.release_title("12",False),"body":"test\n\n"+json.dumps(record),"assets":[{"id":4,"name":"backup.tar.gpg","state":"uploaded"}]}
        env={"GITHUB_RUN_ID":"12","BACKUP_SOURCE_SHA":"a"*40,"BACKUP_RELEASE_ID":"3","BACKUP_ASSET_ID":"4","BACKUP_SHA256":"b"*64}
        with patch.dict(os.environ,env),patch.object(b,"api",return_value=release):
            self.assertEqual(s.checked_release()[1],record)
            for key,value in (("BACKUP_SOURCE_SHA","c"*40),("BACKUP_ASSET_ID","5"),("GITHUB_RUN_ID","13"),("BACKUP_SHA256","d"*64)):
                with self.subTest(key=key),patch.dict(os.environ,{key:value}),self.assertRaises(b.BackupError):
                    s.checked_release()

    def test_draft_tag_normalized_after_patch(self):
        record={"project_ref":s.STAGE,"server_major":17,"sha256":"b"*64,"backup_source_sha":"a"*40,"synthetic_only":True,"backup_tag":s.PROBE_TAG+"12-1"}
        release={"id":3,"draft":True,"target_commitish":"main","tag_name":record["backup_tag"],"name":s.release_title("12",True),"body":"test\n\n保管試験：未完了\n\n"+json.dumps(record),"assets":[{"id":4,"name":"backup.tar.gpg","state":"uploaded"}]}
        def update(path,method,body):
            self.assertEqual((path,method),("/releases/3","PATCH"))
            self.assertIs(body["draft"],True)
            return {**release,**body,"tag_name":"untagged-"+"f"*20}
        with patch.object(b,"api",side_effect=update):
            result=s.update_draft(release,record,status="成功（架空ファイルのみ）",synthetic=True)
            self.assertEqual(result["tag_name"],"untagged-"+"f"*20)
            self.assertEqual(s.release_record(result,synthetic=True),record)
        # Internal placeholder is never a substitute for the immutable logical
        # identity. Reject wrong kind, published, title or unrelated real tag.
        for bad in ({**result,"draft":False},{**result,"name":"other"},
                    {**result,"tag_name":"unrelated"},{"id":3,**result,"body":"test\n\n"+json.dumps({**record,"backup_tag":s.TAG+"12-1"})}):
            with self.assertRaises(b.BackupError):
                s.release_record(bad,synthetic=True)

    def test_probe_refuses_db_credentials(self):
        with patch.dict(os.environ,{"SUPABASE_DB_URL":"not-a-real-secret"}),patch.object(s,"publish_archive") as publish:
            with self.assertRaises(b.BackupError):
                s.storage_probe()
            publish.assert_not_called()

    def test_restore_directory_must_be_private_and_empty_of_other_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            for name in ("backup.tar.gpg","record.json"):
                (root/name).write_bytes(b"fake")
            s.validate_restore_root(root)
            (root/"unrelated.txt").write_text("do not delete")
            with self.assertRaises(b.BackupError):
                s.validate_restore_root(root)
            self.assertTrue((root/"unrelated.txt").exists())
            (root/"unrelated.txt").unlink()
            (root/"record.json").unlink()
            (root/"record.json").symlink_to(root/"backup.tar.gpg")
            with self.assertRaises(b.BackupError):
                s.validate_restore_root(root)


    def test_cli_v3_project_id_is_not_truncated(self):
        ids={s.new_restore_project() for _ in range(100)}
        self.assertEqual(len(ids),100)
        for project in ids:
            self.assertRegex(project,r"^padel_stage_[0-9a-f]{24}$")
            self.assertLessEqual(len(project),40)

    def test_cli_project_id_pinned_and_restored(self):
        with patch.dict(os.environ,{"SUPABASE_PROJECT_ID":"other-local-project"}), patch.object(b,"PROJECT","padel_stage_"+"0"*24), patch.object(b,"start_isolated_database",side_effect=lambda root: os.environ["SUPABASE_PROJECT_ID"]):
            self.assertEqual(s.start_stage_isolated_database(Path("/synthetic")),b.PROJECT)
            self.assertEqual(os.environ["SUPABASE_PROJECT_ID"],"other-local-project")
        with patch.dict(os.environ,{"SUPABASE_EXPERIMENTAL_STACK":"1"}), patch.object(b,"start_isolated_database") as start:
            with self.assertRaises(b.BackupError):
                s.start_stage_isolated_database(Path("/synthetic"))
            start.assert_not_called()

    def test_cleanup_removes_anonymous_volumes_with_containers(self):
        project="synthetic_project"
        name="supabase_db_"+project
        with patch.object(s,"project_objects",side_effect=[[name],[],[],[],[],[]]), patch.object(b,"run") as runner:
            s.cleanup(project)
        self.assertEqual(runner.call_args.args[0][-4:],["rm","-f","-v",name])

    def test_cleanup_retains_ciphertext_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            for name in ("backup.tar.gpg","record.json","backup.tar"):
                (root/name).write_bytes(b"fake")
            (root/"files").mkdir()
            (root/"files"/"data.sql").write_text("fake")
            s.remove_plaintext(root,{"backup.tar.gpg","record.json"})
            self.assertEqual({x.name for x in root.iterdir()},{"backup.tar.gpg","record.json"})


if __name__=="__main__":
    unittest.main()
