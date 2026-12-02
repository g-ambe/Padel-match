#!/usr/bin/env python3
"""Own disposable network-none PG17 only. No URI/host/backup arguments accepted."""
import json,os,pathlib,subprocess,sys,time,uuid
if len(sys.argv)!=1: raise SystemExit('This runner accepts no arguments or external connections')
ROOT=pathlib.Path(__file__).resolve().parents[4]
HERE=pathlib.Path(__file__).resolve().parent
SG=ROOT/'supabase/maintenance/club-invitations/s3-groups'
D='task08-h52-'+uuid.uuid4().hex[:12]
ENV={k:v for k,v in os.environ.items() if k in ('PATH','HOME','LANG','LC_ALL')}
ENV['DOCKER_HOST']='unix:///var/run/docker.sock'
def run(args,**kw): return subprocess.run(args,env=ENV,check=True,text=True,**kw)
def docker(*a,**kw): return run(['docker','--host=unix:///var/run/docker.sock',*a],**kw)
def psql(sql,check=True):
 p=subprocess.run(['docker','--host=unix:///var/run/docker.sock','exec','-i',D,'psql','-X','-U','postgres','-d','postgres','-qAt','-v','ON_ERROR_STOP=1','-v','VERBOSITY=verbose'],env=ENV,input=sql,text=True,capture_output=True,timeout=30)
 if check and p.returncode: raise RuntimeError(p.stderr[-1600:])
 return p
uid=lambda n:'30000000-0000-4000-8000-'+str(n).zfill(12)
user,target=uid(6),uid(106)
def hold(sql,actor):
 p=subprocess.Popen(['docker','--host=unix:///var/run/docker.sock','exec','-i',D,'psql','-X','-U','postgres','-d','postgres','-qAt','-v','ON_ERROR_STOP=1'],env=ENV,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
 p.stdin.write("BEGIN; SET LOCAL request.jwt.claim.sub='%s'; %s; \\echo READY\n"%(actor,sql));p.stdin.flush()
 lines=[]
 while True:
  line=p.stdout.readline()
  if 'READY' in line:return p,''.join(lines).strip()
  if not line:raise RuntimeError('holder failed: '+p.stderr.read()[-1200:])
  lines.append(line)
def finish(p):
 p.stdin.write('COMMIT;\n\\q\n');p.stdin.flush();p.stdin.close();p.stdin=None
 _,err=p.communicate(timeout=15)
 if p.returncode:raise RuntimeError(err[-1200:])
def snapshot():
 # Full synthetic rows of all affected tables; other DB data is outside this probe.
 tables=['public.club_members','public.player_profiles','public.player_profile_link_requests','public.player_profile_merges','profile_link_private.merge_changes','public.notifications','public.player_profile_private','public.profile_media_objects','public.profile_media_operations','public.profile_media_attempts','public.events','public.event_participants','public.rounds','public.matches','public.match_players','public.match_results','public.friendly_match_operations','public.official_events','public.official_matches','public.event_team_matches','public.join_requests','public.player_stats','supabase_migrations.schema_migrations']
 q='select md5(jsonb_build_array('+','.join("(select coalesce(jsonb_agg(to_jsonb(t) order by to_jsonb(t)::text),'[]'::jsonb) from %s t)"%t for t in tables)+')::text);'
 return psql(q).stdout.strip()
def catalog():
 q="""select md5(jsonb_build_array(
 (select coalesce(jsonb_agg(jsonb_build_array(p.oid::text,md5(p.prosrc),p.proacl::text,p.proowner::text,p.proconfig::text) order by p.oid),'[]'::jsonb) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','profile_link_private','group_read_private')),
 (select coalesce(jsonb_agg(jsonb_build_array(c.oid::text,c.relname,c.relacl::text,c.relrowsecurity) order by c.oid),'[]'::jsonb) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname in ('public','profile_link_private','group_read_private')),
 (select coalesce(jsonb_agg(jsonb_build_array(t.oid::text,pg_get_triggerdef(t.oid)) order by t.oid),'[]'::jsonb) from pg_trigger t join pg_class c on c.oid=t.tgrelid join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and not t.tgisinternal),
 (select coalesce(jsonb_agg(to_jsonb(p) order by p.oid),'[]'::jsonb) from pg_policy p join pg_class c on c.oid=p.polrelid join pg_namespace n on n.oid=c.relnamespace where n.nspname='public')
 )::text);"""
 return psql(q).stdout.strip()
def timed(sql,actor):
 t=time.monotonic();p=psql("BEGIN; SET LOCAL lock_timeout='250ms'; SET LOCAL request.jwt.claim.sub='%s'; %s; COMMIT;"%(actor,sql),False)
 if not p.returncode or '55P03' not in p.stderr:raise RuntimeError('expected 55P03: '+p.stderr[-1300:])
 return round(time.monotonic()-t,3)
def setup(n):
 club,mem,admin,src=uid(n),uid(n+1),uid(1),uid(n+2)
 psql("insert into clubs(id,name,owner_id,visibility) values('%s','架空', '%s','public');insert into club_members(club_id,player_profile_id,role) values('%s','%s','main_admin');insert into player_profiles(id,display_name) values('%s','架空');insert into club_members(id,club_id,player_profile_id,role) values('%s','%s','%s','member');"%(club,admin,club,uid(101),src,mem,club,src))
 link=psql("set request.jwt.claim.sub='%s';select public.request_player_profile_link('%s','%s','%s');"%(admin,club,mem,user)).stdout.strip()
 pv=json.loads(psql("set request.jwt.claim.sub='%s';select public.get_player_profile_link_request('%s');"%(user,link)).stdout)
 return "select public.review_player_profile_link_named('%s','%s','架空本人',null,false)"%(link,pv['review_token'])
def image(n): return "select public.prepare_profile_image('%s','%s',0,'upload',public.profile_media_attempt(),repeat('a',64))"%(target,uid(n))
def score(n):
 ev,rnd,ma=uid(n),uid(n+1),uid(n+2);club=uid(600)
 sql="insert into events(id,club_id,name,court_count,event_mode,status,created_by_auth_user_id) values('%s','%s','架空試合',1,'auto','active','%s');insert into rounds(id,event_id,round_number) values('%s','%s',1);insert into matches(id,event_id,round_id,court_number,completed) values('%s','%s','%s',1,false);"%(ev,club,uid(1),rnd,ev,ma,ev,rnd)
 for i in range(4):sql+="insert into event_participants(id,event_id,guest_name,status,participant_type) values('%s','%s','架空','active','guest');insert into match_players(match_id,participant_id,team) values('%s','%s','%s');"%(uid(n+3+i),ev,ma,uid(n+3+i),'A' if i<2 else 'B')
 psql(sql);players=psql("select lineup_private.players('%s')"%ma).stdout.strip().replace("'","''");old=psql("select lineup_private.score('%s')"%ma).stdout.strip().replace("'","''")
 return "select public.save_friendly_match_score('%s','%s',0,'%s'::jsonb,'%s'::jsonb,6,3,'%s')"%(ev,ma,players,old,uid(n+9)),ma
created=False
try:
 baseline=run(['node',str(HERE/'capture-fixture.cjs')],cwd=ROOT,capture_output=True).stdout
 docker('run','-d','--pull=never','--network','none','--name',D,'--tmpfs','/var/lib/postgresql/data:rw,size=512m','-e','POSTGRES_PASSWORD=synthetic-only','postgres:17-alpine',capture_output=True);created=True
 inspect=json.loads(docker('inspect',D,capture_output=True).stdout)[0]
 if inspect['HostConfig']['NetworkMode']!='none' or inspect['Mounts'] or inspect['Config']['Image']!='postgres:17-alpine':raise RuntimeError('not an isolated disposable database')
 for _ in range(80):
  if psql('select 1',False).returncode==0:break
  time.sleep(.25)
 else:raise RuntimeError('local DB did not start')
 psql(baseline)
 psql((ROOT/'supabase/migrations/0041_atomic_round_lineups.sql').read_text())
 s3=(SG/'02_stage_bridge_review_revision_CANDIDATE.sql').read_text();choice=(SG/'04_stage_guarded_choice_CANDIDATE.sql').read_text();h52=(SG/'03_stage_h52_review_CANDIDATE.sql').read_text()
 if not choice.endswith((SG/'01_public_choice_CANDIDATE.sql').read_text()):raise RuntimeError('guarded choice differs from original body')
 # Direct autocommit must fail after the ON COMMIT DROP temp table disappears.
 pre=psql("select md5(prosrc)||'|'||coalesce(proacl::text,'') from pg_proc where oid='public.review_player_profile_link(uuid,text,text)'::regprocedure").stdout
 raw=psql("set padel.s1_isolated_rehearsal='s0-restored-offline';\n"+s3,False)
 if not raw.returncode or 'S3 explicit transaction required' not in raw.stderr:raise RuntimeError('autocommit guard failed')
 if psql("select md5(prosrc)||'|'||coalesce(proacl::text,'') from pg_proc where oid='public.review_player_profile_link(uuid,text,text)'::regprocedure").stdout!=pre:raise RuntimeError('autocommit changed function')
 for sql,marker in [(choice,'S3 choice explicit transaction required'),(h52,'H52 requires isolated S1/S2/S3 prerequisites')]:
  raw=psql("set padel.s1_isolated_rehearsal='s0-restored-offline';\n"+sql,False)
  if not raw.returncode or marker not in raw.stderr:raise RuntimeError('standalone candidate guard failed: '+raw.stderr[-800:])
 print('PASS autocommit rejected before candidate DDL',flush=True)
 parts=s3+'\n'+choice+'\n'+h52
 # Fault in same connection: ON_ERROR_STOP closes uncommitted session and rolls back.
 before=snapshot();before_catalog=catalog();failure=psql("BEGIN; SET LOCAL padel.s1_isolated_rehearsal='s0-restored-offline';\n"+parts+"\nselect 1/0; COMMIT;",False)
 if not failure.returncode or '22012' not in failure.stderr:raise RuntimeError('fault injection did not fail as intended')
 if snapshot()!=before or catalog()!=before_catalog or psql("select md5(prosrc)||'|'||coalesce(proacl::text,'') from pg_proc where oid='public.review_player_profile_link(uuid,text,text)'::regprocedure").stdout!=pre:raise RuntimeError('fault left changes')
 if psql("select to_regprocedure('profile_link_private.review_player_profile_link_original(uuid,text,text)') is null").stdout.strip()!='t':raise RuntimeError('fault left helper')
 print('PASS injected failure rolled back DDL, ACL and affected rows',flush=True)
 # Commit candidate only inside this isolated throwaway DB to allow independent sessions.
 psql("BEGIN; SET LOCAL padel.s1_isolated_rehearsal='s0-restored-offline';\n"+parts+'\nCOMMIT;')
 for i,kind in enumerate(('image-first','merge-first-image','score-first','merge-first-score')):
  merge=setup(1100+i*20)
  if 'image' in kind: op,actor,match=image(1500+i),user,None
  else:
   op,match=score(1600+i*20);actor=uid(1)
  h,held_result=hold(op,actor) if kind in ('image-first','score-first') else hold(merge,user)
  prior=snapshot();elapsed=timed(merge,user) if kind in ('image-first','score-first') else timed(op,actor)
  if snapshot()!=prior:raise RuntimeError(kind+' modified affected rows after timeout')
  finish(h)
  retry=psql("set request.jwt.claim.sub='%s'; %s;"%((user,merge) if kind in ('image-first','score-first') else (actor,op))).stdout
  if 'score' in kind and kind=='merge-first-score':
   again=psql("set request.jwt.claim.sub='%s'; %s;"%(actor,op)).stdout
   if json.loads(retry)!=json.loads(again):raise RuntimeError('score operation-id retry differs')
  if 'score' in kind and kind=='score-first':
   again=psql("set request.jwt.claim.sub='%s'; %s;"%(actor,op)).stdout
   if json.loads(again)!=json.loads(held_result):raise RuntimeError('score operation-id retry differs')
  if match and psql("select score_a||':'||score_b from match_results where match_id='%s'"%match).stdout.strip()!='6:3':raise RuntimeError('score value not preserved')
  if 'image' in kind:
   again=psql("set request.jwt.claim.sub='%s'; %s;"%(actor,op)).stdout
   expected=held_result if kind=='image-first' else retry
   if json.loads(again)!=json.loads(expected):raise RuntimeError('image operation-id retry differs')
   psql("update profile_media_operations set status='aborted' where status='pending'")
  print('PASS %s: timeout %.3fs; full affected rows unchanged; retry succeeded'%(kind,elapsed),flush=True)
 print('PASS isolated H52 runner and concurrency probes',flush=True)
finally:
 if created:
  subprocess.run(['docker','--host=unix:///var/run/docker.sock','rm','-f',D],env=ENV,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
  if subprocess.run(['docker','--host=unix:///var/run/docker.sock','inspect',D],env=ENV,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL).returncode==0:raise RuntimeError('synthetic DB cleanup failed')
  print('PASS disposable container deleted',flush=True)
