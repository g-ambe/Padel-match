"""Synthetic real-Auth/PostgREST dependency probe: no network outside Docker."""
from pathlib import Path
H=Path(__file__).parent
exec((H/'auth-check.py').read_text().split("args={'p_club':club")[0])
def db(sql):
 r=subprocess.run(['docker','--host=unix:///var/run/docker.sock','exec','-i',D,'psql','-X','-U','postgres','-d','postgres','-qAt','-v','ON_ERROR_STOP=1','-f','-'],input=sql,text=True,capture_output=True)
 assert r.returncode==0,r.stderr[-1000:]
 return r.stdout.strip()
# Only synthetic metadata and synthetic object keys are used.
target='20000000-0000-4000-8000-000000000002'; key='profiles/synthetic/http-target.webp';source_key='profiles/synthetic/http-source.webp'
db("INSERT INTO public.profile_media_objects(object_key,profile_id,request_id,state) VALUES('%s','%s','70000000-0000-4000-8000-000000000001','active'); INSERT INTO public.player_profile_private(profile_id,owner_id,avatar_key,avatar_version) VALUES('%s','%s','%s',1);"%(key,target,target,ids[recipient],key))
check={'p_club':club,'p_member':member,'p_email':recipient}
status,found=http(R,'/rpc/check_club_invite_account',check,tokens[manager]);assert status==200 and found.get('status')=='registered',(status,found)
args={**check,'p_ticket':found['ticket'],'p_operation_id':str(uuid.uuid4()),'p_confirm_registered':True}
status,requested=http(R,'/rpc/consume_club_invite_lookup',args,tokens[manager]);assert status==200 and requested.get('status')=='requested',(status,requested)
link=requested['link_id'];status,review=http(R,'/rpc/get_player_profile_link_request',{'p_request_id':link},tokens[recipient]);assert status==200 and review.get('review_token')
db("INSERT INTO public.profile_media_objects(object_key,profile_id,request_id,state) VALUES('%s','%s','70000000-0000-4000-8000-000000000002','garbage')"%(source_key,src))
args={'p_request_id':link,'p_review_token':review['review_token'],'p_club_display_name':'架空本人','p_expected_club_display_name':None,'p_public_confirmation':True}
status,_=http(R,'/rpc/review_player_profile_link_named',args,tokens[outsider]);assert status==403
# Refresh the synthetic preview after the source reference changed.
status,review=http(R,'/rpc/get_player_profile_link_request',{'p_request_id':link},tokens[recipient]);assert status==200 and review.get('review_token')
args['p_review_token']=review['review_token']
status,_=http(R,'/rpc/review_player_profile_link_named',args,tokens[recipient]);assert status==403
# BusyBox wget drops error bodies; independently assert the exact SQLSTATE and
# guard message with the same synthetic actor and token over the local socket.
assert isinstance(review['review_token'],str) and re.fullmatch(r'[a-f0-9-]{36}',link)
encoded_review=base64.b64encode(review['review_token'].encode()).decode()
db("SELECT set_config('request.jwt.claim.sub','%s',false); SET ROLE authenticated; DO $check$ DECLARE denied boolean:=false; BEGIN BEGIN PERFORM public.review_player_profile_link_named('%s',convert_from(decode('%s','base64'),'UTF8'),'架空本人',NULL,true); EXCEPTION WHEN SQLSTATE '42501' THEN denied:=position('H52 source private/media references require separate review' IN SQLERRM)>0; END; IF NOT denied THEN RAISE EXCEPTION 'expected H52 denial'; END IF; END $check$; RESET ROLE;"%(ids[recipient],link,encoded_review))
assert db("SELECT status FROM public.player_profile_link_requests WHERE id='%s'"%link)=='pending'
assert db("SELECT count(*) FROM public.player_profile_merges WHERE link_request_id='%s'"%link)=='0'
assert db("SELECT count(*) FROM public.profile_media_objects WHERE object_key IN ('%s','%s')"%(key,source_key))=='2'
assert db("SELECT count(*) FROM public.player_profile_private WHERE profile_id='%s' AND avatar_key='%s'"%(target,key))=='1'
print('PASS registered invitation / outsider and source-media denial / target image metadata and pending state',flush=True)
# Cancel only the synthetic blocked request, then exercise a clean source.
status,cancel=http(R,'/rpc/review_player_profile_link',{'p_request_id':link,'p_decision':'cancelled','p_review_token':None},tokens[manager]);assert status==200 and cancel.get('status')=='cancelled',(status,cancel)
src2='20000000-0000-4000-8000-000000000077';member2='40000000-0000-4000-8000-000000000077';event='50000000-0000-4000-8000-000000000077';person='51000000-0000-4000-8000-000000000077';match='52000000-0000-4000-8000-000000000077'
db("INSERT INTO public.player_profiles(id,display_name) VALUES('%s','架空仮'); INSERT INTO public.club_members(id,club_id,player_profile_id,role) VALUES('%s','%s','%s','member'); INSERT INTO public.events(id,club_id,name,court_count) VALUES('%s','%s','架空開催',1); INSERT INTO public.event_participants(id,event_id,player_profile_id,status,participant_type) VALUES('%s','%s','%s','active','member'); INSERT INTO public.matches(id,event_id,court_number,completed) VALUES('%s','%s',1,true); INSERT INTO public.match_players(match_id,participant_id,team) VALUES('%s','%s','A'); INSERT INTO public.match_results(match_id,score_a,score_b,winner_team) VALUES('%s',6,3,'A');"%(src2,member2,club,src2,event,club,person,event,src2,match,event,match,person,match))
check={'p_club':club,'p_member':member2,'p_email':recipient};status,found=http(R,'/rpc/check_club_invite_account',check,tokens[manager]);assert status==200 and found.get('status')=='registered',(status,found)
request={**check,'p_ticket':found['ticket'],'p_operation_id':str(uuid.uuid4()),'p_confirm_registered':True};status,requested=http(R,'/rpc/consume_club_invite_lookup',request,tokens[manager]);assert status==200 and requested.get('status')=='requested',(status,requested)
link2=requested['link_id'];status,review=http(R,'/rpc/get_player_profile_link_request',{'p_request_id':link2},tokens[recipient]);assert status==200 and review.get('review_token')
args={'p_request_id':link2,'p_review_token':review['review_token'],'p_club_display_name':'架空本人','p_expected_club_display_name':None,'p_public_confirmation':True}
status,done=http(R,'/rpc/review_player_profile_link_named',args,tokens[recipient]);assert status==200 and done.get('status')=='approved',(status,done)
assert db("SELECT score_a||','||score_b||','||winner_team FROM public.match_results WHERE match_id='%s'"%match)=='6,3,A'
assert db("SELECT player_profile_id::text FROM public.club_members WHERE id='%s'"%member2)==target
assert db("SELECT player_profile_id::text FROM public.event_participants WHERE id='%s'"%person)==target
assert db("SELECT count(*) FROM public.player_profile_private WHERE profile_id='%s' AND avatar_key='%s'"%(target,key))=='1'
print('PASS registered invite approval / synthetic score attribution / target image metadata preserved',flush=True)
