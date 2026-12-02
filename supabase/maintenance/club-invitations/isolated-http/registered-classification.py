"""Synthetic local Auth/PostgREST classification and TOCTOU checks only."""
from pathlib import Path
exec((Path(__file__).parent/'auth-check.py').read_text().split("args={'p_club':club")[0])
def db(sql):
 r=subprocess.run(['docker','--host=unix:///var/run/docker.sock','exec','-i',D,'psql','-X','-U','postgres','-d','postgres','-qAt','-v','ON_ERROR_STOP=1','-f','-'],input=sql,text=True,capture_output=True);assert r.returncode==0,r.stderr;return r.stdout.strip()
def enc(b):return base64.urlsafe_b64encode(b).rstrip(b'=')
h=enc(json.dumps({'alg':'HS256','typ':'JWT'}).encode());payload=enc(json.dumps({'role':'service_role','iat':int(time.time()),'exp':int(time.time())+600}).encode());service=(h+b'.'+payload+b'.'+enc(hmac.new(b'local-only-fake-jwt-secret-0123456789abcdef',h+b'.'+payload,hashlib.sha256).digest())).decode()
def check(email,token=tokens[manager]):return http(R,'/rpc/check_club_invite_account',{'p_club':club,'p_member':member,'p_email':email},token)
status,candidate=check('  '+recipient.upper()+'  ');assert status==200 and candidate.get('status')=='registered' and candidate.get('candidate_name') and candidate.get('candidate_identifier','').startswith('アカウント ')
assert 'auth_user_id' not in candidate and 'email' not in candidate
status,legacy=http(R,'/rpc/find_profile_link_account',{'p_club_id':club,'p_email':'  '+recipient.upper()+'  '},tokens[manager]);assert status==200 and len(legacy)==1 and legacy[0]['auth_user_id']==ids[recipient] and legacy[0]['identifier']==candidate['candidate_identifier']
status,_=http(R,'/rpc/find_profile_link_account',{'p_club_id':club,'p_email':recipient},tokens[outsider]);assert status>=400
status,denied=check(recipient,tokens[outsider]);assert status==200 and denied.get('status')=='not_found'
status,unconfirmed=check(unconfirmed);assert status==200 and unconfirmed.get('status')=='conflict',(status,unconfirmed)
assert db('SELECT count(*) FROM club_invite_private.send_attempts')=='0'
args={'p_club':club,'p_member':member,'p_email':'  '+recipient.upper()+'  ','p_ticket':candidate['ticket'],'p_operation_id':str(uuid.uuid4()),'p_confirm_registered':False}
status,denied=http(R,'/rpc/consume_club_invite_lookup',args,tokens[manager]);assert status==200 and denied.get('status')=='not_found'
args['p_confirm_registered']=True;status,requested=http(R,'/rpc/consume_club_invite_lookup',args,tokens[manager]);assert status==200 and requested.get('status')=='requested',(status,requested)
status,replay=http(R,'/rpc/consume_club_invite_lookup',args,tokens[manager]);assert status==200 and replay.get('link_id')==requested['link_id']
assert db('SELECT count(*) FROM club_invite_private.send_attempts')=='0'
print('PASS normalized exact match, displayed candidate, explicit confirmation, same-op replay and no mail')
# Test classification directly in a rolled-back synthetic transaction: no real addresses.
sql="""BEGIN;
UPDATE auth.users SET email=upper('%s') WHERE id='%s';
DO $$ BEGIN IF (SELECT account_kind FROM club_invite_private.classify_account('%s'))<>'conflict' THEN RAISE EXCEPTION 'duplicate accepted'; END IF; END $$;
ROLLBACK;"""%(recipient,ids[outsider],recipient)
db(sql)
try:
 db("UPDATE auth.users SET email=upper('%s') WHERE id='%s'"%(recipient,ids[outsider]))
 status,legacy=http(R,'/rpc/find_profile_link_account',{'p_club_id':club,'p_email':recipient},tokens[manager]);assert status==200 and legacy==[],(status,legacy)
finally:db("UPDATE auth.users SET email='%s' WHERE id='%s'"%(outsider,ids[outsider]))
print('PASS duplicate normalized accounts refused by new and legacy lookup')
# The final consent trigger must recheck unique target identity, not just the
# earlier ticket. Roll back all linking effects on conflicting Auth rows.
status,detail=http(R,'/rpc/get_player_profile_link_request',{'p_request_id':requested['link_id']},tokens[recipient]);assert status==200 and detail.get('review_token')
review={'p_request_id':requested['link_id'],'p_review_token':detail['review_token'],'p_club_display_name':'本人','p_expected_club_display_name':None,'p_public_confirmation':True}
try:
 db("UPDATE auth.users SET email=upper('%s') WHERE id='%s'"%(recipient,ids[outsider]))
 status,blocked=http(R,'/rpc/review_player_profile_link_named',review,tokens[recipient]);assert status>=400 or blocked.get('status')!='approved',(status,blocked)
 assert db("SELECT count(*) FROM public.player_profile_merges WHERE link_request_id='%s'"%requested['link_id'])=='0'
finally:db("UPDATE auth.users SET email='%s' WHERE id='%s'"%(outsider,ids[outsider]))
status,approved=http(R,'/rpc/review_player_profile_link_named',review,tokens[recipient]);assert status==200 and approved.get('status')=='approved',(status,approved)
print('PASS changed/ambiguous target blocks approval without partial merge; retry succeeds')

# Existing account with no app profile must not become a new invitation.
missing='missing-profile-0802@example.test';signup(missing);confirm(missing)
assert db("SELECT account_kind FROM club_invite_private.classify_account('%s')"%missing)=='conflict'
# Banned account is never classified as an eligible registered user.
db("UPDATE auth.users SET banned_until=clock_timestamp()+interval '1 day' WHERE id='%s'"%ids[recipient])
assert db("SELECT account_kind FROM club_invite_private.classify_account('%s')"%recipient)=='conflict'
db("UPDATE auth.users SET banned_until=NULL WHERE id='%s'"%ids[recipient]);print('PASS missing profile, unconfirmed and suspended accounts refused')
# A signup created after checking or reserving cannot receive a new group mail.
def provisional():
 m=str(uuid.uuid4());p=str(uuid.uuid4());db("INSERT INTO public.player_profiles(id,display_name) VALUES('%s','仮'); INSERT INTO public.club_members(id,club_id,player_profile_id,role) VALUES('%s','%s','%s','member');"%(p,m,club,p));return m
for stage in ('before_reserve','before_claim'):
 target=provisional();email='race-'+stage+'@example.test'
 status,ticket=http(R,'/rpc/check_club_invite_account',{'p_club':club,'p_member':target,'p_email':email},tokens[manager]);assert status==200 and ticket.get('status')=='signup_required'
 request={'p_actor':ids[manager],'p_club':club,'p_member':target,'p_operation_id':str(uuid.uuid4()),'p_ticket':ticket['ticket'],'p_email':email}
 if stage=='before_claim':
  status,reserved=http(R,'/rpc/reserve_club_invite_send',request,service);assert status==200 and reserved.get('status')=='reserved'
 uid=signup(email);confirm(email)
 db("INSERT INTO public.profiles(id,display_name,email) VALUES('%s','本人','%s')"%(uid,email))
 if stage=='before_reserve':
  status,stopped=http(R,'/rpc/reserve_club_invite_send',request,service);assert status==200 and stopped.get('status')=='recheck_required',(status,stopped)
 else:
  status,stopped=http(R,'/rpc/claim_club_invite_send',{'p_operation_id':request['p_operation_id']},service);assert status==200 and stopped.get('status')=='not_claimable',(status,stopped)
  before=db('SELECT count(*) FROM club_invite_private.send_attempts')
  resend={'p_actor':ids[manager],'p_mode':'manager','p_invite':reserved['invite_id'],'p_generation':reserved['generation'],'p_operation_id':str(uuid.uuid4()),'p_kind':'group_invite','p_secret':None,'p_ip_digest':None}
  status,stopped=http(R,'/rpc/reserve_club_invite_resend',resend,service);assert status==200 and stopped.get('status')!='reserved',(status,stopped)
  assert db('SELECT count(*) FROM club_invite_private.send_attempts')==before
print('PASS unregistered-to-registered races rejected at reservation and claim')
