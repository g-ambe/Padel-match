"""Real synthetic DB only: Stage adapter with actual dump/GPG/restore engine."""
import hashlib
import json
import os
import secrets
import shutil
import tempfile
import time
import unittest
import uuid
from pathlib import Path
from unittest.mock import patch

import cloud_backup as b
import cloud_connection_probe as p
import stage_backup as s
from test_cloud_backup_snapshot import SEED


class StageSnapshotTests(unittest.TestCase):
    def test_stage_adapter_real_roundtrip(self):
        # Only synthetic localhost Docker sockets. Neither source nor destination
        # is a Supabase cloud project. No credential or cloud API is necessary.
        name="padel-backup-test-stage-"+uuid.uuid4().hex[:12]
        def start(container):
            b.run(b.DOCKER+["run","--detach","--network","none","--env","POSTGRES_HOST_AUTH_METHOD=trust","--name",container,p.POSTGRES_IMAGE],phase="synthetic_db_start")
            for _ in range(120):
                try:
                    b.run(b.DOCKER+["exec",container,"pg_isready","-h","127.0.0.1","-U","postgres"],phase="synthetic_ready",timeout=5)
                    return
                except b.BackupError:
                    time.sleep(0.5)
            self.fail("synthetic database not ready")
        def sql(container, statement):
            return b.run(b.DOCKER+["exec","--interactive",container,"psql","-X","-qAt","-U","postgres","-v","ON_ERROR_STOP=1"],phase="synthetic_sql",data=statement.encode())
        try:
            start(name)
            sql(name,SEED+"""
ALTER TABLE supabase_migrations.schema_migrations ADD COLUMN name text;
TRUNCATE supabase_migrations.schema_migrations;
INSERT INTO supabase_migrations.schema_migrations(version,name,statements)
SELECT 'synthetic-'||lpad(n::text,3,'0'),'fixture',ARRAY['-- synthetic'] FROM generate_series(1,74) n;
""")
            baseline=json.loads(sql(name,s.HISTORY))["hash"]
            env={"PGHOST":"/var/run/postgresql","PGPORT":"5432","PGUSER":"postgres","PGDATABASE":"postgres","PGPASSWORD":"synthetic-only"}
            prefix=b.DOCKER+["exec","--interactive"]
            for key in (*env,"PGOPTIONS"):
                prefix+=["--env",key]
            prefix+=[name]
            with tempfile.TemporaryDirectory(prefix="padel-stage-fixture-") as tmp:
                root=Path(tmp)
                capture=root/"capture"
                restored=root/"restored"
                restored.mkdir(mode=0o700)
                secret=secrets.token_urlsafe(48)
                synthetic_url="postgresql://postgres:fake@db."+s.STAGE+".supabase.co/postgres"
                with patch.dict(os.environ,{"RUNNER_TEMP":str(root),"PADEL_BACKUP_WORKDIR":str(capture),"SUPABASE_DB_URL":synthetic_url,"PADEL_BACKUP_PASSPHRASE":secret}), patch.object(p,"PROJECT_REF",s.STAGE), patch.object(s,"BASELINE",baseline), patch.object(p,"custom_ca_file",return_value="/synthetic-ca"), patch.object(s,"stage_connection",return_value=env), patch.object(b,"source_prefix",return_value=prefix):
                    result=s.create()
                    self.assertTrue(result["dump_encrypted"])
                    self.assertEqual({x.name for x in capture.iterdir()},{"backup.tar.gpg","record.json"})
                    record=s.check_archive(capture)
                    self.assertEqual(record["project_ref"],s.STAGE)
                    self.assertEqual(record["sha256"],hashlib.sha256((capture/"backup.tar.gpg").read_bytes()).hexdigest())
                    for file in ("backup.tar.gpg","record.json"):
                        shutil.copyfile(capture/file,restored/file)
                    created=[]
                    def synthetic_destination(_root):
                        container="supabase_db_"+b.PROJECT
                        created.append(container)
                        start(container)
                        sql(container,"CREATE ROLE anon NOLOGIN;CREATE ROLE authenticated NOLOGIN;CREATE ROLE service_role NOLOGIN BYPASSRLS;ALTER ROLE anon SET statement_timeout='3s';")
                        networks=json.loads(b.run(b.DOCKER+["inspect",container,"--format","{{json .NetworkSettings.Networks}}"],phase="synthetic_network_check"))
                        self.assertTrue(not networks or set(networks)=={"none"})
                        return b.LocalRestore(container,user="postgres")
                    actual_restore=b.restore_files
                    def verify(target,files,manifest):
                        result=actual_restore(target,files,manifest)
                        self.assertEqual(target.query("SELECT to_json(count(*)) FROM supabase_migrations.schema_migrations"),74)
                        self.assertEqual(target.query("SELECT to_json(display_name) FROM public.player_profiles"),"合成選手")
                        return result
                    with patch.dict(os.environ,{"PADEL_BACKUP_WORKDIR":str(restored)}), patch.object(b,"start_isolated_database",side_effect=synthetic_destination), patch.object(b,"restore_files",side_effect=verify), patch.object(b,"PROJECT",b.PROJECT):
                        result=s.restore()
                        self.assertTrue(result["restore_verified"])
                        self.assertEqual(result["sha256"],record["sha256"])
                        self.assertEqual(result["project_ref"],s.STAGE)
                        self.assertFalse(s.project_objects("container",b.PROJECT))
                        self.assertFalse(s.project_objects("volume",b.PROJECT))
                    self.assertEqual({x.name for x in restored.iterdir()},{"backup.tar.gpg","record.json","verification.json"})
                    self.assertTrue(created)
        finally:
            if name in s.docker_names("container"):
                b.run(b.DOCKER+["rm","-f","-v",name],phase="synthetic_source_cleanup")

    def test_actual_local_supabase_start_and_cleanup(self):
        # Exercise the real Stage restore startup path separately from the
        # synthetic dump fixture, without loading real or synthetic Auth rows.
        project="padel_stage_backup_restore_"+uuid.uuid4().hex
        with tempfile.TemporaryDirectory(prefix="padel-stage-startup-") as tmp, patch.object(b,"PROJECT",project):
            self.assertFalse(any(s.project_objects(k,project) for k in ("container","volume","network")))
            try:
                target=b.start_isolated_database(Path(tmp))
                self.assertEqual(target.container,"supabase_db_"+project)
                self.assertEqual(target.query("SELECT to_json(current_setting('server_version_num')::int / 10000)"),17)
                networks=json.loads(b.run(b.DOCKER+["inspect",target.container,"--format","{{json .NetworkSettings.Networks}}"],phase="synthetic_isolated_network"))
                self.assertFalse(networks)
            finally:
                s.cleanup(project)
            self.assertFalse(any(s.project_objects(k,project) for k in ("container","volume","network")))


if __name__=="__main__":
    unittest.main()
