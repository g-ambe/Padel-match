"""Synthetic invite format and pre-quota checks; no real email."""
from pathlib import Path
H=Path(__file__).parent
exec((H/'auth-check.py').read_text().split("args={'p_club':club")[0])
exec((H/'unregistered.py').read_text().split("status,d=http(R,'/rpc/reserve_club_invite_send'")[0])
def db(sql):
 r=subprocess.run(['docker','--host=unix:///var/run/docker.sock','exec','-i',D,'psql','-X','-U','postgres','-d','postgres','-qAt','-v','ON_ERROR_STOP=1','-f','-'],input=sql,text=True,capture_output=True);assert r.returncode==0,r.stderr;return r.stdout.strip()
# The private owner-only gate starts closed in the candidate.  This test
# temporarily closes it again in the isolated fixture and verifies direct RPCs.
db("SELECT club_invite_private.set_operations_enabled(false)")
status,disabled=http(R,'/rpc/check_club_invite_account',{'p_club':club,'p_member':member,'p_email':'person@example.test'},mgr_token)
assert status==200 and disabled.get('status')=='unavailable',(status,disabled)
status,disabled=http(R,'/rpc/list_my_club_invites',{},mgr_token)
assert status==200 and disabled.get('status')=='unavailable',(status,disabled)
status,disabled=http(R,'/rpc/claim_club_invite_send',{'p_operation_id':str(uuid.uuid4())},service)
assert status==200 and disabled.get('status')=='unavailable',(status,disabled)
assert db("SELECT has_function_privilege('authenticated','club_invite_private.set_operations_enabled(boolean)','EXECUTE') OR has_function_privilege('service_role','club_invite_private.set_operations_enabled(boolean)','EXECUTE')")=='f'
db("SELECT club_invite_private.set_operations_enabled(true)")
print('PASS owner-only invitation gate denies direct public/service RPCs in isolated DB',flush=True)
# Hold the existing shared profile-link lock; invalid and no-invite calls
# must finish before it is released. This measures direct HTTP RPC behavior.
locked_invite=str(uuid.uuid4());locked_member=str(uuid.uuid4());locked_source=str(uuid.uuid4())
db("INSERT INTO public.player_profiles(id,display_name) VALUES('%s','権限試験'); INSERT INTO public.club_members(id,club_id,player_profile_id,role) VALUES('%s','%s','%s','member'); INSERT INTO club_invite_private.invitations(id,club_id,member_id,source_profile_id,inviter_auth_id,email_digest,generation,created_at,expires_at) VALUES('%s','%s','%s','%s','%s',club_invite_private.email_hmac('recipient-0802@example.test'),1,clock_timestamp(),clock_timestamp()+interval '1 day');"%(locked_source,locked_member,club,locked_source,locked_invite,club,locked_member,locked_source,mgr))
search_member=str(uuid.uuid4());search_source=str(uuid.uuid4())
db("INSERT INTO public.player_profiles(id,display_name) VALUES('%s','検索試験'); INSERT INTO public.club_members(id,club_id,player_profile_id,role) VALUES('%s','%s','%s','member');"%(search_source,search_member,club,search_source))
status,search=http(R,'/rpc/check_club_invite_account',{'p_club':club,'p_member':search_member,'p_email':recipient},mgr_token);assert status==200 and search.get('status')=='registered'
locker=subprocess.Popen(['docker','--host=unix:///var/run/docker.sock','exec','-e','PGAPPNAME=task0802_lock_fixture',D,'psql','-X','-U','postgres','-d','postgres','-qAt','-c',"BEGIN; SELECT profile_link_private.serialize_operations(); SELECT pg_sleep(8); COMMIT;"],stdout=subprocess.DEVNULL,stderr=subprocess.PIPE,text=True)
try:
 for _ in range(60):
  if db("SELECT count(*) FROM pg_stat_activity WHERE application_name='task0802_lock_fixture' AND wait_event='PgSleep'")=='1':break
  time.sleep(.1)
 else:raise AssertionError('synthetic shared-lock holder did not start')
 missing=str(uuid.uuid4()); other=tokens[outsider]
 cases=[('/rpc/consume_club_invite_lookup',{'p_club':club,'p_member':search_member,'p_email':recipient.upper(),'p_ticket':search['ticket'],'p_operation_id':str(uuid.uuid4()),'p_confirm_registered':True},mgr_token),
        ('/rpc/preview_my_club_invite',{'p_invite':locked_invite,'p_generation':1},other),
        ('/rpc/cancel_club_invite',{'p_invite':locked_invite,'p_generation':1},other),
        ('/rpc/preview_my_club_invite',{'p_invite':missing,'p_generation':1},other),
        ('/rpc/cancel_club_invite',{'p_invite':missing,'p_generation':1},mgr_token),
        ('/rpc/reject_my_club_invite',{'p_invite':missing,'p_generation':1,'p_operation_id':str(uuid.uuid4())},other),
        ('/rpc/list_my_club_invites',{},other),
        ('/rpc/claim_club_invite_send',{'p_operation_id':str(uuid.uuid4())},service)]
 for path,payload,token in cases:
  start=time.monotonic();status,result=http(R,path,payload,token);elapsed=time.monotonic()-start
  assert status==200 and elapsed<2,(path,status,elapsed,result)
  if path!='/rpc/list_my_club_invites':assert result.get('status') in ('not_found','not_claimable'),(path,result)
finally:
 locker.wait(timeout=12)
 db("DELETE FROM club_invite_private.invitations WHERE id='%s'; DELETE FROM public.club_members WHERE id='%s'; DELETE FROM public.player_profiles WHERE id='%s';"%(locked_invite,locked_member,locked_source))
print('PASS missing/unauthorized HTTP operations avoid the held shared lock',flush=True)
# An authorized check in one group must not globally settle another group's
# expired invitation; owner maintenance remains the only global path.
foreign_id=str(uuid.uuid4())
db("INSERT INTO club_invite_private.invitations(id,club_id,member_id,source_profile_id,inviter_auth_id,email_digest,generation,created_at,expires_at) VALUES('%s',gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),decode(repeat('dd',32),'hex'),1,clock_timestamp()-interval '8 days',clock_timestamp()-interval '1 day 1 minute')"%foreign_id)
status,probe=http(R,'/rpc/check_club_invite_account',{'p_club':club,'p_member':member,'p_email':'scoped-check@example.test'},mgr_token);assert status==200 and probe.get('status')=='signup_required',(status,probe)
assert db("SELECT status FROM club_invite_private.invitations WHERE id='%s'"%foreign_id)=='pending'
print('PASS unrelated expired group invitation not globally settled by member check',flush=True)
# Stop and an in-flight request queue behind the same shared lock. The
# stop wins first; the request must recheck the gate after it acquires it.
holder=subprocess.Popen(['docker','--host=unix:///var/run/docker.sock','exec','-e','PGAPPNAME=task0802_gate_holder',D,'psql','-X','-U','postgres','-d','postgres','-qAt','-c',"BEGIN; SELECT profile_link_private.serialize_operations(); SELECT pg_sleep(5); COMMIT;"],stdout=subprocess.DEVNULL,stderr=subprocess.PIPE,text=True)
stopper=None
try:
 for _ in range(50):
  if db("SELECT count(*) FROM pg_stat_activity WHERE application_name='task0802_gate_holder' AND wait_event='PgSleep'")=='1':break
  time.sleep(.1)
 else:raise AssertionError('gate holder did not start')
 stopper=subprocess.Popen(['docker','--host=unix:///var/run/docker.sock','exec','-e','PGAPPNAME=task0802_gate_stopper',D,'psql','-X','-U','postgres','-d','postgres','-qAt','-c','SELECT club_invite_private.set_operations_enabled(false)'],stdout=subprocess.DEVNULL,stderr=subprocess.PIPE,text=True)
 for _ in range(40):
  if db("SELECT count(*) FROM pg_stat_activity WHERE application_name='task0802_gate_stopper' AND wait_event='advisory'")=='1':break
  time.sleep(.1)
 else:raise AssertionError('gate stopper did not wait')
 status,result=http(R,'/rpc/check_club_invite_account',{'p_club':club,'p_member':member,'p_email':'race@example.test'},mgr_token)
 assert status==200 and result.get('status')=='unavailable',(status,result)
 assert stopper.wait(timeout=8)==0
finally:
 holder.wait(timeout=8)
 if stopper and stopper.poll() is None:stopper.wait(timeout=8)
 db("SELECT club_invite_private.set_operations_enabled(true)")
print('PASS stop wins shared-lock race and queued request rechecks gate',flush=True)
# Revoked manager rights fail the same reservation without a global cleanup
# and preserve the charged attempt; restore only the synthetic fixture role.
revoked_member=str(uuid.uuid4());revoked_source=str(uuid.uuid4())
db("INSERT INTO public.player_profiles(id,display_name) VALUES('%s','権限取消'); INSERT INTO public.club_members(id,club_id,player_profile_id,role) VALUES('%s','%s','%s','member');"%(revoked_source,revoked_member,club,revoked_source))
status,checked=http(R,'/rpc/check_club_invite_account',{'p_club':club,'p_member':revoked_member,'p_email':'revoke-claim@example.test'},mgr_token);assert status==200 and checked.get('status')=='signup_required',(status,checked)
revoked_op=str(uuid.uuid4());status,reserved=http(R,'/rpc/reserve_club_invite_send',{'p_actor':mgr,'p_club':club,'p_member':revoked_member,'p_operation_id':revoked_op,'p_ticket':checked['ticket'],'p_email':'revoke-claim@example.test'},service);assert status==200 and reserved.get('status')=='reserved'
try:
 db("UPDATE public.club_members SET role='member' WHERE club_id='%s' AND profile_id='%s'"%(club,mgr))
 status,claim=http(R,'/rpc/claim_club_invite_send',{'p_operation_id':revoked_op},service);assert status==200 and claim.get('status')=='not_claimable',(status,claim)
 assert db("SELECT status||'|'||failure_code FROM club_invite_private.send_attempts WHERE operation_id='%s'"%revoked_op)=='failed|cancelled_before_claim'
finally:
 db("UPDATE public.club_members SET role='main_admin' WHERE club_id='%s' AND profile_id='%s'"%(club,mgr))
print('PASS revoked authority rejects claim and preserves one failed attempt',flush=True)
valid=['a@example.com','First.Last+tag@example.co.jp','user@xn--e1afmkfd.xn--p1ai']
invalid=['K@example.com','İ@example.com','利用者@example.com','a@例え.jp','a..b@example.com','.a@example.com','a@example..com','a@-test.com','a@test-.com','a@localhost','a b@example.com','a'*65+'@example.com','a@'+'x'*64+'.com']
for address in valid+invalid:
 quoted=address.replace("'","''");result=db("SELECT club_invite_private.supported_delivery_email('%s')"%quoted)
 assert result==('t' if address in valid else 'f'),(address,result)
assert db("SELECT club_invite_private.normalize_email('利用者@example.com')")=='利用者@example.com'
before=db("SELECT (SELECT coalesce(sum(cardinality(accepted_at)),0) FROM club_invite_private.lookup_limits)||'|'||(SELECT count(*) FROM club_invite_private.send_attempts)")
for address in invalid:
 status,result=http(R,'/rpc/check_club_invite_account',{'p_club':club,'p_member':member,'p_email':address},mgr_token);assert status==200 and result.get('status')=='invalid',(status,result)
assert db("SELECT (SELECT coalesce(sum(cardinality(accepted_at)),0) FROM club_invite_private.lookup_limits)||'|'||(SELECT count(*) FROM club_invite_private.send_attempts)")==before
for raw in ['利用者@example.com','K@example.com','İ@example.com']:
 bad=dict(args,p_email=raw);status,result=http(R,'/rpc/reserve_club_invite_send',bad,service);assert status==200 and result.get('status')=='invalid',(status,result)
assert db('SELECT count(*) FROM club_invite_private.send_attempts')==before.split('|')[1]
puny='user@xn--e1afmkfd.xn--p1ai';padded='\u00a0 \tUSER@XN--E1AFMKFD.XN--P1AI\n\ufeff';status,result=http(R,'/rpc/check_club_invite_account',{'p_club':club,'p_member':member,'p_email':padded},mgr_token);assert status==200 and result.get('status')=='signup_required',(status,result)
request=dict(args,p_email=padded,p_ticket=result['ticket'],p_operation_id=str(uuid.uuid4()));status,result=http(R,'/rpc/reserve_club_invite_send',request,service);assert status==200 and result.get('status')=='reserved',(status,result)
status,result=http(R,'/rpc/claim_club_invite_send',{'p_operation_id':request['p_operation_id']},service);assert status==200 and result.get('status')=='claimed' and result.get('email')=='USER@XN--E1AFMKFD.XN--P1AI'
# Supported Punycode resend retains the existing generation/claim flow.
invite_id=db("SELECT id::text FROM club_invite_private.invitations WHERE member_id='%s' ORDER BY created_at DESC LIMIT 1"%member)
db("SELECT club_invite_private.set_operations_enabled(false)")
status,result=http(R,'/rpc/finalize_club_invite_send',{'p_operation_id':request['p_operation_id'],'p_generation':1,'p_result':'sent','p_failure_code':None},service);assert status==200 and result.get('status')=='sent'
db("SELECT club_invite_private.set_operations_enabled(true)")
print('PASS already claimed synthetic delivery can finalize while operations are disabled',flush=True)
db("UPDATE club_invite_private.send_attempts SET reserved_at=clock_timestamp()-interval '61 seconds' WHERE invite_id='%s'"%invite_id)
resend={'p_actor':mgr,'p_mode':'manager','p_invite':invite_id,'p_generation':1,'p_operation_id':str(uuid.uuid4()),'p_kind':'group_invite','p_secret':None,'p_ip_digest':None}
status,result=http(R,'/rpc/reserve_club_invite_resend',resend,service);assert status==200 and result.get('status')=='reserved' and result.get('generation')==2,(status,result)
status,result=http(R,'/rpc/claim_club_invite_send',{'p_operation_id':resend['p_operation_id']},service);assert status==200 and result.get('email')=='USER@XN--E1AFMKFD.XN--P1AI'
status,result=http(R,'/rpc/finalize_club_invite_send',{'p_operation_id':resend['p_operation_id'],'p_generation':2,'p_result':'sent','p_failure_code':None},service);assert status==200 and result.get('status')=='sent'
# Synthetic legacy unsupported address: resend must not reserve or use quota.
db("UPDATE club_invite_private.invitations SET email_ciphertext=club_invite_private.encrypt_email('利用者@example.com'),email_digest=club_invite_private.email_hmac('利用者@example.com') WHERE id='%s';"%invite_id)
count=db('SELECT count(*) FROM club_invite_private.send_attempts')
resend.update(p_generation=2,p_operation_id=str(uuid.uuid4()))
status,result=http(R,'/rpc/reserve_club_invite_resend',resend,service);assert status==200 and result.get('status')!='reserved',(status,result)
assert db('SELECT count(*) FROM club_invite_private.send_attempts')==count
# A legacy ciphertext cannot establish the original letter case; no new attempt.
db("UPDATE club_invite_private.invitations SET email_ciphertext=club_invite_private.encrypt_email('legacy@example.com'), email_digest=club_invite_private.email_hmac('legacy@example.com'), delivery_case_verified=false WHERE id='%s'"%invite_id)
resend['p_operation_id']=str(uuid.uuid4())
status,result=http(R,'/rpc/reserve_club_invite_resend',resend,service);assert status==200 and result.get('status')!='reserved'
assert db('SELECT count(*) FROM club_invite_private.send_attempts')==count
uid=signup(puny);confirm(puny);status,session=login(puny);assert status==200 and session.get('access_token')
# A pre-existing ticket contains only a normalized digest, so its original text
# cannot be recovered. Reject a non-ASCII consume even with a valid ASCII ticket,
# then verify the same ticket remains usable with explicit supported input.
link_member='40000000-0000-4000-8000-000000000067';link_source='20000000-0000-4000-8000-000000000067'
db("INSERT INTO public.player_profiles(id,display_name) VALUES('%s','仮連携'); INSERT INTO public.club_members(id,club_id,player_profile_id,role) VALUES('%s','%s','%s','member');"%(link_source,link_member,club,link_source))
status,ticket=http(R,'/rpc/check_club_invite_account',{'p_club':club,'p_member':link_member,'p_email':'  RECIPIENT-0802@example.test  '},mgr_token);assert status==200 and ticket.get('status')=='registered',(status,ticket.get('status'))
consume={'p_club':club,'p_member':link_member,'p_email':'recİpient-0802@example.test','p_ticket':ticket['ticket'],'p_operation_id':str(uuid.uuid4()),'p_confirm_registered':True}
before_links=db('SELECT count(*) FROM public.player_profile_link_requests')
status,denied=http(R,'/rpc/consume_club_invite_lookup',consume,mgr_token);assert status==200 and denied.get('status')!='requested',(status,denied)
assert db('SELECT count(*) FROM public.player_profile_link_requests')==before_links
consume['p_email']='  RECIPIENT-0802@example.test  '
status,accepted=http(R,'/rpc/consume_club_invite_lookup',consume,mgr_token);assert status==200 and accepted.get('status')=='requested',(status,accepted.get('status'))
# A registered-invitation marker must block only its merge when stopped.
status,details=http(R,'/rpc/get_player_profile_link_request',{'p_request_id':accepted['link_id']},tokens[recipient]);assert status==200 and details.get('review_token')
review={'p_request_id':accepted['link_id'],'p_review_token':details['review_token'],'p_club_display_name':'架空本人','p_expected_club_display_name':None,'p_public_confirmation':True}
before_merges=db('SELECT count(*) FROM public.player_profile_merges')
db("SELECT club_invite_private.set_operations_enabled(false)")
status,blocked=http(R,'/rpc/review_player_profile_link_named',review,tokens[recipient]);assert status>=400 or blocked.get('status')!='approved',(status,blocked)
assert db('SELECT count(*) FROM public.player_profile_merges')==before_merges
db("SELECT club_invite_private.set_operations_enabled(true)")
status,allowed=http(R,'/rpc/review_player_profile_link_named',review,tokens[recipient]);assert status==200 and allowed.get('status')=='approved',(status,allowed)
print('PASS invitation-marked existing link blocked during gate stop and succeeds after resume',flush=True)
# A normal legacy link has no invitation marker and remains available when
# only the invitation gate is disabled.
normal_member='40000000-0000-4000-8000-000000000068';normal_source='20000000-0000-4000-8000-000000000068'
db("INSERT INTO public.player_profiles(id,display_name) VALUES('%s','通常連携'); INSERT INTO public.club_members(id,club_id,player_profile_id,role) VALUES('%s','%s','%s','member');"%(normal_source,normal_member,club,normal_source))
db("SELECT club_invite_private.set_operations_enabled(false)")
status,normal=http(R,'/rpc/request_player_profile_link',{'p_club_id':club,'p_member_id':normal_member,'p_target_auth_user_id':ids[outsider]},mgr_token);assert status==200 and isinstance(normal,str),(status,normal)
status,details=http(R,'/rpc/get_player_profile_link_request',{'p_request_id':normal},tokens[outsider]);assert status==200 and details.get('review_token')
normal_review={'p_request_id':normal,'p_review_token':details['review_token'],'p_club_display_name':'通常の本人','p_expected_club_display_name':None,'p_public_confirmation':True}
status,normal_result=http(R,'/rpc/review_player_profile_link_named',normal_review,tokens[outsider]);assert status==200 and normal_result.get('status')=='approved',(status,normal_result)
db("SELECT club_invite_private.set_operations_enabled(true)")
print('PASS ordinary non-invitation profile link while invitation gate stopped',flush=True)
print('PASS existing registered ticket rejects non-ASCII original without consuming, ASCII case and outer spaces link correctly',flush=True)
# A previously issued ticket can be replayed only with a currently acceptable
# original; the normalized digest itself cannot prove the historical original.
reserve_member='40000000-0000-4000-8000-000000000066';reserve_source='20000000-0000-4000-8000-000000000066'
db("INSERT INTO public.player_profiles(id,display_name) VALUES('%s','仮予約'); INSERT INTO public.club_members(id,club_id,player_profile_id,role) VALUES('%s','%s','%s','member');"%(reserve_source,reserve_member,club,reserve_source))
status,old_ticket=http(R,'/rpc/check_club_invite_account',{'p_club':club,'p_member':reserve_member,'p_email':'k@example.com'},mgr_token);assert status==200 and old_ticket.get('status')=='signup_required'
old_request={'p_actor':mgr,'p_club':club,'p_member':reserve_member,'p_operation_id':str(uuid.uuid4()),'p_ticket':old_ticket['ticket'],'p_email':'K@example.com'}
count=db('SELECT count(*) FROM club_invite_private.send_attempts');status,denied=http(R,'/rpc/reserve_club_invite_send',old_request,service);assert status==200 and denied.get('status')=='invalid'
assert db('SELECT count(*) FROM club_invite_private.send_attempts')==count
old_request['p_email']=' K@EXAMPLE.COM '
status,denied=http(R,'/rpc/reserve_club_invite_send',old_request,service);assert status==200 and denied.get('status')=='not_found'
assert db('SELECT count(*) FROM club_invite_private.send_attempts')==count
old_request['p_email']='k@example.com'
# A real legacy-shaped synthetic ticket, not a newly issued ticket standing
# in for one: clear only the synthetic keyed delivery binding.
db("UPDATE club_invite_private.lookup_tickets SET delivery_digest=NULL WHERE ticket_digest=club_invite_private.secret_hash('%s')"%old_ticket['ticket'])
status,denied=http(R,'/rpc/reserve_club_invite_send',old_request,service);assert status==200 and denied.get('status')=='not_found'
assert db('SELECT count(*) FROM club_invite_private.send_attempts')==count
db("UPDATE club_invite_private.lookup_tickets SET delivery_digest=club_invite_private.request_fingerprint(jsonb_build_array('delivery-address-v1','k@example.com')) WHERE ticket_digest=club_invite_private.secret_hash('%s')"%old_ticket['ticket'])
status,accepted=http(R,'/rpc/reserve_club_invite_send',old_request,service);assert status==200 and accepted.get('status')=='reserved',(status,accepted.get('status'))
status,replay=http(R,'/rpc/reserve_club_invite_send',old_request,service);assert status==200 and replay.get('operation_id')==old_request['p_operation_id']
# Synthetic legacy reservation with unsupported stored address: claim must
# stop before delivery; the pre-existing attempt remains counted.
legacy_id=accepted['invite_id'];legacy_op=old_request['p_operation_id']
db("UPDATE club_invite_private.invitations SET email_ciphertext=club_invite_private.encrypt_email('利用者@example.com'),email_digest=club_invite_private.email_hmac('利用者@example.com') WHERE id='%s'; UPDATE club_invite_private.send_attempts SET email_digest=club_invite_private.email_hmac('利用者@example.com') WHERE operation_id='%s';"%(legacy_id,legacy_op))
before_claim=db('SELECT count(*) FROM club_invite_private.send_attempts')
status,claim=http(R,'/rpc/claim_club_invite_send',{'p_operation_id':legacy_op},service);assert status==200 and claim.get('status')=='not_claimable',(status,claim.get('status'))
assert db('SELECT count(*) FROM club_invite_private.send_attempts')==before_claim
assert db("SELECT status||':'||failure_code FROM club_invite_private.send_attempts WHERE operation_id='%s'"%legacy_op)=='failed:cancelled_before_claim'
print('PASS existing ticket rejects Unicode original, supported ASCII replay works, legacy unsupported claim stops without a new attempt',flush=True)

print('PASS ASCII/Punycode, malformed rejection before lookup/send quota, existing normalization, Punycode reservation/claim, supported Punycode resend, legacy unsupported resend denial and local Auth signup/login',flush=True)
