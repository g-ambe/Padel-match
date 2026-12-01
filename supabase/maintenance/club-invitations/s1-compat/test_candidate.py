"""Synthetic-only legacy cutover candidate test. No network, no live DB."""
import os, pathlib, subprocess, time, uuid

D=['docker','--host=unix:///var/run/docker.sock']
name='padel-s1-synthetic-'+uuid.uuid4().hex[:12]
started=False
env={k:v for k,v in os.environ.items() if k not in ('DOCKER_HOST','DOCKER_CONTEXT','DOCKER_TLS','DOCKER_TLS_VERIFY','DOCKER_CERT_PATH')}
def docker(*args, **kw): return subprocess.run(D+list(args),env=env,check=True,text=True,capture_output=True,**kw)
def sql(s):
 try: return docker('exec','-i',name,'psql','-X','-qAt','-U','postgres','-v','ON_ERROR_STOP=1',input=s).stdout.strip()
 except subprocess.CalledProcessError as e:
  if s != 'select 1;': print(e.stderr)
  raise
try:
 docker('run','--pull=never','-d','--name',name,'--network','none','--tmpfs','/var/lib/postgresql/data:rw,size=128m','-e','POSTGRES_PASSWORD=synthetic','postgres:17-alpine')
 started=True
 for _ in range(100):
  try:
   if sql('select 1;')=='1':
    time.sleep(2)
    if sql('select 1;')=='1':break
  except subprocess.CalledProcessError:time.sleep(.2)
 else:raise RuntimeError('synthetic postgres unavailable')
 sql('''CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role;
 CREATE SCHEMA security_private; CREATE SCHEMA lineup_private;
 GRANT USAGE ON SCHEMA security_private TO authenticated;
 CREATE TABLE public.events(id uuid primary key,event_mode text);
 INSERT INTO public.events VALUES ('00000000-0000-4000-8000-000000000001','manual'),('00000000-0000-4000-8000-000000000002','auto');
 CREATE TABLE public.matches(id uuid primary key,event_id uuid); INSERT INTO public.matches VALUES ('00000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-000000000002');
 CREATE TABLE public.synthetic_log(kind text);
 CREATE FUNCTION security_private.can_operate_event(uuid,boolean) RETURNS boolean LANGUAGE sql AS $$SELECT current_setting('test.allowed',true)='yes'$$;
 CREATE FUNCTION security_private.create_round(uuid,integer,jsonb,uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER AS $$BEGIN INSERT INTO public.synthetic_log VALUES ('create'); RETURN '{"created":true}'::jsonb; END$$;
 CREATE FUNCTION security_private.delete_match(uuid,uuid,uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER AS $$BEGIN INSERT INTO public.synthetic_log VALUES ('delete'); RETURN '{"deleted":true}'::jsonb; END$$;
 REVOKE ALL ON FUNCTION security_private.create_round(uuid,integer,jsonb,uuid),security_private.delete_match(uuid,uuid,uuid) FROM PUBLIC;
 GRANT EXECUTE ON FUNCTION security_private.create_round(uuid,integer,jsonb,uuid),security_private.delete_match(uuid,uuid,uuid) TO authenticated;
 CREATE FUNCTION public.create_friendly_round(uuid,integer,jsonb,uuid) RETURNS jsonb LANGUAGE sql AS $$SELECT security_private.create_round($1,$2,$3,$4)$$;
 CREATE FUNCTION public.delete_friendly_match(uuid,uuid,uuid) RETURNS jsonb LANGUAGE sql AS $$SELECT security_private.delete_match($1,$2,$3)$$;
 ''')
 hashes=sql("SELECT md5(pg_get_functiondef('security_private.create_round(uuid,integer,jsonb,uuid)'::regprocedure))||' '||md5(pg_get_functiondef('security_private.delete_match(uuid,uuid,uuid)'::regprocedure));").split()
 candidate=(pathlib.Path(__file__).parent/'01_legacy_cutover_CANDIDATE.sql').read_text().replace('4bb464014f9e4148bbcf8c1f05494c09',hashes[0]).replace('a1020d260a5e0695542b1f6f47ebe8be',hashes[1])
 sql('BEGIN;'+candidate+'COMMIT;')
 sql("""DO $$BEGIN
  ASSERT has_function_privilege('authenticated','security_private.create_round(uuid,integer,jsonb,uuid)','execute');
  ASSERT NOT has_function_privilege('anon','security_private.create_round(uuid,integer,jsonb,uuid)','execute');
  ASSERT NOT has_function_privilege('service_role','security_private.create_round(uuid,integer,jsonb,uuid)','execute');
  ASSERT NOT has_function_privilege('authenticated','security_private.create_round_s1_legacy(uuid,integer,jsonb,uuid)','execute');
  ASSERT NOT has_function_privilege('authenticated','security_private.delete_match_s1_legacy(uuid,uuid,uuid)','execute');
 END$$;""")
 sql('''SET ROLE authenticated; SET test.allowed='yes';
 SELECT public.create_friendly_round('00000000-0000-4000-8000-000000000001',1,'[]','00000000-0000-4000-8000-000000000003');
 DO $$BEGIN
  BEGIN PERFORM public.create_friendly_round('00000000-0000-4000-8000-000000000002',1,'[]','00000000-0000-4000-8000-000000000003'); RAISE EXCEPTION 'auto accepted'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN PERFORM security_private.delete_match('00000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-000000000003'); RAISE EXCEPTION 'delete accepted'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN PERFORM security_private.delete_match('00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-000000000003'); RAISE EXCEPTION 'cross-event delete'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN PERFORM security_private.create_round_s1_legacy('00000000-0000-4000-8000-000000000002',1,'[]','00000000-0000-4000-8000-000000000003'); RAISE EXCEPTION 'legacy bypass'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 END$$;
 SET test.allowed='no'; DO $$BEGIN BEGIN PERFORM security_private.create_round('00000000-0000-4000-8000-000000000001',1,'[]','00000000-0000-4000-8000-000000000003'); RAISE EXCEPTION 'unauthorized'; EXCEPTION WHEN insufficient_privilege THEN NULL; END; END$$;
 RESET ROLE; DO $$BEGIN ASSERT (SELECT count(*) FROM public.synthetic_log)=1; END$$;''')
 # The same event row is locked by the cutover path; conflict times out unchanged.
 locker=subprocess.Popen(D+['exec','-i',name,'psql','-X','-qAt','-U','postgres','-v','ON_ERROR_STOP=1'],env=env,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
 try:
  locker.stdin.write("BEGIN; SELECT 1 FROM public.events WHERE id='00000000-0000-4000-8000-000000000002' FOR UPDATE; SELECT pg_sleep(3); COMMIT;\n");locker.stdin.close()
  assert locker.stdout.readline().strip()=='1', 'event lock was not acquired'
  result=subprocess.run(D+['exec','-i',name,'psql','-X','-qAt','-U','postgres','-v','ON_ERROR_STOP=1'],env=env,text=True,capture_output=True,input="SET ROLE authenticated; SET test.allowed='yes'; SET lock_timeout='200ms'; SELECT security_private.delete_match('00000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-000000000003');")
  assert result.returncode and 'lock timeout' in result.stderr, 'same-event lock was not enforced'
 finally:
  locker.wait(timeout=10)
 assert sql('SELECT count(*) FROM public.synthetic_log;')=='1'
 # S2/S3 metadata gate must run on a minimal schema without inventing missing objects.
 import json
 probe=(pathlib.Path(__file__).parent.parent/'23_s2_s3_isolated_preflight.sql').read_text()
 report=json.loads(sql(probe))
 assert not report['s2']['private_profile'] and not report['s2']['facility_selection']
 assert not report['s3']['members'] and not report['s3']['public_directory']
 print('PASS synthetic manual forwarding, auto rejection, direct bypass, unauthorized, lock contention, unchanged rows and S2/S3 preflight')
finally:
 if started:
  docker('rm','-f','-v',name)
  assert not docker('ps','-a','--filter','name=^/'+name+'$','--format','{{.Names}}').stdout.strip(), 'synthetic container cleanup failed'
