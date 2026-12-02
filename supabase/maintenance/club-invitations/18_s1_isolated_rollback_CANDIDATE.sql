-- TASK-08-02 S1 / isolated rollback rehearsal CANDIDATE, NOT RELEASE SQL.
-- Existing Stage-only legacy RPC routes are unresolved. Never execute on live Stage/production.
-- Requires independently verified offline restored S0 DB, local Unix socket and explicit runner marker.
-- The marker/socket checks are additional guards, not proof of isolation. No COMMIT path.
-- Source blob and SHA256:
-- 0040_event_fixed_pairs.sql d2a000469bfe25f10a97f1f4e3bfa3c8e3c431e0 af4c9e14db4db2cf12277a17dfbe086e620d1c877554f04e1a3e5b01a40744df
-- 0041_atomic_round_lineups.sql c19e4cca34a5174460b64ef225d8ef487155f518 0b202e54ff4ce491ca7157789e854739cdc35f571aa29c2cf53a5d9343032ac3
-- 0042_round_lineup_safety.sql 378123d232097a50e617cc521e972880cdeabfb6 5e03c11215fb3d6a8fbc0654536c2dc5b3e621ec64eb0bb0363cce3d69e763c1
-- 0043_match_results_one_per_match.sql 647d91ef9d0baf6acf230540acef3aa0a60768d6 fd130c0cfdf892d50ad4757aa74446ba2f7523ae6b953dc489490b6862cb4056
-- 20261125010835_nonfixed_round_lineup_protection.sql 0cc616b5cd5a6221524255ac67e071bd787d76e5 a8c3c182a915d0669a5e8d56f388a74b843ad31b33d7f2902ee79d492ec1b54c
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='90s';
DO $isolation$
BEGIN
 IF current_user <> 'postgres' OR current_setting('padel.s1_isolated_rehearsal',true) IS DISTINCT FROM 's0-restored-offline'
 OR inet_server_addr() IS NOT NULL OR inet_client_addr() IS NOT NULL
 OR current_setting('server_version_num')::int / 10000 <> 17 THEN
  RAISE EXCEPTION 'S1 isolated rehearsal only';
 END IF;
END $isolation$;
LOCK TABLE public.events,public.event_participants,public.rounds,public.matches,public.match_players,public.match_results IN SHARE ROW EXCLUSIVE MODE;
SET LOCAL search_path='';
CREATE TEMP TABLE s1_preflight ON COMMIT DROP AS
WITH target AS (
 SELECT c.oid,n.nspname,c.relname,c.relrowsecurity,c.relforcerowsecurity,c.relowner,c.relacl
 FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
 WHERE n.nspname='public' AND c.relname IN ('events','event_participants','rounds','matches','match_players','match_results')
), fingerprints AS (
 SELECT 'relation' AS kind,t.relname::text AS name,md5(jsonb_build_object(
 'rls',t.relrowsecurity,'force',t.relforcerowsecurity,'owner',pg_get_userbyid(t.relowner),'acl',t.relacl,
 'columns',(SELECT jsonb_agg(jsonb_build_array(a.attname,format_type(a.atttypid,a.atttypmod),a.attnotnull,a.attacl,pg_get_expr(d.adbin,d.adrelid)) ORDER BY a.attnum) FROM pg_attribute a LEFT JOIN pg_attrdef d ON d.adrelid=a.attrelid AND d.adnum=a.attnum WHERE a.attrelid=t.oid AND a.attnum>0 AND NOT a.attisdropped),
 'constraints',(SELECT jsonb_agg(jsonb_build_array(k.conname,pg_get_constraintdef(k.oid),k.convalidated) ORDER BY k.conname) FROM pg_constraint k WHERE k.conrelid=t.oid),
 'indexes',(SELECT jsonb_agg(jsonb_build_array(c.relname,pg_get_indexdef(i.indexrelid),i.indisvalid,i.indisready) ORDER BY c.relname) FROM pg_index i JOIN pg_class c ON c.oid=i.indexrelid WHERE i.indrelid=t.oid),
 'policies',(SELECT jsonb_agg(jsonb_build_array(p.polname,p.polcmd,p.polpermissive,(SELECT array_agg(CASE WHEN role_oid=0 THEN 'PUBLIC' ELSE pg_get_userbyid(role_oid) END ORDER BY CASE WHEN role_oid=0 THEN 'PUBLIC' ELSE pg_get_userbyid(role_oid) END) FROM unnest(p.polroles) AS r(role_oid)),pg_get_expr(p.polqual,p.polrelid),pg_get_expr(p.polwithcheck,p.polrelid)) ORDER BY p.polname) FROM pg_policy p WHERE p.polrelid=t.oid),
 'triggers',(SELECT jsonb_agg(jsonb_build_array(g.tgname,g.tgenabled,pg_get_triggerdef(g.oid),md5(pg_get_functiondef(g.tgfoid))) ORDER BY g.tgname) FROM pg_trigger g WHERE g.tgrelid=t.oid AND NOT g.tgisinternal)
 )::text) AS hash FROM target t
 UNION ALL
 SELECT 'function',n.nspname||'.'||p.proname||'('||oidvectortypes(p.proargtypes)||')',
 md5(jsonb_build_array(pg_get_functiondef(p.oid),pg_get_userbyid(p.proowner),p.proacl,p.proconfig)::text)
 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
 WHERE p.prokind IN ('f','p') AND (n.nspname IN ('security_private','profile_link_private') OR (n.nspname='public' AND p.proname IN ('is_super_user','can_manage_friendly_team_event_by_sides','create_friendly_round','delete_friendly_match')))
)
SELECT jsonb_build_object(
 'read_only',current_setting('transaction_read_only'),
 'history_count',(SELECT count(*) FROM supabase_migrations.schema_migrations),
 'history_hash',(SELECT md5(coalesce(jsonb_agg(jsonb_build_array(version,name) ORDER BY version),'[]'::jsonb)::text) FROM supabase_migrations.schema_migrations),
 'base_tables',(SELECT count(*) FROM target),
 'rls_tables',(SELECT count(*) FROM target WHERE relrowsecurity),
 'all_policies',(SELECT count(*) FROM pg_policy WHERE polrelid IN (SELECT oid FROM target) AND polcmd='*'),
 'policies',(SELECT count(*) FROM pg_policy WHERE polrelid IN (SELECT oid FROM target)),
 'triggers',(SELECT count(*) FROM pg_trigger WHERE tgrelid IN (SELECT oid FROM target) AND NOT tgisinternal),
 'old_named_policy',(SELECT count(*) FROM pg_policy WHERE polrelid=to_regclass('public.events') AND polname='rls10_events_update_members'),
 'old_guard_triggers',(SELECT count(*) FROM pg_trigger WHERE tgrelid IN (SELECT oid FROM target) AND NOT tgisinternal AND tgname IN ('guard_event_identity','guard_event_member_fields','guard_participant_identity','guard_match_identity')),
 'duplicate_results',(SELECT count(*) FROM (SELECT match_id FROM public.match_results WHERE match_id IS NOT NULL GROUP BY match_id HAVING count(*)>1) d),
 'existing_s1_schemas',(SELECT count(*) FROM pg_namespace WHERE nspname IN ('fixed_pair_private','lineup_private','events_identity_private','events_operation_private','participants_identity_private','match_identity_private')),
 'existing_s1_tables',(SELECT count(*) FROM unnest(ARRAY['public.event_fixed_pair_state','public.event_fixed_pairs','public.event_fixed_pair_rounds','public.friendly_round_lineup_state','public.friendly_match_operations']) a(name) WHERE to_regclass(name) IS NOT NULL),
 'old_rpc_count',(SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname IN ('create_friendly_round','delete_friendly_match')),
 'protected_fingerprint_count',(SELECT count(*) FROM fingerprints),
 'protected_fingerprint',(SELECT md5(jsonb_agg(jsonb_build_array(kind,name,hash) ORDER BY kind,name)::text) FROM fingerprints)
) AS report;
DO $baseline$
DECLARE r jsonb;
BEGIN
 SELECT report INTO STRICT r FROM pg_temp.s1_preflight;
 IF (r-'read_only') IS DISTINCT FROM '{"policies":15,"triggers":6,"rls_tables":6,"base_tables":6,"all_policies":0,"history_hash":"02059ebfb06f8133732dbacf26716d67","history_count":74,"old_rpc_count":2,"old_named_policy":0,"duplicate_results":0,"existing_s1_tables":0,"old_guard_triggers":0,"existing_s1_schemas":0,"protected_fingerprint":"5c77773f67a9c4393664c4840c4bafd5","protected_fingerprint_count":55}'::jsonb THEN
   RAISE EXCEPTION 'S1 restored baseline differs: stop and investigate';
 END IF;
 IF to_regprocedure('public.create_friendly_round(uuid,integer,jsonb,uuid)') IS NULL
 OR to_regprocedure('public.delete_friendly_match(uuid,uuid,uuid)') IS NULL
 OR md5(pg_get_functiondef(to_regprocedure('security_private.create_round(uuid,integer,jsonb,uuid)'))) IS DISTINCT FROM '4bb464014f9e4148bbcf8c1f05494c09'
 OR md5(pg_get_functiondef(to_regprocedure('security_private.delete_match(uuid,uuid,uuid)'))) IS DISTINCT FROM 'a1020d260a5e0695542b1f6f47ebe8be'
 THEN RAISE EXCEPTION 'S1 legacy RPC baseline changed'; END IF;
END $baseline$;
SET LOCAL search_path=public;
-- S1 rehearsal fragment. No transaction boundary. Not standalone. Do not run on Stage or production.
-- Original function and trigger statements extracted from immutable historical SQL; no historical policy imports.

-- supabase/maintenance/rls-events-identity/apply.sql blob 96697a80849cebe7353c1f83bbd9162453b56404
CREATE SCHEMA events_identity_private;
REVOKE ALL ON SCHEMA events_identity_private FROM PUBLIC,anon,authenticated;
CREATE FUNCTION events_identity_private.guard_event_identity()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $body$
BEGIN
 IF current_user IN ('anon','authenticated')
 AND (NEW.id IS DISTINCT FROM OLD.id
   OR NEW.club_id IS DISTINCT FROM OLD.club_id
   OR NEW.created_by_auth_user_id IS DISTINCT FROM OLD.created_by_auth_user_id)
 THEN
   RAISE EXCEPTION '開催のID・所属グループ・作成者は変更できません' USING ERRCODE='42501';
 END IF;
 RETURN NEW;
END
$body$;
REVOKE ALL ON FUNCTION events_identity_private.guard_event_identity() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON SCHEMA events_identity_private FROM service_role;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA events_identity_private FROM service_role;
CREATE TRIGGER guard_event_identity
 BEFORE UPDATE ON public.events
 FOR EACH ROW EXECUTE FUNCTION events_identity_private.guard_event_identity();

-- supabase/maintenance/rls-events-update/apply.sql blob 872103e8737f2b89f9a4f7daa2ff0d48aa5b0af2
CREATE SCHEMA events_operation_private;
REVOKE ALL ON SCHEMA events_operation_private FROM PUBLIC,anon,authenticated;
CREATE FUNCTION events_operation_private.guard_member_fields() RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $body$
BEGIN
 IF current_user NOT IN ('anon','authenticated') THEN RETURN NEW; END IF;
 IF (to_jsonb(NEW)-ARRAY['status','closed_at','stats_mode','court_count','updated_at'])
 IS DISTINCT FROM (to_jsonb(OLD)-ARRAY['status','closed_at','stats_mode','court_count','updated_at'])
 AND NOT coalesce((auth.uid() IS NOT NULL AND (public.is_super_user()
 OR (OLD.club_id IS NULL AND OLD.created_by_auth_user_id=auth.uid())
 OR EXISTS(SELECT 1 FROM public.club_members cm LEFT JOIN public.player_profiles pp ON pp.id=cm.player_profile_id
 WHERE cm.club_id=OLD.club_id AND cm.is_active AND cm.role IN ('main_admin','sub_admin')
 AND (cm.profile_id=auth.uid() OR pp.linked_auth_user_id=auth.uid()))
 OR (OLD.event_mode='team' AND public.can_manage_friendly_team_event_by_sides(OLD.id,OLD.created_by_auth_user_id)))),false)
 THEN RAISE EXCEPTION '開催の管理項目を変更する権限がありません' USING ERRCODE='42501'; END IF;
 RETURN NEW;
END $body$;
REVOKE ALL ON FUNCTION events_operation_private.guard_member_fields() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON SCHEMA events_operation_private FROM service_role;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA events_operation_private FROM service_role;
CREATE TRIGGER guard_event_member_fields BEFORE UPDATE ON public.events
 FOR EACH ROW EXECUTE FUNCTION events_operation_private.guard_member_fields();

-- supabase/maintenance/rls-participants-write/apply.sql blob 363c2af1c6f680e073e0913615b68b4d514b05d5
CREATE SCHEMA participants_identity_private;
REVOKE ALL ON SCHEMA participants_identity_private FROM PUBLIC,anon,authenticated;
CREATE FUNCTION participants_identity_private.guard_identity()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $body$
BEGIN
 IF current_user IN ('anon','authenticated')
 AND (NEW.id IS DISTINCT FROM OLD.id OR NEW.event_id IS DISTINCT FROM OLD.event_id
  OR NEW.profile_id IS DISTINCT FROM OLD.profile_id OR NEW.player_profile_id IS DISTINCT FROM OLD.player_profile_id
  OR NEW.participant_type IS DISTINCT FROM OLD.participant_type)
 THEN RAISE EXCEPTION '参加者のID・開催・選手参照・種別は変更できません' USING ERRCODE='42501';
 END IF;
 RETURN NEW;
END $body$;
REVOKE ALL ON FUNCTION participants_identity_private.guard_identity() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON SCHEMA participants_identity_private FROM service_role;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA participants_identity_private FROM service_role;
CREATE TRIGGER guard_participant_identity BEFORE UPDATE ON public.event_participants
 FOR EACH ROW EXECUTE FUNCTION participants_identity_private.guard_identity();

-- supabase/maintenance/rls-delete-batch/apply.sql blob cb29c1cff118d3922e986e84192a41f1db6fdd0a
CREATE SCHEMA match_identity_private;
REVOKE ALL ON SCHEMA match_identity_private FROM PUBLIC,anon,authenticated;
CREATE FUNCTION match_identity_private.guard_identity() RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $body$
DECLARE col text;
BEGIN
 IF current_user IN ('anon','authenticated') THEN
  FOREACH col IN ARRAY TG_ARGV LOOP
   IF to_jsonb(NEW)->col IS DISTINCT FROM to_jsonb(OLD)->col THEN
    RAISE EXCEPTION '試合データのID・親参照は変更できません' USING ERRCODE='42501';
   END IF;
  END LOOP;
 END IF;
 RETURN NEW;
END $body$;
REVOKE ALL ON FUNCTION match_identity_private.guard_identity() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON SCHEMA match_identity_private FROM service_role;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA match_identity_private FROM service_role;
CREATE TRIGGER guard_match_identity BEFORE UPDATE ON public.rounds FOR EACH ROW EXECUTE FUNCTION match_identity_private.guard_identity('id','event_id');
CREATE TRIGGER guard_match_identity BEFORE UPDATE ON public.matches FOR EACH ROW EXECUTE FUNCTION match_identity_private.guard_identity('id','event_id','round_id');
CREATE TRIGGER guard_match_identity BEFORE UPDATE ON public.match_players FOR EACH ROW EXECUTE FUNCTION match_identity_private.guard_identity('id','match_id','participant_id');
CREATE TRIGGER guard_match_identity BEFORE UPDATE ON public.match_results FOR EACH ROW EXECUTE FUNCTION match_identity_private.guard_identity('id','match_id');

-- Stage-compatible policy: same predicate, restrictive AND, never legacy permissive OR.
CREATE POLICY rls10_events_update_members ON public.events AS RESTRICTIVE FOR UPDATE TO authenticated
USING (security_private.can_operate_event(id,false))
WITH CHECK (security_private.can_operate_event(id,false));


-- BEGIN ORIGINAL 0040_event_fixed_pairs.sql (only outer transaction boundaries removed)
-- 一部ペア固定。承認前の本番自動実行は禁止。01_preflight・バックアップ・ローカル試験後に手動適用する。
set local lock_timeout='5s';
set local statement_timeout='60s';
lock table public.events,public.event_participants,public.rounds,public.matches,public.match_players in share row exclusive mode;

-- 既存RLS/ACL/トリガーは置き換えない。適用前後の定義一致も末尾で検査する。
create temporary table fixed_pair_before on commit drop as
select 'policy' kind,p.tablename||'.'||p.policyname key,to_jsonb(p) value from pg_policies p
 where schemaname='public' and tablename in('events','event_participants','rounds','matches','match_players','match_results')
union all select 'acl',c.relname,jsonb_build_object('table',c.relacl,'columns',(select jsonb_agg(jsonb_build_array(a.attname,a.attacl) order by a.attnum) from pg_attribute a where a.attrelid=c.oid and a.attnum>0 and not a.attisdropped))
 from pg_class c where c.oid in('public.events'::regclass,'public.event_participants'::regclass,'public.rounds'::regclass,'public.matches'::regclass,'public.match_players'::regclass,'public.match_results'::regclass)
union all select 'trigger',c.relname||'.'||t.tgname,jsonb_build_object('definition',pg_get_triggerdef(t.oid),'function',pg_get_functiondef(t.tgfoid),'enabled',t.tgenabled)
 from pg_trigger t join pg_class c on c.oid=t.tgrelid where not t.tgisinternal and c.oid in('public.events'::regclass,'public.event_participants'::regclass,'public.rounds'::regclass,'public.matches'::regclass,'public.match_players'::regclass,'public.match_results'::regclass);
do $guard$
begin
 if current_user in('anon','authenticated','service_role') or to_regnamespace('fixed_pair_private') is not null then raise exception '適用ロールまたは既存オブジェクトを確認してください'; end if;
 if exists(select 1 from pg_class where oid in('public.events'::regclass,'public.event_participants'::regclass,'public.rounds'::regclass,'public.matches'::regclass,'public.match_players'::regclass,'public.match_results'::regclass) and not relrowsecurity)
 or exists(select 1 from pg_policies where schemaname='public' and tablename in('events','event_participants','rounds','matches','match_players','match_results') and cmd='ALL')
 or not exists(select 1 from pg_policies where schemaname='public' and tablename='events' and policyname='rls10_events_update_members')
 or (select count(*) from pg_trigger where tgname in('guard_event_identity','guard_event_member_fields','guard_participant_identity','guard_match_identity') and tgenabled='O' and tgrelid in('public.events'::regclass,'public.event_participants'::regclass,'public.rounds'::regclass,'public.matches'::regclass,'public.match_players'::regclass,'public.match_results'::regclass))<>7
 then raise exception '確認済みのRLS・ID保護と異なります。再調査してください'; end if;
end $guard$;

create schema fixed_pair_private;
revoke all on schema fixed_pair_private from public,anon,authenticated,service_role;
create unique index fixed_pair_participant_event_id on public.event_participants(event_id,id);

create table public.event_fixed_pair_state(
 event_id uuid primary key references public.events(id) on delete cascade,
 revision bigint not null default 0 check(revision>=0),
 used_fixed_pairs boolean not null default false,
 last_request_id uuid,
 last_request_body jsonb
);
create table public.event_fixed_pairs(
 id uuid primary key,
 event_id uuid not null references public.events(id) on delete cascade,
 a uuid not null,b uuid not null,check(a<b),
 foreign key(event_id,a) references public.event_participants(event_id,id),
 foreign key(event_id,b) references public.event_participants(event_id,id)
);
create index event_fixed_pairs_event on public.event_fixed_pairs(event_id);
create table public.event_fixed_pair_rounds(
 event_id uuid not null references public.events(id) on delete cascade,
 request_id uuid not null,
 request_body jsonb not null,
 round_id uuid unique references public.rounds(id) on delete set null,
 round_number integer not null check(round_number>0),
 eligible_ids uuid[] not null,
 played_ids uuid[] not null,
 effective_pairs jsonb not null check(jsonb_typeof(effective_pairs)='array'),
 applied_pairs jsonb not null check(jsonb_typeof(applied_pairs)='array'),
 split_pairs jsonb not null check(jsonb_typeof(split_pairs)='array'),
 created_by uuid not null,
 created_at timestamptz not null default now(),
 primary key(event_id,request_id)
);
alter table public.event_fixed_pair_state enable row level security;
alter table public.event_fixed_pairs enable row level security;
alter table public.event_fixed_pair_rounds enable row level security;
revoke all on public.event_fixed_pair_state,public.event_fixed_pairs,public.event_fixed_pair_rounds from public,anon,authenticated,service_role;

create function fixed_pair_private.can_operate(p_event_id uuid) returns boolean
language sql stable security definer set search_path=''
as $$
 select coalesce(auth.uid() is not null and exists(
  select 1 from public.events e where e.id=p_event_id and e.club_id is not null and e.event_mode='auto' and not e.is_deleted
  and (public.is_super_user() or exists(select 1 from public.club_members cm left join public.player_profiles pp on pp.id=cm.player_profile_id
   where cm.club_id=e.club_id and cm.is_active and (cm.profile_id=auth.uid() or pp.linked_auth_user_id=auth.uid())))
 ),false)
$$;
create function fixed_pair_private.eligible(p_event_id uuid) returns uuid[]
language sql stable security definer set search_path=''
as $$
 select coalesce(array_agg(p.id order by p.id),'{}'::uuid[]) from public.event_participants p join public.events e on e.id=p.event_id
 where e.id=p_event_id and p.status='active' and (p.participant_type='guest' or exists(
  select 1 from public.club_members cm join public.player_profiles pp on pp.id=coalesce(cm.player_profile_id,cm.profile_id)
  where cm.club_id=e.club_id and cm.is_active and pp.is_active and pp.id=coalesce(p.player_profile_id,p.profile_id)
 ))
$$;
create function fixed_pair_private.lock_event(p_event_id uuid) returns public.events
language plpgsql security definer set search_path=''
as $$
declare e public.events;
begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception '固定ペアの変更はREAD COMMITTEDで実行してください'; end if;
 select * into e from public.events where id=p_event_id for update;
 if not found or not fixed_pair_private.can_operate(p_event_id) then raise exception 'このイベントを操作する権限がありません' using errcode='42501'; end if;
 return e;
end $$;
create function fixed_pair_private.state(p_event_id uuid,p_history boolean default false) returns jsonb
language sql stable security definer set search_path=''
as $$
 select jsonb_build_object('event_id',p_event_id,'revision',coalesce((select revision from public.event_fixed_pair_state where event_id=p_event_id),0),
 'used_fixed_pairs',coalesce((select used_fixed_pairs from public.event_fixed_pair_state where event_id=p_event_id),false),
 'pairs',coalesce((select jsonb_agg(jsonb_build_object('id',id,'a',a,'b',b) order by id) from public.event_fixed_pairs where event_id=p_event_id),'[]'::jsonb),
 'eligible_rounds',case when coalesce(p_history,false) then coalesce((select jsonb_agg(jsonb_build_object('round',r.round_number,'eligible',a.eligible_ids,'played',a.played_ids,'split_pairs',a.split_pairs) order by r.round_number)
   from public.event_fixed_pair_rounds a join public.rounds r on r.id=a.round_id and r.event_id=a.event_id where a.event_id=p_event_id),'[]'::jsonb) else '[]'::jsonb end)
$$;
create function public.get_event_fixed_pair_state(p_event_id uuid,p_include_history boolean default false) returns jsonb
language plpgsql stable security definer set search_path=''
as $$ begin
 if not fixed_pair_private.can_operate(p_event_id) then raise exception 'このイベントを閲覧する権限がありません' using errcode='42501'; end if;
 return fixed_pair_private.state(p_event_id,p_include_history);
end $$;

-- 2列をまたぐ同一参加者の重複をDB側でも拒否。イベント行ロックで同時変更を直列化する。
create function fixed_pair_private.guard_pair() returns trigger
language plpgsql set search_path=''
as $$ begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception '固定ペアの変更はREAD COMMITTEDで実行してください'; end if;
 perform 1 from public.events where id=new.event_id for update;
 if exists(select 1 from public.event_fixed_pairs p where p.event_id=new.event_id and p.id<>new.id and (p.a in(new.a,new.b) or p.b in(new.a,new.b))) then
  raise exception '同じ参加者を複数の固定ペアに登録できません' using errcode='23505';
 end if;
 return new;
end $$;
create trigger fixed_pair_overlap before insert or update on public.event_fixed_pairs for each row execute function fixed_pair_private.guard_pair();

create function public.replace_event_fixed_pairs(p_event_id uuid,p_expected_revision bigint,p_pairs jsonb,p_request_id uuid) returns jsonb
language plpgsql security definer set search_path=''
as $$
declare e public.events;s public.event_fixed_pair_state;v jsonb;body jsonb;a_id uuid;b_id uuid;pair_id uuid;active_ids uuid[];new_assignment boolean;
begin
 e:=fixed_pair_private.lock_event(p_event_id);
 if e.status<>'active' then raise exception '終了済みイベントの固定設定は変更できません'; end if;
 if p_request_id is null or p_expected_revision is null or p_expected_revision<0 or jsonb_typeof(p_pairs) is distinct from 'array' or jsonb_array_length(p_pairs)>10 then raise exception '固定ペアの指定を確認してください'; end if;
 body:=jsonb_build_object('pairs',p_pairs);
 insert into public.event_fixed_pair_state(event_id) values(p_event_id) on conflict do nothing;
 select * into s from public.event_fixed_pair_state where event_id=p_event_id for update;
 if s.last_request_id=p_request_id then
  if s.last_request_body is distinct from body then raise exception '再試行の内容が変更されています'; end if;
  return fixed_pair_private.state(p_event_id);
 end if;
 if s.revision<>p_expected_revision then raise exception '固定設定が別端末で変更されています。最新情報を確認してください' using errcode='40001'; end if;
 perform 1 from public.event_participants where event_id=p_event_id order by id for update;
 active_ids:=fixed_pair_private.eligible(p_event_id);
 for v in select value from jsonb_array_elements(p_pairs) loop
  pair_id:=(v->>'id')::uuid;a_id:=least((v->>'a')::uuid,(v->>'b')::uuid);b_id:=greatest((v->>'a')::uuid,(v->>'b')::uuid);
  if pair_id is null or a_id is null or b_id is null or a_id=b_id then raise exception '固定する2名を確認してください'; end if;
  new_assignment:=not exists(select 1 from public.event_fixed_pairs p where p.event_id=p_event_id and p.id=pair_id and p.a=a_id and p.b=b_id);
  if new_assignment and (cardinality(active_ids)<5 or cardinality(active_ids)>20 or not(a_id=any(active_ids) and b_id=any(active_ids))) then
   raise exception 'ペア固定は5〜20人の生成対象者から、参加中の2名を選択してください';
  end if;
 end loop;
 delete from public.event_fixed_pairs where event_id=p_event_id;
 for v in select value from jsonb_array_elements(p_pairs) loop
  insert into public.event_fixed_pairs(id,event_id,a,b) values((v->>'id')::uuid,p_event_id,least((v->>'a')::uuid,(v->>'b')::uuid),greatest((v->>'a')::uuid,(v->>'b')::uuid));
 end loop;
 update public.event_fixed_pair_state set revision=revision+1,last_request_id=p_request_id,last_request_body=body where event_id=p_event_id;
 return fixed_pair_private.state(p_event_id);
end $$;

create function public.create_fixed_pair_round(p_event_id uuid,p_expected_revision bigint,p_last_round integer,p_court_count integer,p_mode text,p_active_ids uuid[],p_matches jsonb,p_request_id uuid) returns jsonb
language plpgsql security definer set search_path=''
as $$
declare e public.events;s public.event_fixed_pair_state;audit public.event_fixed_pair_rounds;body jsonb;eligible uuid[];played uuid[]:='{}';team_ids uuid[];
 v jsonb;pair public.event_fixed_pairs;v_match_id uuid;v_round_id uuid;round_no integer;n integer;courts integer;
 effective jsonb:='[]';applied jsonb:='[]';splits jsonb:='[]';court_ids integer[]:='{}';team text;row_count integer;
begin
 e:=fixed_pair_private.lock_event(p_event_id);
 if p_request_id is null or p_expected_revision is null or p_expected_revision<0 then raise exception '生成リクエストを確認してください'; end if;
 body:=jsonb_build_object('revision',p_expected_revision,'last_round',p_last_round,'courts',p_court_count,'mode',p_mode,'active',p_active_ids,'matches',p_matches);
 select * into audit from public.event_fixed_pair_rounds where event_id=p_event_id and request_id=p_request_id;
 if found then
  if audit.request_body is distinct from body then raise exception '再試行の生成内容が変更されています'; end if;
  if audit.round_id is null then raise exception '生成済みのRoundは削除されています。現在の試合を確認してください'; end if;
  return jsonb_build_object('event_id',p_event_id,'request_id',p_request_id,'round_id',audit.round_id,'round_number',audit.round_number);
 end if;
 if e.status<>'active' or e.court_count is distinct from p_court_count then raise exception '開催状態または面数が変更されています。再読み込みしてください' using errcode='40001'; end if;
 if p_mode is null or p_mode not in('normal','balance','rival') or p_last_round is null or p_last_round<0 then raise exception '生成モード・Roundを確認してください'; end if;
 insert into public.event_fixed_pair_state(event_id) values(p_event_id) on conflict do nothing;
 select * into s from public.event_fixed_pair_state where event_id=p_event_id for update;
 if s.revision<>p_expected_revision then raise exception '固定設定が変更されています。再読み込みしてください' using errcode='40001'; end if;
 select coalesce(max(round_number),0) into round_no from public.rounds where event_id=p_event_id;
 if round_no<>p_last_round then raise exception '別の端末でRoundが生成されています。再読み込みしてください' using errcode='40001'; end if;
 perform 1 from public.event_participants where event_id=p_event_id order by id for update;
 eligible:=fixed_pair_private.eligible(p_event_id);n:=cardinality(eligible);
 if n<4 or n>20 or p_court_count not between 1 and 5 or p_active_ids is null
 or (select array_agg(x order by x) from unnest(p_active_ids) x) is distinct from eligible then raise exception '生成対象者が変更されています。参加状態を確認してください' using errcode='40001'; end if;
 courts:=least(p_court_count,n/4);
 if jsonb_typeof(p_matches) is distinct from 'array' or jsonb_array_length(p_matches)<>courts then raise exception '試合数を確認してください'; end if;
 for v in select value from jsonb_array_elements(p_matches) loop
  if jsonb_typeof(v) is distinct from 'object' or jsonb_typeof(v->'teamA') is distinct from 'array' or jsonb_typeof(v->'teamB') is distinct from 'array'
   or jsonb_array_length(v->'teamA')<>2 or jsonb_array_length(v->'teamB')<>2 or exists(select 1 from jsonb_object_keys(v) key where key not in('court','teamA','teamB')) then raise exception '各試合は2名対2名で指定してください'; end if;
  if jsonb_typeof(v->'court') is distinct from 'number' or (v->>'court') !~ '^[1-5]$' or (v->>'court')::integer not between 1 and courts or (v->>'court')::integer=any(court_ids) then raise exception 'コート番号を確認してください'; end if;
  court_ids:=array_append(court_ids,(v->>'court')::integer);
  select array_agg(x::uuid) into team_ids from jsonb_array_elements_text((v->'teamA')||(v->'teamB')) x;
  played:=played||team_ids;
 end loop;
 if cardinality(played)<>courts*4 or (select count(distinct x) from unnest(played) x)<>courts*4 or not(played<@eligible) then raise exception '同じイベントの参加者を重複なく指定してください'; end if;
 if p_mode<>'normal' then
  select count(*) into row_count from public.matches m where m.event_id=p_event_id and m.completed and
   (select count(*)=4 and count(distinct mp.participant_id)=4 and bool_and(ep.id is not null) and count(*) filter(where mp.team='A')=2 and count(*) filter(where mp.team='B')=2
    from public.match_players mp left join public.event_participants ep on ep.id=mp.participant_id and ep.event_id=m.event_id where mp.match_id=m.id)
   and exists(select 1 from public.match_results mr where mr.match_id=m.id and mr.score_a>=0 and mr.score_b>=0)
   and not exists(select 1 from public.match_results a join public.match_results b on b.match_id=a.match_id where a.match_id=m.id and (a.score_a<0 or a.score_b<0 or a.score_a<>b.score_a or a.score_b<>b.score_b));
  if row_count<10 then raise exception '特別モードは当日のスコア登録済み10試合達成後に利用できます'; end if;
 end if;
 -- 休憩公平性・ペア/対戦の重複は最適化条件。絶対禁止条件にはしない。
 -- 両名が参加可能なペアだけが有効。片方の明示休み・欠席は設定を残して一時停止する。
 if n>=5 then
  for pair in select * from public.event_fixed_pairs where event_id=p_event_id and a=any(eligible) and b=any(eligible) loop
   effective:=effective||jsonb_build_array(jsonb_build_object('id',pair.id,'a',pair.a,'b',pair.b));
   if pair.a=any(played) and pair.b=any(played) and not exists(
    select 1 from jsonb_array_elements(p_matches) m where (m->'teamA') @> to_jsonb(array[pair.a,pair.b]) or (m->'teamB') @> to_jsonb(array[pair.a,pair.b])) then raise exception '両名が出場する固定ペアは同じチームにしてください'; end if;
  end loop;
 end if;
 insert into public.rounds(event_id,round_number) values(p_event_id,round_no+1) returning id into v_round_id;
 for v in select value from jsonb_array_elements(p_matches) loop
  insert into public.matches(event_id,round_id,court_number,completed) values(p_event_id,v_round_id,(v->>'court')::integer,false) returning id into v_match_id;
  foreach team in array array['teamA','teamB'] loop
   insert into public.match_players(match_id,participant_id,team) select v_match_id,x::uuid,case when team='teamA' then 'A' else 'B' end from jsonb_array_elements_text(v->team) x;
  end loop;
 end loop;
 if n>=5 then
  for pair in select * from public.event_fixed_pairs where event_id=p_event_id and a=any(eligible) and b=any(eligible) loop
   if pair.a=any(played) and pair.b=any(played) then
    select m.id into v_match_id from public.matches m join public.match_players mp on mp.match_id=m.id where m.round_id=v_round_id and mp.participant_id in(pair.a,pair.b) group by m.id,mp.team having count(distinct mp.participant_id)=2;
    applied:=applied||jsonb_build_array(jsonb_build_object('id',pair.id,'a',pair.a,'b',pair.b,'match_id',v_match_id));
   elsif (pair.a=any(played))<>(pair.b=any(played)) then splits:=splits||jsonb_build_array(jsonb_build_object('id',pair.id,'a',pair.a,'b',pair.b));
   end if;
  end loop;
 end if;
 insert into public.event_fixed_pair_rounds(event_id,request_id,request_body,round_id,round_number,eligible_ids,played_ids,effective_pairs,applied_pairs,split_pairs,created_by)
 values(p_event_id,p_request_id,body,v_round_id,round_no+1,eligible,played,effective,applied,splits,auth.uid());
 update public.event_fixed_pair_state set revision=revision+1,used_fixed_pairs=used_fixed_pairs or jsonb_array_length(effective)>0 where event_id=p_event_id;
 if not s.used_fixed_pairs and jsonb_array_length(effective)>0 then update public.events set stats_mode='undecided' where id=p_event_id; end if;
 return jsonb_build_object('event_id',p_event_id,'request_id',p_request_id,'round_id',v_round_id,'round_number',round_no+1);
end $$;

create function public.finish_fixed_pair_event(p_event_id uuid,p_expected_revision bigint,p_close boolean,p_stats_mode text default null) returns jsonb
language plpgsql security definer set search_path=''
as $$
declare e public.events;s public.event_fixed_pair_state;chosen text;
begin
 e:=fixed_pair_private.lock_event(p_event_id);
 insert into public.event_fixed_pair_state(event_id) values(p_event_id) on conflict do nothing;
 select * into s from public.event_fixed_pair_state where event_id=p_event_id for update;
 if p_close is null then raise exception '終了・再開を指定してください'; end if;
 if p_close then
  if s.used_fixed_pairs and (p_stats_mode is null or p_stats_mode not in('official','record_only')) then raise exception 'イベント内だけに保存するか、通算へ反映するかを選択してください'; end if;
  chosen:=case when s.used_fixed_pairs then p_stats_mode else 'official' end;
  if e.status='closed' then
   if e.stats_mode<>chosen then raise exception '再開してから反映方法を選び直してください'; end if;
   return jsonb_build_object('event_id',p_event_id,'status','closed','stats_mode',chosen);
  end if;
 else
  chosen:=case when s.used_fixed_pairs then 'undecided' else 'official' end;
  if e.status='active' then return jsonb_build_object('event_id',p_event_id,'status','active','stats_mode',e.stats_mode); end if;
 end if;
 if p_expected_revision is null or s.revision<>p_expected_revision then raise exception '固定設定・生成状態が変更されています。再読み込みしてください' using errcode='40001'; end if;
 update public.events set status=case when p_close then 'closed' else 'active' end,stats_mode=chosen,closed_at=case when p_close then now() else closed_at end where id=p_event_id;
 update public.event_fixed_pair_state set revision=revision+1 where event_id=p_event_id;
 return jsonb_build_object('event_id',p_event_id,'status',case when p_close then 'closed' else 'active' end,'stats_mode',chosen);
end $$;

-- 旧クライアントや直接DMLで固定条件・利用履歴を迂回しない。スコア・動画・既存の削除は対象外。
create function fixed_pair_private.guard_legacy_write() returns trigger
language plpgsql set search_path=''
as $$
declare v_event_id uuid;protected boolean;
begin
 if current_user not in('anon','authenticated') then return new; end if;
 if TG_TABLE_NAME='events' then
  if new.is_deleted then return new; end if;
  if (new.status is distinct from old.status or new.stats_mode is distinct from old.stats_mode) and exists(select 1 from public.event_fixed_pair_state where event_fixed_pair_state.event_id=old.id and used_fixed_pairs) then
   raise exception '固定ペア利用済みイベントは専用の終了・再開操作を使用してください' using errcode='42501';
  end if;
  return new;
 end if;
 if TG_TABLE_NAME='match_players' then select m.event_id into v_event_id from public.matches m where m.id=new.match_id;
 else v_event_id:=new.event_id; end if;
 perform 1 from public.events where id=v_event_id for update;
 select exists(select 1 from public.event_fixed_pairs p where p.event_id=v_event_id) or exists(select 1 from public.event_fixed_pair_state s where s.event_id=v_event_id and s.used_fixed_pairs) into protected;
 if protected then raise exception '固定ペアのあるRoundは専用の生成処理を使用してください' using errcode='42501'; end if;
 return new;
end $$;
create trigger fixed_pair_event_finish before update of status,stats_mode on public.events for each row execute function fixed_pair_private.guard_legacy_write();
create trigger fixed_pair_round_create before insert on public.rounds for each row execute function fixed_pair_private.guard_legacy_write();
create trigger fixed_pair_match_create before insert on public.matches for each row execute function fixed_pair_private.guard_legacy_write();
create trigger fixed_pair_lineup before insert or update of team on public.match_players for each row execute function fixed_pair_private.guard_legacy_write();

revoke all on all functions in schema fixed_pair_private from public,anon,authenticated,service_role;
grant usage on schema fixed_pair_private to authenticated;
grant execute on function fixed_pair_private.can_operate(uuid) to authenticated;
revoke all on function public.get_event_fixed_pair_state(uuid,boolean),public.replace_event_fixed_pairs(uuid,bigint,jsonb,uuid),public.create_fixed_pair_round(uuid,bigint,integer,integer,text,uuid[],jsonb,uuid),public.finish_fixed_pair_event(uuid,bigint,boolean,text) from public,anon,authenticated,service_role;
grant execute on function public.get_event_fixed_pair_state(uuid,boolean),public.replace_event_fixed_pairs(uuid,bigint,jsonb,uuid),public.create_fixed_pair_round(uuid,bigint,integer,integer,text,uuid[],jsonb,uuid),public.finish_fixed_pair_event(uuid,bigint,boolean,text) to authenticated;
grant select on public.event_fixed_pair_state,public.event_fixed_pairs,public.event_fixed_pair_rounds to authenticated;
create policy fixed_pair_state_read on public.event_fixed_pair_state for select to authenticated using(fixed_pair_private.can_operate(event_id));
create policy fixed_pair_read on public.event_fixed_pairs for select to authenticated using(fixed_pair_private.can_operate(event_id));
create policy fixed_pair_round_read on public.event_fixed_pair_rounds for select to authenticated using(fixed_pair_private.can_operate(event_id));

do $guard$
declare r record;current_value jsonb;
begin
 for r in select * from fixed_pair_before loop
  if r.kind='policy' then select to_jsonb(p) into current_value from pg_policies p where schemaname='public' and p.tablename||'.'||p.policyname=r.key;
  elsif r.kind='acl' then select jsonb_build_object('table',c.relacl,'columns',(select jsonb_agg(jsonb_build_array(a.attname,a.attacl) order by a.attnum) from pg_attribute a where a.attrelid=c.oid and a.attnum>0 and not a.attisdropped)) into current_value from pg_class c where c.oid=to_regclass('public.'||r.key);
  else select jsonb_build_object('definition',pg_get_triggerdef(t.oid),'function',pg_get_functiondef(t.tgfoid),'enabled',t.tgenabled) into current_value from pg_trigger t join pg_class c on c.oid=t.tgrelid where not t.tgisinternal and c.relname||'.'||t.tgname=r.key;
  end if;
  if current_value is distinct from r.value then raise exception '既存のRLS・権限・保護トリガーが変化しました。全体を中止します'; end if;
 end loop;
end $guard$;

-- END ORIGINAL 0040_event_fixed_pairs.sql


-- BEGIN ORIGINAL 0041_atomic_round_lineups.sql (only outer transaction boundaries removed)
-- 手動適用専用。事前確認・DB外バックアップ・復元確認後に全体を実行する。
set local lock_timeout='5s';
set local statement_timeout='60s';
lock table public.events,public.rounds,public.matches,public.match_players,public.match_results in share row exclusive mode;
do $$begin
 if current_user in('anon','authenticated','service_role') or to_regnamespace('lineup_private') is not null
 or to_regprocedure('public.create_fixed_pair_round(uuid,bigint,integer,integer,text,uuid[],jsonb,uuid)') is null
 then raise exception '適用ロール・0040適用状態・既存オブジェクトを確認してください'; end if;
end$$;
create schema lineup_private;
revoke all on schema lineup_private from public,anon,authenticated,service_role;
create table lineup_private.release_control(singleton boolean primary key default true check(singleton),editing_enabled boolean not null default false);
insert into lineup_private.release_control values(true,false);
create table public.friendly_round_lineup_state(
 round_id uuid primary key references public.rounds(id) on delete cascade,
 event_id uuid not null references public.events(id) on delete cascade,
 revision bigint not null check(revision>0)
);
create index friendly_round_lineup_event on public.friendly_round_lineup_state(event_id);
-- 監査をCASCADEで消さず、開催IDの再利用も防ぐ。通常画面の論理削除は維持する。
create table public.friendly_match_operations(
 request_id uuid primary key,actor_id uuid not null,event_id uuid not null references public.events(id) on delete restrict,round_id uuid,
 kind text not null check(kind in('lineup','score','generate')),body jsonb not null,
 before_state jsonb,result jsonb not null,changed_rows integer not null default 0,
 created_at timestamptz not null default now()
);
alter table public.friendly_round_lineup_state enable row level security;
alter table public.friendly_match_operations enable row level security;
revoke all on public.friendly_round_lineup_state,public.friendly_match_operations from public,anon,authenticated,service_role;
revoke all on all tables in schema lineup_private from public,anon,authenticated,service_role;

create function lineup_private.can_operate(p_event uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select coalesce(auth.uid() is not null and exists(select 1 from public.events e where e.id=p_event and e.event_mode='auto' and not e.is_deleted
 and (public.is_super_user() or (e.club_id is null and e.created_by_auth_user_id=auth.uid()) or exists(
 select 1 from public.club_members cm left join public.player_profiles pp on pp.id=cm.player_profile_id
 where cm.club_id=e.club_id and cm.is_active and (cm.profile_id=auth.uid() or pp.linked_auth_user_id=auth.uid())))),false)
$$;
create function lineup_private.lock_event(p_event uuid) returns public.events
language plpgsql security definer set search_path='' as $$declare e public.events;begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'READ COMMITTEDで実行してください'; end if;
 select * into e from public.events where id=p_event for update;
 if not found or not lineup_private.can_operate(p_event) then raise exception 'この開催を操作する権限がありません' using errcode='42501'; end if;
 return e;
end$$;
create function lineup_private.eligible(p_event uuid) returns uuid[]
language sql stable security definer set search_path='' as $$
 select coalesce(array_agg(p.id order by p.id),'{}'::uuid[]) from public.event_participants p join public.events e on e.id=p.event_id
 where p.event_id=p_event and p.status='active' and (e.club_id is null or p.participant_type='guest' or exists(
 select 1 from public.club_members cm join public.player_profiles pp on pp.id=coalesce(cm.player_profile_id,cm.profile_id)
 where cm.club_id=e.club_id and cm.is_active and pp.is_active and pp.id=coalesce(p.player_profile_id,p.profile_id)))
$$;
create function lineup_private.players(p_match uuid) returns jsonb
language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('participant_id',participant_id,'team',team) order by team,participant_id),'[]'::jsonb)
 from public.match_players where match_id=p_match
$$;
create function lineup_private.score(p_match uuid) returns jsonb
language sql stable security definer set search_path='' as $$
 select jsonb_build_object('completed',m.completed,'results',coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'score_a',r.score_a,'score_b',r.score_b,'winner_team',r.winner_team) order by r.id) from public.match_results r where r.match_id=m.id),'[]'::jsonb)) from public.matches m where m.id=p_match
$$;
create function lineup_private.revision(p_event uuid) returns bigint
language sql stable security definer set search_path='' as $$select count(*) from public.friendly_match_operations where event_id=p_event and kind='lineup'$$;
create function public.get_friendly_lineup_versions(p_event_id uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$begin
 if not lineup_private.can_operate(p_event_id) then raise exception 'この開催を操作する権限がありません' using errcode='42501';end if;
 return jsonb_build_object('version',1,'editing_enabled',(select editing_enabled from lineup_private.release_control),'event_revision',lineup_private.revision(p_event_id),
 'rounds',coalesce((select jsonb_agg(jsonb_build_object('round_id',round_id,'revision',revision) order by round_id) from public.friendly_round_lineup_state where event_id=p_event_id),'[]'::jsonb));
end$$;
create function lineup_private.snapshot(p_event uuid,p_round uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$declare eligible uuid[];known uuid[];a public.event_fixed_pair_rounds;reason text;begin
 if not exists(select 1 from public.rounds where id=p_round and event_id=p_event) then raise exception 'Roundが見つかりません';end if;
 eligible:=lineup_private.eligible(p_event);
 select * into a from public.event_fixed_pair_rounds where round_id=p_round and event_id=p_event;
 if found then
  if jsonb_array_length(a.effective_pairs)>0 or jsonb_array_length(a.applied_pairs)>0 or jsonb_array_length(a.split_pairs)>0 then reason:='このRoundは固定ペアの使用履歴があるためメンバー変更できません。固定設定・履歴は保持されます。';end if;
  select coalesce(array_agg(x order by x),'{}'::uuid[]) into eligible from unnest(eligible) x where x=any(a.eligible_ids);
 else
  -- グループなしの新生成にも、要求監査に当時の参加可能者がある。
  select array(select x::uuid from jsonb_array_elements_text(o.body->'activeIds') x) into known from public.friendly_match_operations o where o.event_id=p_event and o.round_id=p_round and o.kind='generate' order by o.created_at limit 1;
  if found then select coalesce(array_agg(x order by x),'{}'::uuid[]) into eligible from unnest(eligible) x where x=any(known);end if;
 end if;
 return jsonb_build_object('event_id',p_event,'round_id',p_round,'round_number',(select round_number from public.rounds where id=p_round),
 'event_revision',lineup_private.revision(p_event),'revision',coalesce((select revision from public.friendly_round_lineup_state where round_id=p_round),0),
 'last_round',(select max(round_number) from public.rounds where event_id=p_event),'status',(select status from public.events where id=p_event),
 'court_count',(select court_count from public.events where id=p_event),'fixed',fixed_pair_private.state(p_event,true),
 'audit',case when a.round_id is not null then to_jsonb(a) else null end,'eligible',eligible,'blocked_reason',reason,
 'people',coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'name',coalesce(pp.display_name,pr.display_name,p.guest_name,'選手名未設定'),'status',p.status) order by p.id)
 from public.event_participants p left join public.player_profiles pp on pp.id=p.player_profile_id left join public.profiles pr on pr.id=p.profile_id where p.event_id=p_event),'[]'::jsonb),
 'cards',coalesce((select jsonb_agg(jsonb_build_object('id',m.id,'court_number',m.court_number,'players',lineup_private.players(m.id),'completed',m.completed,'result',lineup_private.score(m.id)->'results') order by m.court_number,m.id) from public.matches m where m.round_id=p_round and m.event_id=p_event),'[]'::jsonb));
end$$;
create function public.get_friendly_round_lineup(p_event_id uuid,p_round_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$declare e public.events;begin
 e:=lineup_private.lock_event(p_event_id);
 return lineup_private.snapshot(p_event_id,p_round_id);
end$$;

create function public.replace_friendly_round_lineup(p_event_id uuid,p_round_id uuid,p_expected jsonb,p_cards jsonb,p_request_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare e public.events;prior public.friendly_match_operations;body jsonb;before_state jsonb;after_state jsonb;c jsonb;original jsonb;
 ids uuid[]:='{}';played uuid[]:='{}';eligible uuid[];row_count integer:=0;n integer;v_revision bigint;
begin
 e:=lineup_private.lock_event(p_event_id);
 body:=jsonb_build_object('round',p_round_id,'expected',p_expected,'cards',p_cards);
 if p_request_id is null then raise exception '操作IDが必要です';end if;
 select * into prior from public.friendly_match_operations where request_id=p_request_id;
 if found then
  if prior.actor_id<>auth.uid() or prior.kind<>'lineup' or prior.event_id<>p_event_id or prior.body is distinct from body then raise exception '操作IDの再利用内容が一致しません';end if;
  return prior.result;
 end if;
 if (select editing_enabled from lineup_private.release_control) is not true then raise exception 'メンバー変更は現在停止中です';end if;
 if e.status<>'active' then raise exception '終了済みの開催は変更できません';end if;
 -- 参加状態変更とは行ロックで直列化。既存のstatus更新経路へイベントロックを追加しない。
 perform 1 from public.event_participants where event_id=p_event_id order by id for share;
 before_state:=lineup_private.snapshot(p_event_id,p_round_id);
 if before_state is distinct from p_expected then raise exception '構成・スコア・参加状態・Roundが変更されています。最新データを確認してください' using errcode='40001';end if;
 if before_state->>'blocked_reason' is not null then raise exception '%',before_state->>'blocked_reason';end if;
 if exists(select 1 from public.matches where round_id=p_round_id group by court_number having count(*)>1 or court_number not between 1 and 5) then raise exception 'コート構成が不正です。管理者が確認してください';end if;
 select coalesce(array_agg(x::uuid),'{}'::uuid[]) into eligible from jsonb_array_elements_text(before_state->'eligible') x;
 if jsonb_typeof(p_cards) is distinct from 'array' or jsonb_array_length(p_cards)<>jsonb_array_length(before_state->'cards') or jsonb_array_length(p_cards)=0 then raise exception 'Round全体のカードが一致しません';end if;
 for c in select value from jsonb_array_elements(p_cards) loop
  if jsonb_typeof(c) is distinct from 'object' or exists(select 1 from jsonb_object_keys(c) k where k not in('id','players')) then raise exception 'カードの形式を確認してください';end if;
  select value into original from jsonb_array_elements(before_state->'cards') where value->>'id'=c->>'id';
  if original is null or jsonb_array_length(original->'players')<>4 or (select count(*) from jsonb_array_elements(original->'players') p where p->>'team'='A')<>2 or (select count(*) from jsonb_array_elements(original->'players') p where p->>'team'='B')<>2 or (c->>'id')::uuid=any(ids) then raise exception '対象カードが一致しません';end if;
  ids:=array_append(ids,(c->>'id')::uuid);
  if jsonb_typeof(c->'players') is distinct from 'array' or jsonb_array_length(c->'players')<>4
   or (select count(*) from jsonb_array_elements(c->'players') p where p->>'team'='A')<>2
   or (select count(*) from jsonb_array_elements(c->'players') p where p->>'team'='B')<>2 then raise exception '各ペア2名、1試合4名を指定してください';end if;
  if exists(select 1 from jsonb_array_elements(c->'players') p where jsonb_typeof(p) is distinct from 'object' or p->>'participant_id' is null or exists(select 1 from jsonb_object_keys(p) k where k not in('participant_id','team'))) then raise exception '選手の形式が不正です';end if;
  select array_agg((p->>'participant_id')::uuid) into played from jsonb_array_elements(c->'players') p;
  if (select count(*) from public.event_participants where event_id=p_event_id and id=any(played))<>4 then raise exception '別開催の選手が含まれています';end if;
  if (select count(distinct x) from unnest(played) x)<>4 then raise exception '選手が重複しています';end if;
  if (select jsonb_agg(p order by p->>'team',p->>'participant_id') from jsonb_array_elements(c->'players') p) is distinct from original->'players' then
   if (original->>'completed')::boolean or jsonb_array_length(original->'result')>0 then raise exception 'スコア入力済みのカードは変更できません';end if;
   if not(played<@eligible) then raise exception '変更するカードには当該Roundの参加可能な選手を指定してください';end if;
   -- 行ID・team・match_idを維持してスロットの選手参照だけを更新する。
   with slots as(select id,row_number() over(order by team,id) pos from public.match_players where match_id=(c->>'id')::uuid),
   desired as(select (p->>'participant_id')::uuid pid,row_number() over(order by p->>'team',p->>'participant_id') pos from jsonb_array_elements(c->'players') p)
   update public.match_players mp set participant_id=d.pid from slots s join desired d using(pos) where mp.id=s.id;
   get diagnostics n=row_count;if n<>4 then raise exception '出場者行数が一致しません';end if;row_count:=row_count+n;
   if lineup_private.players((c->>'id')::uuid) is distinct from (select jsonb_agg(p order by p->>'team',p->>'participant_id') from jsonb_array_elements(c->'players') p) then raise exception '保存後の構成が一致しません';end if;
  end if;
 end loop;
 select array_agg((p->>'participant_id')::uuid) into played from jsonb_array_elements(p_cards) z cross join lateral jsonb_array_elements(z->'players') p;
 if (select count(distinct x) from unnest(played) x)<>cardinality(played) then raise exception '同じRoundに選手が重複しています';end if;
 if row_count=0 then raise exception '変更がありません';end if;
 -- 有効固定のない既知の参加履歴だけ、実際の出場者に合わせる。不明な過去の参加機会は作らない。
 update public.event_fixed_pair_rounds set played_ids=(select array_agg(x order by x) from unnest(played) x) where round_id=p_round_id;
 if e.club_id is not null then insert into public.event_fixed_pair_state(event_id,revision) values(p_event_id,1) on conflict(event_id) do update set revision=public.event_fixed_pair_state.revision+1;end if;
 insert into public.friendly_round_lineup_state values(p_round_id,p_event_id,1) on conflict(round_id) do update set revision=public.friendly_round_lineup_state.revision+1 returning revision into v_revision;
 after_state:=lineup_private.snapshot(p_event_id,p_round_id)||jsonb_build_object('event_revision',lineup_private.revision(p_event_id)+1);
 insert into public.friendly_match_operations(request_id,actor_id,event_id,round_id,kind,body,before_state,result,changed_rows)
 values(p_request_id,auth.uid(),p_event_id,p_round_id,'lineup',body,before_state,jsonb_build_object('request_id',p_request_id,'snapshot',after_state),row_count);
 return jsonb_build_object('request_id',p_request_id,'snapshot',after_state);
end$$;

create function public.save_friendly_match_score(p_event_id uuid,p_match_id uuid,p_revision bigint,p_players jsonb,p_expected_score jsonb,p_a integer,p_b integer,p_request_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare e public.events;m public.matches;prior public.friendly_match_operations;body jsonb;result_id uuid;outcome jsonb;win text;before_score jsonb;
begin
 e:=lineup_private.lock_event(p_event_id);
 body:=jsonb_build_object('match',p_match_id,'revision',p_revision,'players',p_players,'expected_score',p_expected_score,'a',p_a,'b',p_b);
 if p_request_id is null then raise exception '操作IDが必要です';end if;
 select * into prior from public.friendly_match_operations where request_id=p_request_id;
 if found then
  if prior.actor_id<>auth.uid() or prior.kind<>'score' or prior.event_id<>p_event_id or prior.body is distinct from body then raise exception '操作IDの再利用内容が一致しません';end if;
  return prior.result;
 end if;
 select * into m from public.matches where id=p_match_id and event_id=p_event_id;
 if not found or e.status<>'active' then raise exception '開催中の試合のみ保存できます';end if;
 if p_a is null or p_b is null then raise exception '両チームのスコアが必要です';end if;
 before_score:=lineup_private.score(p_match_id);
 if jsonb_array_length(before_score->'results')>1 then raise exception '結果が複数あります。管理者の確認が必要です';end if;
 if (select count(*)<>4 or count(distinct mp.participant_id)<>4 or count(*) filter(where mp.team='A')<>2 or count(*) filter(where mp.team='B')<>2 or count(ep.id)<>4
 from public.match_players mp left join public.event_participants ep on ep.id=mp.participant_id and ep.event_id=p_event_id where mp.match_id=p_match_id) then raise exception '試合の構成が不正です。管理者が確認してください';end if;
 if p_revision is distinct from coalesce((select revision from public.friendly_round_lineup_state where round_id=m.round_id),0)
 or p_players is distinct from lineup_private.players(p_match_id) or p_expected_score is distinct from before_score then
 raise exception '構成または結果が変更されています。最新の選手を確認し、スコアを再入力してください（再試行では構成を置き換えません）' using errcode='40001';end if;
 win:=case when p_a=p_b then 'draw' when p_a>p_b then 'A' else 'B' end;
 select id into result_id from public.match_results where match_id=p_match_id;
 if result_id is null then insert into public.match_results(match_id,score_a,score_b,winner_team) values(p_match_id,p_a,p_b,win) returning id into result_id;
 else update public.match_results set score_a=p_a,score_b=p_b,winner_team=win where id=result_id;end if;
 update public.matches set completed=true where id=p_match_id;
 outcome:=jsonb_build_object('request_id',p_request_id,'match_id',p_match_id,'result',jsonb_build_object('id',result_id,'score_a',p_a,'score_b',p_b,'winner_team',win));
 insert into public.friendly_match_operations(request_id,actor_id,event_id,round_id,kind,body,before_state,result,changed_rows) values(p_request_id,auth.uid(),p_event_id,m.round_id,'score',body,before_score,outcome,2);
 return outcome;
end$$;

-- 新旧クライアントの書込みを開催行で直列化。編集済みRoundの旧スコア・旧構成変更は拒否する。
-- INVOKERでRPCの所有者DMLと区別し、参照・ロックだけを限定DEFINERへ委譲する。
create function lineup_private.check_direct(p_event uuid,p_round uuid,p_kind text,p_match uuid default null) returns void
language plpgsql security definer set search_path='' as $$declare e public.events;begin
 select * into e from public.events where id=p_event for update;
 if not found or e.event_mode<>'auto' then return;end if;
 if not lineup_private.can_operate(p_event) then raise exception '開催の操作権限がありません' using errcode='42501';end if;
 if (p_kind in('score','lineup') and exists(select 1 from public.friendly_round_lineup_state where round_id=p_round))
 or (p_kind='round' and exists(select 1 from public.friendly_match_operations where event_id=p_event and kind='lineup')) then
 raise exception '編集済みの開催は対応済み画面の専用保存を使用してください。再読み込みしてください' using errcode='42501';end if;
 if p_kind='new_score' and exists(select 1 from public.match_results where match_id=p_match) then raise exception '結果は既に登録されています。再読み込みしてください' using errcode='23505';end if;
end$$;
create function lineup_private.guard_direct() returns trigger language plpgsql set search_path='' as $$
declare v_event uuid;v_round uuid;v_match uuid;kind text:='other';begin
 if current_user not in('anon','authenticated') then if TG_OP='DELETE' then return old;else return new;end if;end if;
 if TG_TABLE_NAME='rounds' then v_event:=coalesce(new.event_id,old.event_id);v_round:=coalesce(new.id,old.id);if TG_OP='INSERT' then kind:='round';end if;
 elsif TG_TABLE_NAME='matches' then v_event:=coalesce(new.event_id,old.event_id);v_round:=coalesce(new.round_id,old.round_id);v_match:=coalesce(new.id,old.id);
  if TG_OP='INSERT' then kind:='lineup';elsif TG_OP='UPDATE' and new.completed is distinct from old.completed then kind:='score';end if;
 else
  v_match:=coalesce(new.match_id,old.match_id);select event_id,round_id into v_event,v_round from public.matches where id=v_match;
  if TG_OP<>'DELETE' then if TG_TABLE_NAME='match_results' then kind:='score';else kind:='lineup';end if;end if;
 end if;
 perform lineup_private.check_direct(v_event,v_round,kind,v_match);
 if TG_TABLE_NAME='match_results' and TG_OP='INSERT' then perform lineup_private.check_direct(v_event,v_round,'new_score',v_match);end if;
 if TG_OP='DELETE' then return old;else return new;end if;
end$$;
create trigger lineup_legacy_round before insert or update or delete on public.rounds for each row execute function lineup_private.guard_direct();
create trigger lineup_legacy_match before insert or update or delete on public.matches for each row execute function lineup_private.guard_direct();
create trigger lineup_legacy_players before insert or update or delete on public.match_players for each row execute function lineup_private.guard_direct();
create trigger lineup_legacy_score before insert or update or delete on public.match_results for each row execute function lineup_private.guard_direct();

-- 旧RPCは未編集の開催だけに限定する。実装本体は変更せず非公開へ移動する。
-- GUCの自己申告によるバイパスを設けず、新RPCだけが非公開の元実装を呼ぶ。
alter function public.create_fixed_pair_round(uuid,bigint,integer,integer,text,uuid[],jsonb,uuid) rename to create_fixed_pair_round_v40;
alter function public.create_fixed_pair_round_v40(uuid,bigint,integer,integer,text,uuid[],jsonb,uuid) set schema lineup_private;
create function public.create_fixed_pair_round(p_event_id uuid,p_expected_revision bigint,p_last_round integer,p_court_count integer,p_mode text,p_active_ids uuid[],p_matches jsonb,p_request_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$begin
 perform lineup_private.lock_event(p_event_id);
 if exists(select 1 from public.friendly_match_operations where event_id=p_event_id and kind='lineup') then raise exception '入替済みの開催は対応済み画面から生成してください' using errcode='42501';end if;
 return lineup_private.create_fixed_pair_round_v40(p_event_id,p_expected_revision,p_last_round,p_court_count,p_mode,p_active_ids,p_matches,p_request_id);
end$$;

-- 生成器は変更せず保存だけを原子化。履歴を読む前の入替版数を要求する。
create function public.create_friendly_round(p_request jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare e public.events;prior public.friendly_match_operations;event_id uuid;req uuid;v_round uuid;v_match uuid;outcome jsonb;c jsonb;
 active uuid[];played uuid[]:='{}';part uuid[];courts integer;court_ids integer[]:='{}';last_round integer;team text;
begin
 event_id:=(p_request->>'eventId')::uuid;req:=(p_request->>'requestId')::uuid;
 e:=lineup_private.lock_event(event_id);
 if req is null then raise exception '操作IDが必要です';end if;
 select * into prior from public.friendly_match_operations where request_id=req;
 if found then
  if prior.actor_id<>auth.uid() or prior.kind<>'generate' or prior.event_id<>event_id or prior.body is distinct from p_request then raise exception '操作IDの再利用内容が一致しません';end if;
  return prior.result;
 end if;
 if (p_request->>'lineupRevision')::bigint is distinct from lineup_private.revision(event_id) then raise exception 'メンバー構成が変更されています。履歴を再取得して生成してください' using errcode='40001';end if;
 if e.club_id is not null then
  outcome:=lineup_private.create_fixed_pair_round_v40(event_id,(p_request->>'revision')::bigint,(p_request->>'lastRound')::integer,(p_request->>'courtCount')::integer,p_request->>'mode',
  array(select x::uuid from jsonb_array_elements_text(p_request->'activeIds') x),p_request->'matches',req);
  v_round:=(outcome->>'round_id')::uuid;
 else
  if e.status<>'active' or e.court_count is distinct from (p_request->>'courtCount')::integer then raise exception '開催状態・コート数が変更されています' using errcode='40001';end if;
  select coalesce(max(round_number),0) into last_round from public.rounds where rounds.event_id=e.id;
  if last_round is distinct from (p_request->>'lastRound')::integer then raise exception 'Roundが変更されています' using errcode='40001';end if;
  perform 1 from public.event_participants where event_participants.event_id=e.id order by id for share;
  active:=lineup_private.eligible(e.id);
  if cardinality(active) not between 4 and 20 or (select array_agg(x::uuid order by x::uuid) from jsonb_array_elements_text(p_request->'activeIds') x) is distinct from active then raise exception '参加状態が変更されています' using errcode='40001';end if;
  if p_request->>'mode' is null or p_request->>'mode' not in('normal','balance','rival') then raise exception '生成モードが不正です';end if;
  if p_request->>'mode'<>'normal' and (select count(*) from public.matches m where m.event_id=e.id and m.completed
   and (select count(*)=4 and count(distinct mp.participant_id)=4 and count(*) filter(where mp.team='A')=2 and count(*) filter(where mp.team='B')=2 from public.match_players mp where mp.match_id=m.id)
   and (select count(*)=1 and bool_and(score_a>=0 and score_b>=0) from public.match_results where match_id=m.id))<10 then raise exception '特別モードにはスコア登録済み10試合が必要です';end if;
  courts:=least(e.court_count,cardinality(active)/4);
  if jsonb_typeof(p_request->'matches') is distinct from 'array' or jsonb_array_length(p_request->'matches')<>courts then raise exception '試合数が不正です';end if;
  for c in select value from jsonb_array_elements(p_request->'matches') loop
   if jsonb_typeof(c->'teamA') is distinct from 'array' or jsonb_typeof(c->'teamB') is distinct from 'array' or jsonb_array_length(c->'teamA')<>2 or jsonb_array_length(c->'teamB')<>2
   or (c->>'court')::integer not between 1 and courts or (c->>'court')::integer=any(court_ids) then raise exception 'コート・2対2の構成を確認してください';end if;
   court_ids:=array_append(court_ids,(c->>'court')::integer);
   select array_agg(x::uuid) into part from jsonb_array_elements_text((c->'teamA')||(c->'teamB')) x;played:=played||part;
  end loop;
  if cardinality(played)<>courts*4 or (select count(distinct x) from unnest(played) x)<>courts*4 or not(played<@active) then raise exception '選手重複または参加状態を確認してください';end if;
  insert into public.rounds(event_id,round_number) values(e.id,last_round+1) returning id into v_round;
  for c in select value from jsonb_array_elements(p_request->'matches') loop
   insert into public.matches(event_id,round_id,court_number,completed) values(e.id,v_round,(c->>'court')::integer,false) returning id into v_match;
   foreach team in array array['teamA','teamB'] loop
    insert into public.match_players(match_id,participant_id,team) select v_match,x::uuid,case when team='teamA' then 'A' else 'B' end from jsonb_array_elements_text(c->team) x;
   end loop;
  end loop;
  outcome:=jsonb_build_object('event_id',e.id,'request_id',req,'round_id',v_round,'round_number',last_round+1);
 end if;
 insert into public.friendly_match_operations(request_id,actor_id,event_id,round_id,kind,body,result,changed_rows) values(req,auth.uid(),e.id,v_round,'generate',p_request,outcome,1+5*jsonb_array_length(p_request->'matches'));
 return outcome;
end$$;

revoke all on all functions in schema lineup_private from public,anon,authenticated,service_role;
grant usage on schema lineup_private to authenticated;
grant execute on function lineup_private.can_operate(uuid),lineup_private.check_direct(uuid,uuid,text,uuid) to authenticated;
revoke all on function public.create_fixed_pair_round(uuid,bigint,integer,integer,text,uuid[],jsonb,uuid),public.get_friendly_lineup_versions(uuid),public.get_friendly_round_lineup(uuid,uuid),public.replace_friendly_round_lineup(uuid,uuid,jsonb,jsonb,uuid),public.save_friendly_match_score(uuid,uuid,bigint,jsonb,jsonb,integer,integer,uuid),public.create_friendly_round(jsonb) from public,anon,authenticated,service_role;
grant execute on function public.create_fixed_pair_round(uuid,bigint,integer,integer,text,uuid[],jsonb,uuid),public.get_friendly_lineup_versions(uuid),public.get_friendly_round_lineup(uuid,uuid),public.replace_friendly_round_lineup(uuid,uuid,jsonb,jsonb,uuid),public.save_friendly_match_score(uuid,uuid,bigint,jsonb,jsonb,integer,integer,uuid),public.create_friendly_round(jsonb) to authenticated;
grant select on public.friendly_round_lineup_state,public.friendly_match_operations to authenticated;
create policy friendly_lineup_state_read on public.friendly_round_lineup_state for select to authenticated using(lineup_private.can_operate(event_id));
create policy friendly_match_operations_read on public.friendly_match_operations for select to authenticated using(lineup_private.can_operate(event_id));
notify pgrst,'reload schema';

-- END ORIGINAL 0041_atomic_round_lineups.sql


-- BEGIN ORIGINAL 0042_round_lineup_safety.sql (only outer transaction boundaries removed)
-- 0041を変更せず安全性を補完する。0041の直後、新アプリ反映前に全体を適用する。
set local lock_timeout='5s';
set local statement_timeout='60s';
lock table public.events,public.rounds,public.matches,public.match_players,public.match_results in share row exclusive mode;
do $$begin
 if current_user in('anon','authenticated','service_role') or to_regprocedure('public.replace_friendly_round_lineup(uuid,uuid,jsonb,jsonb,uuid)') is null
 then raise exception '適用ロールと0041の適用状態を確認してください';end if;
 if (select editing_enabled from lineup_private.release_control) is not false then raise exception '入替を停止してから適用してください';end if;
end$$;
alter table public.friendly_match_operations drop constraint friendly_match_operations_kind_check;
alter table public.friendly_match_operations add constraint friendly_match_operations_kind_check check(kind in('lineup','score','generate','delete'));
create or replace function lineup_private.revision(p_event uuid) returns bigint
language sql stable security definer set search_path='' as $$select count(*) from public.friendly_match_operations where event_id=p_event and kind in('lineup','delete')$$;
create or replace function lineup_private.snapshot(p_event uuid,p_round uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$declare eligible uuid[];known uuid[];a public.event_fixed_pair_rounds;reason text;begin
 if not exists(select 1 from public.rounds where id=p_round and event_id=p_event) then raise exception 'Roundが見つかりません';end if;
 eligible:=lineup_private.eligible(p_event);
 select * into a from public.event_fixed_pair_rounds where round_id=p_round and event_id=p_event;
 if found then
  if jsonb_array_length(a.effective_pairs)>0 or jsonb_array_length(a.applied_pairs)>0 or jsonb_array_length(a.split_pairs)>0 then reason:='このRoundは固定ペアの使用履歴があるためメンバー変更できません。固定設定・履歴は保持されます。';end if;
  select coalesce(array_agg(x order by x),'{}'::uuid[]) into eligible from unnest(eligible) x where x=any(a.eligible_ids);
 else
  -- グループなしの新生成にも、要求監査に当時の参加可能者がある。
  select array(select x::uuid from jsonb_array_elements_text(o.body->'activeIds') x) into known from public.friendly_match_operations o where o.event_id=p_event and o.round_id=p_round and o.kind='generate' order by o.created_at limit 1;
  if found then select coalesce(array_agg(x order by x),'{}'::uuid[]) into eligible from unnest(eligible) x where x=any(known);
  else eligible:='{}'::uuid[];reason:='生成時の参加可能者の記録がないため、このRoundはメンバー変更できません。過去の参加状態は推測しません。';end if;
 end if;
 return jsonb_build_object('event_id',p_event,'round_id',p_round,'round_number',(select round_number from public.rounds where id=p_round),
 'event_revision',lineup_private.revision(p_event),'revision',coalesce((select revision from public.friendly_round_lineup_state where round_id=p_round),0),
 'last_round',(select max(round_number) from public.rounds where event_id=p_event),'status',(select status from public.events where id=p_event),
 'court_count',(select court_count from public.events where id=p_event),'fixed',fixed_pair_private.state(p_event,true),
 'audit',case when a.round_id is not null then to_jsonb(a) else null end,'eligible',eligible,'blocked_reason',reason,
 'people',coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'name',coalesce(pp.display_name,pr.display_name,p.guest_name,'選手名未設定'),'status',p.status) order by p.id)
 from public.event_participants p left join public.player_profiles pp on pp.id=p.player_profile_id left join public.profiles pr on pr.id=p.profile_id where p.event_id=p_event),'[]'::jsonb),
 'cards',coalesce((select jsonb_agg(jsonb_build_object('id',m.id,'court_number',m.court_number,'players',lineup_private.players(m.id),'completed',m.completed,'result',lineup_private.score(m.id)->'results') order by m.court_number,m.id) from public.matches m where m.round_id=p_round and m.event_id=p_event),'[]'::jsonb));
end$$;
create or replace function lineup_private.check_direct(p_event uuid,p_round uuid,p_kind text,p_match uuid default null) returns void
language plpgsql security definer set search_path='' as $$declare e public.events;begin
 select * into e from public.events where id=p_event for update;
 if not found or e.event_mode<>'auto' then return;end if;
 if not lineup_private.can_operate(p_event) then raise exception '開催の操作権限がありません' using errcode='42501';end if;
 if p_kind='delete' then raise exception '試合の削除は対応済み画面の専用削除を使用してください。再読み込みしてください' using errcode='42501';end if;
 if (p_kind in('score','lineup') and exists(select 1 from public.friendly_round_lineup_state where round_id=p_round))
 or (p_kind='round' and exists(select 1 from public.friendly_match_operations where event_id=p_event and kind in('lineup','delete'))) then
 raise exception '編集済みの開催は対応済み画面の専用保存を使用してください。再読み込みしてください' using errcode='42501';end if;
 if p_kind='new_score' and exists(select 1 from public.match_results where match_id=p_match) then raise exception '結果は既に登録されています。再読み込みしてください' using errcode='23505';end if;
end$$;
create or replace function lineup_private.guard_direct() returns trigger language plpgsql set search_path='' as $$
declare v_event uuid;v_round uuid;v_match uuid;kind text:='other';begin
 if current_user not in('anon','authenticated') then if TG_OP='DELETE' then return old;else return new;end if;end if;
 if TG_TABLE_NAME='rounds' then v_event:=coalesce(new.event_id,old.event_id);v_round:=coalesce(new.id,old.id);if TG_OP='INSERT' then kind:='round';end if;
 elsif TG_TABLE_NAME='matches' then v_event:=coalesce(new.event_id,old.event_id);v_round:=coalesce(new.round_id,old.round_id);v_match:=coalesce(new.id,old.id);
  if TG_OP='INSERT' then kind:='lineup';elsif TG_OP='UPDATE' and new.completed is distinct from old.completed then kind:='score';end if;
 else
  v_match:=coalesce(new.match_id,old.match_id);select event_id,round_id into v_event,v_round from public.matches where id=v_match;
  if TG_OP<>'DELETE' then if TG_TABLE_NAME='match_results' then kind:='score';else kind:='lineup';end if;end if;
 end if;
 if TG_OP='DELETE' then kind:='delete';end if;
 perform lineup_private.check_direct(v_event,v_round,kind,v_match);
 if TG_TABLE_NAME='match_results' and TG_OP='INSERT' then perform lineup_private.check_direct(v_event,v_round,'new_score',v_match);end if;
 if TG_OP='DELETE' then return old;else return new;end if;
end$$;
create or replace function public.create_fixed_pair_round(p_event_id uuid,p_expected_revision bigint,p_last_round integer,p_court_count integer,p_mode text,p_active_ids uuid[],p_matches jsonb,p_request_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$begin
 perform lineup_private.lock_event(p_event_id);
 if exists(select 1 from public.friendly_match_operations where event_id=p_event_id and kind in('lineup','delete')) then raise exception '入替済みの開催は対応済み画面から生成してください' using errcode='42501';end if;
 return lineup_private.create_fixed_pair_round_v40(p_event_id,p_expected_revision,p_last_round,p_court_count,p_mode,p_active_ids,p_matches,p_request_id);
end$$;


-- 表示時のRound全体と照合し、子行・空Round・番号詰め・監査を一度で確定する。
-- 削除済み要求の再送は、同じ本人・同じ期待値に限り成功結果を返す。
create function public.delete_friendly_match(p_event_id uuid,p_match_id uuid,p_expected jsonb,p_request_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare e public.events;m public.matches;prior public.friendly_match_operations;body jsonb;before_state jsonb;outcome jsonb;r record;n integer;changes integer:=0;removed_round boolean:=false;
begin
 e:=lineup_private.lock_event(p_event_id);
 body:=jsonb_build_object('match',p_match_id,'expected',p_expected);
 if p_request_id is null then raise exception '操作IDが必要です';end if;
 select * into prior from public.friendly_match_operations where request_id=p_request_id;
 if found then
  if prior.actor_id<>auth.uid() or prior.kind<>'delete' or prior.event_id<>p_event_id or prior.body is distinct from body then raise exception '操作IDの再利用内容が一致しません';end if;
  return prior.result;
 end if;
 select * into m from public.matches where id=p_match_id and event_id=p_event_id;
 if not found or e.status<>'active' then raise exception '開催中の試合のみ削除できます';end if;
 before_state:=lineup_private.snapshot(p_event_id,m.round_id);
 if before_state is distinct from p_expected then raise exception '構成・スコア・参加状態・Roundが変更されています。確認し直してください' using errcode='40001';end if;
 delete from public.match_results where match_id=m.id;get diagnostics n=row_count;changes:=changes+n;
 delete from public.match_players where match_id=m.id;get diagnostics n=row_count;changes:=changes+n;
 delete from public.matches where id=m.id;get diagnostics n=row_count;if n<>1 then raise exception '削除対象の件数が一致しません';end if;changes:=changes+n;
 if not exists(select 1 from public.matches where round_id=m.round_id) then
  delete from public.rounds where id=m.round_id;get diagnostics n=row_count;if n<>1 then raise exception 'Roundの件数が一致しません';end if;changes:=changes+n;removed_round:=true;
  -- 小さい番号から更新し、既存の(event_id,round_number)一意制約を維持する。
  for r in select id,round_number from public.rounds where event_id=e.id and round_number>(before_state->>'round_number')::integer order by round_number,id for update loop
   update public.rounds set round_number=r.round_number-1 where id=r.id;changes:=changes+1;
  end loop;
 else
  insert into public.friendly_round_lineup_state values(m.round_id,e.id,1) on conflict(round_id) do update set revision=public.friendly_round_lineup_state.revision+1;
 end if;
 -- 固定使用履歴と過去の参加機会は書き換えない。空Roundの監査は既存FKのSET NULLで保持。
 if e.club_id is not null then insert into public.event_fixed_pair_state(event_id,revision) values(e.id,1) on conflict(event_id) do update set revision=public.event_fixed_pair_state.revision+1;end if;
 outcome:=jsonb_build_object('request_id',p_request_id,'match_id',m.id,'deleted',true,'removed_round',removed_round,'event_revision',lineup_private.revision(e.id)+1);
 insert into public.friendly_match_operations(request_id,actor_id,event_id,round_id,kind,body,before_state,result,changed_rows)
 values(p_request_id,auth.uid(),e.id,m.round_id,'delete',body,before_state,outcome,changes);
 return outcome;
end$$;
revoke all on function public.delete_friendly_match(uuid,uuid,jsonb,uuid) from public,anon,authenticated,service_role;
grant execute on function public.delete_friendly_match(uuid,uuid,jsonb,uuid) to authenticated;
notify pgrst,'reload schema';

-- END ORIGINAL 0042_round_lineup_safety.sql


-- BEGIN ORIGINAL 0043_match_results_one_per_match.sql (only outer transaction boundaries removed)
-- 承認済み修復・外部バックアップ・隔離試験後のみ。既存行を削除・統合しない。
set local lock_timeout='5s';
set local statement_timeout='60s';
lock table public.matches,public.match_results in share row exclusive mode;
do $$begin
 if current_user in('anon','authenticated','service_role') then raise exception '管理用接続で適用してください';end if;
 if exists(select 1 from public.match_results where match_id is not null group by match_id having count(*)>1) then raise exception '結果の重複が残っています。自動整理せず停止します';end if;
 if to_regprocedure('public.delete_friendly_match(uuid,uuid,jsonb,uuid)') is null then raise exception '0041・0042を先に適用してください';end if;
end$$;
alter table public.match_results add constraint match_results_one_per_match unique(match_id);
notify pgrst,'reload schema';

-- END ORIGINAL 0043_match_results_one_per_match.sql


-- BEGIN ORIGINAL 20261125010835_nonfixed_round_lineup_protection.sql (only outer transaction boundaries removed)
-- ChatGPT candidate ONLY; not approved for production.
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='30s';
DO $preflight$
BEGIN
 IF current_user <> 'postgres' THEN RAISE EXCEPTION 'Unexpected migration role'; END IF;
 IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=to_regprocedure('lineup_private.snapshot(uuid, uuid)')) IS DISTINCT FROM '010f705b9679387987c4cf8de06a7074' THEN RAISE EXCEPTION 'Baseline changed: lineup_private.snapshot'; END IF;
 IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=to_regprocedure('public.replace_friendly_round_lineup(uuid, uuid, jsonb, jsonb, uuid)')) IS DISTINCT FROM '08dc4dc64dc91cbc4bd043690bfc603c' THEN RAISE EXCEPTION 'Baseline changed: public.replace_friendly_round_lineup'; END IF;
END $preflight$;
CREATE OR REPLACE FUNCTION lineup_private.snapshot(p_event uuid, p_round uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$declare eligible uuid[];known uuid[];a public.event_fixed_pair_rounds;reason text;protected_ids uuid[]:='{}';begin
 if not exists(select 1 from public.rounds where id=p_round and event_id=p_event) then raise exception 'Roundが見つかりません';end if;
 eligible:=lineup_private.eligible(p_event);
 select * into a from public.event_fixed_pair_rounds where round_id=p_round and event_id=p_event;
 if found then
  IF jsonb_typeof(a.effective_pairs) IS DISTINCT FROM 'array' OR jsonb_typeof(a.applied_pairs) IS DISTINCT FROM 'array' OR jsonb_typeof(a.split_pairs) IS DISTINCT FROM 'array' OR a.eligible_ids IS NULL THEN
   reason:='固定ペア履歴を確認できないため、このRoundはメンバー変更できません。';
  ELSIF EXISTS (SELECT 1 FROM jsonb_array_elements(a.effective_pairs||a.applied_pairs||a.split_pairs) AS j(v)
    WHERE jsonb_typeof(v) IS DISTINCT FROM 'object' OR NOT coalesce((v->>'id') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',false) OR NOT coalesce((v->>'a') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',false) OR NOT coalesce((v->>'b') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',false) OR v->>'a'=v->>'b')
    OR EXISTS (SELECT 1 FROM jsonb_array_elements(a.applied_pairs) AS j(v) WHERE NOT coalesce((v->>'match_id') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',false)) THEN
   reason:='固定ペア履歴を確認できないため、このRoundはメンバー変更できません。';
  ELSE
   SELECT coalesce(array_agg(DISTINCT pid ORDER BY pid),'{}'::uuid[]) INTO protected_ids
   FROM jsonb_array_elements(a.effective_pairs||a.applied_pairs||a.split_pairs) AS j(v)
   CROSS JOIN LATERAL (VALUES ((v->>'a')::uuid),((v->>'b')::uuid)) AS members(pid);
   IF NOT (protected_ids <@ a.eligible_ids)
      OR EXISTS (SELECT 1 FROM unnest(protected_ids) AS u(pid) WHERE NOT EXISTS (SELECT 1 FROM public.event_participants ep WHERE ep.event_id=p_event AND ep.id=u.pid))
      OR EXISTS (SELECT 1 FROM jsonb_array_elements(a.applied_pairs||a.split_pairs) AS x(v) WHERE NOT EXISTS (SELECT 1 FROM jsonb_array_elements(a.effective_pairs) AS y(w) WHERE w->>'id'=v->>'id' AND w->>'a'=v->>'a' AND w->>'b'=v->>'b'))
      OR (SELECT count(*) FROM jsonb_array_elements(a.effective_pairs))*2<>cardinality(protected_ids)
      OR EXISTS (SELECT 1 FROM jsonb_array_elements(a.effective_pairs) AS x(v) GROUP BY v->>'id' HAVING count(*)>1)
      OR EXISTS (SELECT 1 FROM jsonb_array_elements(a.applied_pairs||a.split_pairs) AS x(v) GROUP BY v->>'id' HAVING count(*)>1)
   THEN reason:='固定ペア履歴を確認できないため、このRoundはメンバー変更できません。'; END IF;
  END IF;
  select coalesce(array_agg(x order by x),'{}'::uuid[]) into eligible from unnest(eligible) x where x=any(a.eligible_ids);
 else
  -- グループなしの新生成にも、要求監査に当時の参加可能者がある。
  select array(select x::uuid from jsonb_array_elements_text(o.body->'activeIds') x) into known from public.friendly_match_operations o where o.event_id=p_event and o.round_id=p_round and o.kind='generate' order by o.created_at limit 1;
  if found then select coalesce(array_agg(x order by x),'{}'::uuid[]) into eligible from unnest(eligible) x where x=any(known);
  else eligible:='{}'::uuid[];reason:='生成時の参加可能者の記録がないため、このRoundはメンバー変更できません。過去の参加状態は推測しません。';end if;
 end if;
 return jsonb_build_object('event_id',p_event,'round_id',p_round,'round_number',(select round_number from public.rounds where id=p_round),
 'event_revision',lineup_private.revision(p_event),'revision',coalesce((select revision from public.friendly_round_lineup_state where round_id=p_round),0),
 'last_round',(select max(round_number) from public.rounds where event_id=p_event),'status',(select status from public.events where id=p_event),
 'court_count',(select court_count from public.events where id=p_event),'fixed',fixed_pair_private.state(p_event,true),
 'audit',case when a.round_id is not null then to_jsonb(a) else null end,'eligible',eligible,'blocked_reason',reason,'lineup_protection_version',1,'protected_participant_ids',to_jsonb(protected_ids),
 'people',coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'name',coalesce(pp.display_name,pr.display_name,p.guest_name,'選手名未設定'),'status',p.status) order by p.id)
 from public.event_participants p left join public.player_profiles pp on pp.id=p.player_profile_id left join public.profiles pr on pr.id=p.profile_id where p.event_id=p_event),'[]'::jsonb),
 'cards',coalesce((select jsonb_agg(jsonb_build_object('id',m.id,'court_number',m.court_number,'players',lineup_private.players(m.id),'completed',m.completed,'result',lineup_private.score(m.id)->'results') order by m.court_number,m.id) from public.matches m where m.round_id=p_round and m.event_id=p_event),'[]'::jsonb));
end$function$;

CREATE OR REPLACE FUNCTION public.replace_friendly_round_lineup(p_event_id uuid, p_round_id uuid, p_expected jsonb, p_cards jsonb, p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare e public.events;prior public.friendly_match_operations;body jsonb;before_state jsonb;after_state jsonb;c jsonb;original jsonb;
 ids uuid[]:='{}';played uuid[]:='{}';eligible uuid[];protected_ids uuid[];row_count integer:=0;n integer;v_revision bigint;
begin
 e:=lineup_private.lock_event(p_event_id);
 body:=jsonb_build_object('round',p_round_id,'expected',p_expected,'cards',p_cards);
 if p_request_id is null then raise exception '操作IDが必要です';end if;
 select * into prior from public.friendly_match_operations where request_id=p_request_id;
 if found then
  if prior.actor_id<>auth.uid() or prior.kind<>'lineup' or prior.event_id<>p_event_id or prior.body is distinct from body then raise exception '操作IDの再利用内容が一致しません';end if;
  return prior.result;
 end if;
 if (select editing_enabled from lineup_private.release_control) is not true then raise exception 'メンバー変更は現在停止中です';end if;
 if e.status<>'active' then raise exception '終了済みの開催は変更できません';end if;
 -- 参加状態変更とは行ロックで直列化。既存のstatus更新経路へイベントロックを追加しない。
 perform 1 from public.event_participants where event_id=p_event_id order by id for share;
 before_state:=lineup_private.snapshot(p_event_id,p_round_id);
 if before_state is distinct from p_expected then raise exception '構成・スコア・参加状態・Roundが変更されています。最新データを確認してください' using errcode='40001';end if;
 if before_state->>'blocked_reason' is not null then raise exception '%',before_state->>'blocked_reason';end if;
 IF before_state->'lineup_protection_version' IS DISTINCT FROM '1'::jsonb OR jsonb_typeof(before_state->'protected_participant_ids') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION '固定ペア履歴を確認できません。再読み込みしてください'; END IF;
 SELECT coalesce(array_agg(x::uuid),'{}'::uuid[]) INTO protected_ids FROM jsonb_array_elements_text(before_state->'protected_participant_ids') x;
 if exists(select 1 from public.matches where round_id=p_round_id group by court_number having count(*)>1 or court_number not between 1 and 5) then raise exception 'コート構成が不正です。管理者が確認してください';end if;
 select coalesce(array_agg(x::uuid),'{}'::uuid[]) into eligible from jsonb_array_elements_text(before_state->'eligible') x;
 if jsonb_typeof(p_cards) is distinct from 'array' or jsonb_array_length(p_cards)<>jsonb_array_length(before_state->'cards') or jsonb_array_length(p_cards)=0 then raise exception 'Round全体のカードが一致しません';end if;
 for c in select value from jsonb_array_elements(p_cards) loop
  if jsonb_typeof(c) is distinct from 'object' or exists(select 1 from jsonb_object_keys(c) k where k not in('id','players')) then raise exception 'カードの形式を確認してください';end if;
  select value into original from jsonb_array_elements(before_state->'cards') where value->>'id'=c->>'id';
  if original is null or jsonb_array_length(original->'players')<>4 or (select count(*) from jsonb_array_elements(original->'players') p where p->>'team'='A')<>2 or (select count(*) from jsonb_array_elements(original->'players') p where p->>'team'='B')<>2 or (c->>'id')::uuid=any(ids) then raise exception '対象カードが一致しません';end if;
  ids:=array_append(ids,(c->>'id')::uuid);
  if jsonb_typeof(c->'players') is distinct from 'array' or jsonb_array_length(c->'players')<>4
   or (select count(*) from jsonb_array_elements(c->'players') p where p->>'team'='A')<>2
   or (select count(*) from jsonb_array_elements(c->'players') p where p->>'team'='B')<>2 then raise exception '各ペア2名、1試合4名を指定してください';end if;
  if exists(select 1 from jsonb_array_elements(c->'players') p where jsonb_typeof(p) is distinct from 'object' or p->>'participant_id' is null or exists(select 1 from jsonb_object_keys(p) k where k not in('participant_id','team'))) then raise exception '選手の形式が不正です';end if;
  select array_agg((p->>'participant_id')::uuid) into played from jsonb_array_elements(c->'players') p;
  if (select count(*) from public.event_participants where event_id=p_event_id and id=any(played))<>4 then raise exception '別開催の選手が含まれています';end if;
  if (select count(distinct x) from unnest(played) x)<>4 then raise exception '選手が重複しています';end if;
  -- Protected participants must stay on the same match/team or remain resting.
  IF (SELECT jsonb_agg(p ORDER BY p->>'team',p->>'participant_id') FROM jsonb_array_elements(c->'players') p WHERE (p->>'participant_id')::uuid=ANY(protected_ids))
     IS DISTINCT FROM
     (SELECT jsonb_agg(p ORDER BY p->>'team',p->>'participant_id') FROM jsonb_array_elements(original->'players') p WHERE (p->>'participant_id')::uuid=ANY(protected_ids))
  THEN RAISE EXCEPTION '固定ペアの選手は変更できません' USING ERRCODE='22023'; END IF;
  if (select jsonb_agg(p order by p->>'team',p->>'participant_id') from jsonb_array_elements(c->'players') p) is distinct from original->'players' then
   if (original->>'completed')::boolean or jsonb_array_length(original->'result')>0 then raise exception 'スコア入力済みのカードは変更できません';end if;
   if not(played<@eligible) then raise exception '変更するカードには当該Roundの参加可能な選手を指定してください';end if;
   -- 行ID・team・match_idを維持してスロットの選手参照だけを更新する。
   with slots as(select id,row_number() over(order by team,id) pos from public.match_players where match_id=(c->>'id')::uuid),
   desired as(select (p->>'participant_id')::uuid pid,row_number() over(order by p->>'team',p->>'participant_id') pos from jsonb_array_elements(c->'players') p)
   update public.match_players mp set participant_id=d.pid from slots s join desired d using(pos) where mp.id=s.id;
   get diagnostics n=row_count;if n<>4 then raise exception '出場者行数が一致しません';end if;row_count:=row_count+n;
   if lineup_private.players((c->>'id')::uuid) is distinct from (select jsonb_agg(p order by p->>'team',p->>'participant_id') from jsonb_array_elements(c->'players') p) then raise exception '保存後の構成が一致しません';end if;
  end if;
 end loop;
 select array_agg((p->>'participant_id')::uuid) into played from jsonb_array_elements(p_cards) z cross join lateral jsonb_array_elements(z->'players') p;
 if (select count(distinct x) from unnest(played) x)<>cardinality(played) then raise exception '同じRoundに選手が重複しています';end if;
 if row_count=0 then raise exception '変更がありません';end if;
 -- 既知の参加履歴のplayed_idsだけを実際の出場者に合わせる。固定履歴・参加機会は不変。
 update public.event_fixed_pair_rounds set played_ids=(select array_agg(x order by x) from unnest(played) x) where round_id=p_round_id;
 if e.club_id is not null then insert into public.event_fixed_pair_state(event_id,revision) values(p_event_id,1) on conflict(event_id) do update set revision=public.event_fixed_pair_state.revision+1;end if;
 insert into public.friendly_round_lineup_state values(p_round_id,p_event_id,1) on conflict(round_id) do update set revision=public.friendly_round_lineup_state.revision+1 returning revision into v_revision;
 after_state:=lineup_private.snapshot(p_event_id,p_round_id)||jsonb_build_object('event_revision',lineup_private.revision(p_event_id)+1);
 insert into public.friendly_match_operations(request_id,actor_id,event_id,round_id,kind,body,before_state,result,changed_rows)
 values(p_request_id,auth.uid(),p_event_id,p_round_id,'lineup',body,before_state,jsonb_build_object('request_id',p_request_id,'snapshot',after_state),row_count);
 return jsonb_build_object('request_id',p_request_id,'snapshot',after_state);
end$function$;
NOTIFY pgrst,'reload schema';

-- END ORIGINAL 20261125010835_nonfixed_round_lineup_protection.sql

-- Stage-only candidate: intersect old RPC authorization with Stage event authorization.
-- false retains original read/closed contract; per-RPC active checks still require tests.
CREATE OR REPLACE FUNCTION fixed_pair_private.can_operate(p_event_id uuid) returns boolean
language sql stable security definer set search_path=''
as $$
 select coalesce(auth.uid() is not null and exists(
  select 1 from public.events e where e.id=p_event_id and coalesce(security_private.can_operate_event(e.id,false),false) and e.club_id is not null and e.event_mode='auto' and not e.is_deleted
  and (public.is_super_user() or exists(select 1 from public.club_members cm left join public.player_profiles pp on pp.id=cm.player_profile_id
   where cm.club_id=e.club_id and cm.is_active and (cm.profile_id=auth.uid() or pp.linked_auth_user_id=auth.uid())))
 ),false)
$$;
CREATE OR REPLACE FUNCTION lineup_private.can_operate(p_event uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select coalesce(auth.uid() is not null and exists(select 1 from public.events e where e.id=p_event and coalesce(security_private.can_operate_event(e.id,false),false) and e.event_mode='auto' and not e.is_deleted
 and (public.is_super_user() or (e.club_id is null and e.created_by_auth_user_id=auth.uid()) or exists(
 select 1 from public.club_members cm left join public.player_profiles pp on pp.id=cm.player_profile_id
 where cm.club_id=e.club_id and cm.is_active and (cm.profile_id=auth.uid() or pp.linked_auth_user_id=auth.uid())))),false)
$$;
-- Existing policies/ACL/triggers captured by original 0040 must survive ALL later phases.
DO $preserve$
DECLARE r record; v jsonb;
BEGIN
 FOR r IN SELECT * FROM pg_temp.fixed_pair_before LOOP
  IF r.kind='policy' THEN SELECT to_jsonb(p) INTO v FROM pg_policies p WHERE schemaname='public' AND p.tablename||'.'||p.policyname=r.key;
  ELSIF r.kind='acl' THEN SELECT jsonb_build_object('table',c.relacl,'columns',(SELECT jsonb_agg(jsonb_build_array(a.attname,a.attacl) ORDER BY a.attnum) FROM pg_attribute a WHERE a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped)) INTO v FROM pg_class c WHERE c.oid=to_regclass('public.'||r.key);
  ELSE SELECT jsonb_build_object('definition',pg_get_triggerdef(t.oid),'function',pg_get_functiondef(t.tgfoid),'enabled',t.tgenabled) INTO v FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND NOT t.tgisinternal AND c.relname||'.'||t.tgname=r.key;
  END IF;
  IF v IS DISTINCT FROM r.value THEN RAISE EXCEPTION 'S1 original ACL/policy/trigger changed'; END IF;
 END LOOP;
 IF (SELECT editing_enabled FROM lineup_private.release_control) IS DISTINCT FROM false THEN RAISE EXCEPTION 'S1 editing gate must be off'; END IF;
 IF NOT EXISTS(SELECT 1 FROM pg_constraint WHERE conrelid='public.match_results'::regclass AND conname='match_results_one_per_match' AND contype='u' AND convalidated) THEN RAISE EXCEPTION 'S1 missing score uniqueness'; END IF;
 IF (SELECT count(*) FROM pg_policy WHERE polrelid='public.events'::regclass AND polname='rls10_events_update_members' AND NOT polpermissive)<>1 THEN RAISE EXCEPTION 'S1 restrictive policy missing'; END IF;
 IF EXISTS (SELECT 1 FROM pg_class c WHERE c.oid IN ('public.event_fixed_pair_state'::regclass,'public.event_fixed_pairs'::regclass,'public.event_fixed_pair_rounds'::regclass,'public.friendly_round_lineup_state'::regclass,'public.friendly_match_operations'::regclass) AND
 (NOT c.relrowsecurity OR has_any_column_privilege('anon',c.oid,'SELECT') OR has_table_privilege('authenticated',c.oid,'INSERT,UPDATE,DELETE,TRUNCATE'))) THEN RAISE EXCEPTION 'S1 new table privilege drift'; END IF;
END $preserve$;
-- This is only DDL rehearsal. Legacy paths, Auth, role/HTTP and consumer compatibility remain NO-GO.
ROLLBACK;
\echo S1_DDL_REHEARSAL_ROLLED_BACK_NOT_RELEASE_APPROVAL
