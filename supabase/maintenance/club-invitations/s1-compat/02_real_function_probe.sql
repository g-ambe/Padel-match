-- Synthetic accounts and data; run only inside an offline S0 transaction that rolls back.
DO $probe$
DECLARE u uuid:=gen_random_uuid(); g uuid:=gen_random_uuid(); e uuid:=gen_random_uuid(); pp uuid:=gen_random_uuid(); rid uuid; mid uuid; ids uuid[]:='{}'; x uuid; i integer; v jsonb; f jsonb; body jsonb; outcome jsonb; snap jsonb; card jsonb; req uuid; denied boolean;
BEGIN
 INSERT INTO auth.users(id,email) VALUES(u,u::text||'@example.invalid');
 INSERT INTO public.profiles(id,display_name) VALUES(u,'架空S1') ON CONFLICT(id) DO NOTHING;
 INSERT INTO public.player_profiles(id,linked_auth_user_id,display_name) VALUES(pp,u,'架空S1');
 INSERT INTO public.clubs(id,name,owner_id,visibility) VALUES(g,'架空S1',u,'private');
 INSERT INTO public.club_members(club_id,profile_id,player_profile_id,role,is_active,status) VALUES(g,u,pp,'main_admin',true,'active');
 INSERT INTO public.events(id,club_id,name,category,court_count,event_mode,stats_mode,status,created_by_auth_user_id) VALUES(e,g,'架空S1','club',1,'auto','record_only','active',u);
 FOR i IN 1..4 LOOP x:=gen_random_uuid();ids:=array_append(ids,x);INSERT INTO public.event_participants(id,event_id,guest_name,status,participant_type) VALUES(x,e,'架空選手','active','guest'); END LOOP;
 PERFORM set_config('request.jwt.claim.sub',u::text,true);
 EXECUTE 'SET LOCAL ROLE authenticated';
 v:=public.get_friendly_lineup_versions(e);f:=public.get_event_fixed_pair_state(e,true);req:=gen_random_uuid();
 body:=jsonb_build_object('eventId',e,'lineupRevision',v->'event_revision','revision',f->'revision','lastRound',0,'courtCount',1,'mode','normal','activeIds',to_jsonb(ids),'requestId',req,'matches',jsonb_build_array(jsonb_build_object('court',1,'teamA',to_jsonb(ids[1:2]),'teamB',to_jsonb(ids[3:4]))));
 outcome:=public.create_friendly_round(body);rid:=(outcome->>'round_id')::uuid;
 ASSERT rid IS NOT NULL AND public.create_friendly_round(body)=outcome,'new generation idempotency';
 snap:=public.get_friendly_round_lineup(e,rid);card:=snap#>'{cards,0}';mid:=(card->>'id')::uuid;req:=gen_random_uuid();
 outcome:=public.save_friendly_match_score(e,mid,(snap->>'revision')::bigint,card->'players',jsonb_build_object('completed',card->'completed','results',card->'result'),4,0,req);
 ASSERT public.save_friendly_match_score(e,mid,(snap->>'revision')::bigint,card->'players',jsonb_build_object('completed',card->'completed','results',card->'result'),4,0,req)=outcome,'score idempotency';
 ASSERT outcome#>>'{result,winner_team}'='A','score winner';
 denied:=false;BEGIN PERFORM public.delete_friendly_match(e,mid,gen_random_uuid());EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;ASSERT denied,'old auto delete denied';
 denied:=false;BEGIN PERFORM security_private.create_round(e,1,'[]'::jsonb,gen_random_uuid());EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;ASSERT denied,'old auto create denied';
 EXECUTE 'RESET ROLE';
END $probe$;
\echo S1_SYNTHETIC_NEW_RPC_SMOKE_PASS
