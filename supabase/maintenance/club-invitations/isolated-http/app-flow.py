"""Real local Auth/PostgREST, app RPC wrappers, mock outbound delivery only."""
from pathlib import Path
H=Path(__file__).parent
fixture=(H/'auth-check.py').read_text();exec(fixture.split("args={'p_club':club")[0])
unregistered=(H/'unregistered.py').read_text();exec(unregistered.split("status,d=http(R,'/rpc/reserve_club_invite_send'")[0])
def node(body):
 body.update({'container':D,'rest':R,'auth':A});env=dict(os.environ,NODE_PATH=str(H.resolve().parents[3]/'node_modules'))
 r=subprocess.run(['node',str(H/'app-flow.cjs')],input=json.dumps(body),text=True,capture_output=True,env=env)
 assert r.returncode==0,r.stderr[-2000:];return json.loads(r.stdout)
sent=node({'mode':'route','service':service,'token':mgr_token,'args':args});assert sent['invite'] and sent['generation']==1
negative={'p_actor':mgr,'p_mode':'manager','p_invite':sent['invite'],'p_generation':sent['generation'],'p_operation_id':str(uuid.uuid4()),'p_kind':'auth_confirmation','p_secret':None,'p_ip_digest':None}
status,unregistered=http(R,'/rpc/reserve_club_invite_resend',negative,service);assert status==200 and unregistered.get('status')!='reserved'
negative['p_actor']=ids[outsider];negative['p_operation_id']=str(uuid.uuid4())
status,other=http(R,'/rpc/reserve_club_invite_resend',negative,service);assert status==200 and other.get('status')!='reserved'
uid=signup(mail)
# Simulate elapsed cooldown only in the disposable synthetic database.
sql="UPDATE club_invite_private.send_attempts SET reserved_at=clock_timestamp()-interval '61 seconds' WHERE invite_id='%s'; UPDATE auth.users SET confirmation_sent_at=clock_timestamp()-interval '61 seconds' WHERE id='%s';"%(sent['invite'],uid)
r=subprocess.run(['docker','--host=unix:///var/run/docker.sock','exec','-i',D,'psql','-X','-U','postgres','-d','postgres','-q','-v','ON_ERROR_STOP=1','-f','-'],input=sql,text=True,capture_output=True);assert r.returncode==0,r.stderr
resend={'p_actor':mgr,'p_mode':'manager','p_invite':sent['invite'],'p_generation':sent['generation'],'p_operation_id':str(uuid.uuid4()),'p_kind':'auth_confirmation','p_secret':None,'p_ip_digest':None}
status,forbidden=http(R,'/rpc/reserve_club_invite_resend',resend,out_token);assert status in (401,403)
status,before=http(M,'/api/v1/messages');before_count=sum(any(t['Address']==mail for t in item['To']) for item in before.get('messages',[]))
confirmation=node({'mode':'confirmation','service':service,'token':mgr_token,'args':resend,'email':mail});assert confirmation['status']=='sent'
status,after=http(M,'/api/v1/messages');after_count=sum(any(t['Address']==mail for t in item['To']) for item in after.get('messages',[]));assert after_count==before_count+1
confirm(mail);status,session=login(mail);assert status==200
negative['p_actor']=mgr;negative['p_operation_id']=str(uuid.uuid4())
status,confirmed=http(R,'/rpc/reserve_club_invite_resend',negative,service);assert status==200 and confirmed.get('status')!='reserved'
print('PASS unregistered / confirmed / outsider confirmation resend denied',flush=True)
print('PASS local Auth confirmation resend / Mailpit / single operation replay / confirmed login',flush=True)
sql="INSERT INTO public.profiles(id,display_name,email) VALUES('%s','本人','%s'); INSERT INTO public.player_profiles(id,linked_auth_user_id,display_name) VALUES('20000000-0000-4000-8000-000000000098','%s','本人');"%(uid,mail,uid)
r=subprocess.run(['docker','--host=unix:///var/run/docker.sock','exec','-i',D,'psql','-X','-U','postgres','-d','postgres','-q','-v','ON_ERROR_STOP=1','-f','-'],input=sql,text=True,capture_output=True);assert r.returncode==0,r.stderr
# Matching email is insufficient: the bearer must be bound before listing.
link_same={'p_invite':sent['invite'],'p_generation':sent['generation'],'p_secret':sent['secret']}
status,unbound=http(R,'/rpc/list_my_club_invites',{},session['access_token']);assert status==200 and not any(i['invite_id']==sent['invite'] for i in unbound.get('invitations',[]))
status,denied=http(R,'/rpc/preview_my_club_invite',{'p_invite':sent['invite'],'p_generation':sent['generation']},session['access_token']);assert status==200 and denied.get('status')=='not_found'
status,denied=http(R,'/rpc/preview_my_club_invite',{'p_invite':sent['invite'],'p_generation':sent['generation']},out_token);assert status==200 and denied.get('status')=='not_found'
status,pv=http(R,'/rpc/preview_club_invite_rebind',link_same,session['access_token']);assert status==200 and pv.get('status')=='ok' and pv.get('club_name'),(status,pv)
bind_same={'p_operation_id':str(uuid.uuid4()),**link_same,'p_consent':True,'p_account_review_token':pv['account_review_token']}
status,bound=http(R,'/rpc/rebind_club_invite',bind_same,session['access_token']);assert status==200 and bound.get('status')=='rebound',(status,bound)
status,replay=http(R,'/rpc/rebind_club_invite',bind_same,session['access_token']);assert status==200 and replay.get('status')=='rebound',(status,replay)
status,stale=http(R,'/rpc/preview_club_invite_rebind',link_same,session['access_token']);assert status==200 and stale.get('status')=='not_found',(status,stale)
# Invalid review tokens for a real target must not wait for the shared lock.
status,view=http(R,'/rpc/preview_my_club_invite',{'p_invite':sent['invite'],'p_generation':sent['generation']},session['access_token']);assert status==200 and view.get('status')=='ok',(status,view)
invalid_accept={'p_invite':sent['invite'],'p_generation':sent['generation'],'p_operation_id':str(uuid.uuid4()),'p_review_token':'wrong-token','p_expected_club_display_name':view.get('group_display_name_current'),'p_expected_visibility':view['group_visibility'],'p_club_display_name':'本人','p_public_confirmation':False,'p_inheritance_consent':True}
invalid_bind={**bind_same,'p_account_review_token':'0'*64}
locker=subprocess.Popen(['docker','--host=unix:///var/run/docker.sock','exec','-e','PGAPPNAME=task0802_prelock',D,'psql','-X','-U','postgres','-d','postgres','-qAt','-c',"BEGIN; SELECT profile_link_private.serialize_operations(); SELECT pg_sleep(6); COMMIT;"],stdout=subprocess.DEVNULL,stderr=subprocess.PIPE,text=True)
try:
 for _ in range(60):
  q=subprocess.run(['docker','--host=unix:///var/run/docker.sock','exec',D,'psql','-X','-U','postgres','-d','postgres','-qAt','-c',"SELECT count(*) FROM pg_stat_activity WHERE application_name='task0802_prelock' AND wait_event='PgSleep'"],capture_output=True,text=True)
  if q.stdout.strip()=='1':break
  time.sleep(.1)
 else:raise AssertionError('shared lock fixture not ready')
 for path,payload in [('/rpc/rebind_club_invite',invalid_bind),('/rpc/accept_my_club_invite',invalid_accept)]:
  start=time.monotonic();status,denied=http(R,path,payload,session['access_token']);elapsed=time.monotonic()-start
  assert status==200 and denied.get('status')=='not_found' and elapsed<2,(path,status,elapsed,denied)
finally:locker.wait(timeout=10)
print('PASS invalid rebind and acceptance tokens avoid held shared lock',flush=True)
accept_operation=str(uuid.uuid4())
result=node({'mode':'accept','token':session['access_token'],'other':out_token,'invite':sent['invite'],'operation':accept_operation});assert result['status']=='approved'
# A completed exact retry stays valid after expiry without a new merge.
cmd="UPDATE club_invite_private.invitations SET created_at=clock_timestamp()-interval '3 minutes',bound_at=clock_timestamp()-interval '2 minutes',expires_at=clock_timestamp()-interval '1 minute' WHERE id='%s'"%sent['invite']
r=subprocess.run(['docker','--host=unix:///var/run/docker.sock','exec',D,'psql','-X','-U','postgres','-d','postgres','-q','-v','ON_ERROR_STOP=1','-c',cmd],capture_output=True,text=True);assert r.returncode==0,r.stderr
same={**invalid_accept,'p_operation_id':accept_operation,'p_review_token':view['review_token']}
status,replayed=http(R,'/rpc/accept_my_club_invite',same,session['access_token']);assert status==200 and replayed.get('status')=='approved',(status,replayed)
changed={**same,'p_club_display_name':'別の名前'}
status,denied=http(R,'/rpc/accept_my_club_invite',changed,session['access_token']);assert status==200 and denied.get('status')=='not_found',(status,denied)
print('PASS exact approved operation replay after expiry; modified replay denied',flush=True)
print('PASS app wrappers: local Auth/PostgREST, mock delivery once, wrong recipient denial, consent and approval',flush=True)

# Another synthetic invitation is rebound to an existing, differently
# addressed confirmed account. Never print its synthetic bearer or JWT.
member2='40000000-0000-4000-8000-000000000097';source2='20000000-0000-4000-8000-000000000097';mail2='notregistered-0802@example.test'
sql="INSERT INTO public.player_profiles(id,display_name) VALUES('%s','別の仮選手'); INSERT INTO public.club_members(id,club_id,player_profile_id,role) VALUES('%s','%s','%s','member');"%(source2,member2,club,source2)
r=subprocess.run(['docker','--host=unix:///var/run/docker.sock','exec','-i',D,'psql','-X','-U','postgres','-d','postgres','-q','-v','ON_ERROR_STOP=1','-f','-'],input=sql,text=True,capture_output=True);assert r.returncode==0,r.stderr
status,checked=http(R,'/rpc/check_club_invite_account',{'p_club':club,'p_member':member2,'p_email':mail2},mgr_token);assert status==200 and checked.get('status')=='signup_required',(status,checked)
args2={'p_actor':mgr,'p_club':club,'p_member':member2,'p_operation_id':str(uuid.uuid4()),'p_ticket':checked['ticket'],'p_email':mail2}
sent2=node({'mode':'send','service':service,'args':args2});assert re.fullmatch('[0-9a-f]{64}',sent2['secret'])
status,session2=login('recipient-0802@example.test');assert status==200;token2=session2['access_token']
link={'p_invite':sent2['invite'],'p_generation':sent2['generation'],'p_secret':sent2['secret']}
status,pv=http(R,'/rpc/preview_club_invite_rebind',link,token2);assert status==200 and pv.get('status')=='ok',(status,pv.get('status'))
bind={'p_operation_id':str(uuid.uuid4()),**link,'p_consent':False,'p_account_review_token':pv['account_review_token']}
status,denied=http(R,'/rpc/rebind_club_invite',bind,token2);assert status==200 and denied.get('status')!='rebound',(status,denied)
bind['p_consent']=True;status,success=http(R,'/rpc/rebind_club_invite',bind,token2);assert status==200 and success.get('status')=='rebound',(status,success)
status,stale=http(R,'/rpc/preview_club_invite_rebind',link,token2);assert status==200 and stale.get('status')=='not_found',(status,stale)
result=node({'mode':'accept','token':token2,'other':out_token,'invite':sent2['invite'],'operation':str(uuid.uuid4())});assert result['status']=='approved'
print('PASS local Auth/PostgREST different-email rebind requires consent, invalidates old link, then separate app consent',flush=True)
