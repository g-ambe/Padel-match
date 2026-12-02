"""Real local Auth/PostgREST and held shared-lock reservation preflight checks."""
from pathlib import Path
exec((Path(__file__).parent/'auth-check.py').read_text().split("args={'p_club':club")[0])
exec((Path(__file__).parent/'unregistered.py').read_text().split("status,d=http(R,'/rpc/reserve_club_invite_send'")[0])
def db(sql):
 r=subprocess.run(['docker','--host=unix:///var/run/docker.sock','exec','-i',D,'psql','-X','-U','postgres','-d','postgres','-qAt','-v','ON_ERROR_STOP=1','-f','-'],input=sql,text=True,capture_output=True);assert r.returncode==0,r.stderr;return r.stdout.strip()
def new_ticket():
 m=str(uuid.uuid4());p=str(uuid.uuid4());email='fake-'+uuid.uuid4().hex+'@example.test'
 db("INSERT INTO public.player_profiles(id,display_name) VALUES('%s','仮'); INSERT INTO public.club_members(id,club_id,player_profile_id,role) VALUES('%s','%s','%s','member')"%(p,m,club,p))
 status,r=http(R,'/rpc/check_club_invite_account',{'p_club':club,'p_member':m,'p_email':email},mgr_token);assert status==200 and r.get('status')=='signup_required',(status,r)
 return {'p_actor':mgr,'p_club':club,'p_member':m,'p_email':email,'p_ticket':r['ticket'],'p_operation_id':str(uuid.uuid4())}
used=new_ticket();status,first=http(R,'/rpc/reserve_club_invite_send',used,service);assert status==200 and first.get('status')=='reserved',(status,first)
expired=new_ticket();collision=new_ticket();legacy=new_ticket()
db("UPDATE club_invite_private.lookup_tickets SET expires_at=clock_timestamp()-interval '1 second' WHERE ticket_digest IN (club_invite_private.secret_hash('%s'),club_invite_private.secret_hash('%s')); UPDATE club_invite_private.lookup_tickets SET delivery_digest=NULL WHERE ticket_digest=club_invite_private.secret_hash('%s');"%(used['p_ticket'],expired['p_ticket'],legacy['p_ticket']))
original=db("SELECT encode(request_digest,'hex') FROM club_invite_private.send_attempts WHERE operation_id='%s'"%used['p_operation_id'])
original_actor=db("SELECT encode(actor_binding_digest,'hex') FROM club_invite_private.send_attempts WHERE operation_id='%s'"%used['p_operation_id'])
db("UPDATE club_invite_private.send_attempts SET request_digest=decode(repeat('fe',32),'hex') WHERE operation_id='%s'"%used['p_operation_id'])
before=db("SELECT (SELECT count(*) FROM club_invite_private.send_attempts)||'|'||(SELECT count(*) FROM club_invite_private.invitations)||'|'||(SELECT count(*) FROM club_invite_private.lookup_tickets WHERE consumed_at IS NOT NULL)")
locker=subprocess.Popen(['docker','--host=unix:///var/run/docker.sock','exec','-e','PGAPPNAME=task0802_reserve_lock',D,'psql','-X','-U','postgres','-d','postgres','-qAt','-c',"BEGIN; SELECT profile_link_private.serialize_operations(); SELECT pg_sleep(8); COMMIT;"],stdout=subprocess.DEVNULL,stderr=subprocess.PIPE,text=True)
try:
 for _ in range(60):
  if db("SELECT count(*) FROM pg_stat_activity WHERE application_name='task0802_reserve_lock' AND wait_event='PgSleep'")=='1':break
  time.sleep(.1)
 else:raise AssertionError('lock holder not ready')
 for label,request in [('expired',expired),('wrong-op',{**used,'p_operation_id':str(uuid.uuid4())}),('wrong-fingerprint',used),('collision',{**collision,'p_operation_id':used['p_operation_id']}),('legacy-null',legacy)]:
  start=time.monotonic();status,r=http(R,'/rpc/reserve_club_invite_send',request,service);elapsed=time.monotonic()-start
  assert status==200 and r.get('status') in ('conflict','not_found') and elapsed<2,(label,status,elapsed,r)
 db("UPDATE club_invite_private.send_attempts SET request_digest=decode('%s','hex'),actor_binding_digest=decode(repeat('fd',32),'hex') WHERE operation_id='%s'"%(original,used['p_operation_id']))
 start=time.monotonic();status,denied=http(R,'/rpc/reserve_club_invite_send',used,service);elapsed=time.monotonic()-start
 assert status==200 and denied.get('status')=='conflict' and elapsed<2,(status,elapsed,denied)
 db("UPDATE club_invite_private.send_attempts SET request_digest=decode(repeat('fe',32),'hex'),actor_binding_digest=decode('%s','hex') WHERE operation_id='%s'"%(original_actor,used['p_operation_id']))
 assert db("SELECT (SELECT count(*) FROM club_invite_private.send_attempts)||'|'||(SELECT count(*) FROM club_invite_private.invitations)||'|'||(SELECT count(*) FROM club_invite_private.lookup_tickets WHERE consumed_at IS NOT NULL)")==before
finally:locker.wait(timeout=12)
db("UPDATE club_invite_private.send_attempts SET request_digest=decode('%s','hex') WHERE operation_id='%s'"%(original,used['p_operation_id']))
status,replay=http(R,'/rpc/reserve_club_invite_send',used,service);assert status==200 and replay.get('operation_id')==used['p_operation_id'] and replay.get('invite_id')==first['invite_id'],(status,replay)
print('PASS invalid/expired/colliding/legacy ticket nonwaiting without mutations; exact replay after expiry',flush=True)
# A valid request must recheck after waiting: expiration while blocked cannot
# consume the ticket or reserve a send.
race=new_ticket();db("UPDATE club_invite_private.lookup_tickets SET expires_at=clock_timestamp()+interval '3 seconds' WHERE ticket_digest=club_invite_private.secret_hash('%s')"%race['p_ticket'])
locker=subprocess.Popen(['docker','--host=unix:///var/run/docker.sock','exec','-e','PGAPPNAME=task0802_expiry_lock',D,'psql','-X','-U','postgres','-d','postgres','-qAt','-c',"BEGIN; SELECT profile_link_private.serialize_operations(); SELECT pg_sleep(5); COMMIT;"],stdout=subprocess.DEVNULL,stderr=subprocess.PIPE,text=True)
try:
 for _ in range(60):
  if db("SELECT count(*) FROM pg_stat_activity WHERE application_name='task0802_expiry_lock' AND wait_event='PgSleep'")=='1':break
  time.sleep(.1)
 else:raise AssertionError('expiry lock holder not ready')
 status,result=http(R,'/rpc/reserve_club_invite_send',race,service);assert status==200 and result.get('status')=='conflict',(status,result)
 assert db("SELECT count(*) FROM club_invite_private.send_attempts WHERE operation_id='%s'"%race['p_operation_id'])=='0'
 assert db("SELECT (consumed_at IS NULL)::text FROM club_invite_private.lookup_tickets WHERE ticket_digest=club_invite_private.secret_hash('%s')"%race['p_ticket'])=='true'
finally:locker.wait(timeout=10)
print('PASS ticket expiry while waiting rechecked before mutation',flush=True)
# A valid exact replay may wait for the shared lock and still returns the same
# result even after its lookup ticket has expired.
locker=subprocess.Popen(['docker','--host=unix:///var/run/docker.sock','exec','-e','PGAPPNAME=task0802_replay_lock',D,'psql','-X','-U','postgres','-d','postgres','-qAt','-c',"BEGIN; SELECT profile_link_private.serialize_operations(); SELECT pg_sleep(4); COMMIT;"],stdout=subprocess.DEVNULL,stderr=subprocess.PIPE,text=True)
try:
 for _ in range(60):
  if db("SELECT count(*) FROM pg_stat_activity WHERE application_name='task0802_replay_lock' AND wait_event='PgSleep'")=='1':break
  time.sleep(.1)
 else:raise AssertionError('replay lock fixture not ready')
 start=time.monotonic();status,again=http(R,'/rpc/reserve_club_invite_send',used,service);elapsed=time.monotonic()-start
 assert status==200 and again.get('invite_id')==first['invite_id'] and elapsed>1,(status,again,elapsed)
finally:locker.wait(timeout=8)
print('PASS exact expired-ticket replay waits and returns original reservation',flush=True)
# Stop is queued first; a valid reservation queued behind it must observe OFF.
stoppable=new_ticket();locker=subprocess.Popen(['docker','--host=unix:///var/run/docker.sock','exec','-e','PGAPPNAME=task0802_reserve_gate_lock',D,'psql','-X','-U','postgres','-d','postgres','-qAt','-c',"BEGIN; SELECT profile_link_private.serialize_operations(); SELECT pg_sleep(5); COMMIT;"],stdout=subprocess.DEVNULL,stderr=subprocess.PIPE,text=True);stopper=None
try:
 for _ in range(60):
  if db("SELECT count(*) FROM pg_stat_activity WHERE application_name='task0802_reserve_gate_lock' AND wait_event='PgSleep'")=='1':break
  time.sleep(.1)
 else:raise AssertionError('gate lock fixture not ready')
 stopper=subprocess.Popen(['docker','--host=unix:///var/run/docker.sock','exec','-e','PGAPPNAME=task0802_reserve_stopper',D,'psql','-X','-U','postgres','-d','postgres','-qAt','-c','SELECT club_invite_private.set_operations_enabled(false)'],stdout=subprocess.DEVNULL,stderr=subprocess.PIPE,text=True)
 for _ in range(40):
  if db("SELECT count(*) FROM pg_stat_activity WHERE application_name='task0802_reserve_stopper' AND wait_event='advisory'")=='1':break
  time.sleep(.1)
 else:raise AssertionError('gate stopper did not wait')
 status,result=http(R,'/rpc/reserve_club_invite_send',stoppable,service);assert status==200 and result.get('status')=='unavailable',(status,result)
 assert db("SELECT count(*) FROM club_invite_private.send_attempts WHERE operation_id='%s'"%stoppable['p_operation_id'])=='0'
finally:
 locker.wait(timeout=8)
 if stopper:stopper.wait(timeout=8)
 db('SELECT club_invite_private.set_operations_enabled(true)')
print('PASS stop wins reservation race without consuming or sending',flush=True)
