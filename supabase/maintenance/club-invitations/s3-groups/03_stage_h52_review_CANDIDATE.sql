-- TASK-08-02 Stage H52 review draft, 2026-12-01.
-- REVIEW ONLY. Not wired into runner; never run on hosted Stage or production.
-- Outer disposable transaction must ROLLBACK. Requires independently reviewed isolation.
-- The 0039 FK allowlist predates 0048 private profile/media tables.
-- Recognize ONLY the three inspected FK shapes. Do not merge, copy, detach
-- or transfer private/media rows. A provisional source with ANY such row
-- must fail closed. The authenticated canonical target remains untouched.
-- Requires Stage S3 bridge and S3 public choice, and a verified disposable baseline.
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='45s';
DO $h52_patch$
DECLARE
 v_guard text; v_merge text; v_guard_new text; v_merge_new text;
 v_old constant text := '(''player_profile_merges'',''target_player_profile_id'')';
 v_new constant text := '(''player_profile_merges'',''target_player_profile_id''),'
   || ' (''player_profile_private'',''profile_id''),'
   || ' (''profile_media_objects'',''profile_id''),'
   || ' (''profile_media_operations'',''profile_id'')';
 v_anchor constant text := 'if exists (select 1 from public.player_profile_merges where source_player_profile_id = p_source and restored_at is null)';
 v_source_guard constant text := $source_guard$
  -- Source and canonical target rows have already been locked FOR UPDATE.
  -- The media owner RPC also locks the profile and requires linked/active
  -- ownership. No app-authorized media write can attach to this unlinked
  -- source while it is locked. Reject even stale/anomalous source rows.
  if exists (select 1 from public.player_profile_private where profile_id = p_source)
    or exists (select 1 from public.profile_media_objects where profile_id = p_source)
    or exists (select 1 from public.profile_media_operations where profile_id = p_source)
  then raise exception 'H52 source private/media references require separate review' using errcode='42501'; end if;
  $source_guard$;
 v_fk_count integer;
 v_bad_shape boolean;
 v_history_hash text;
 v_guard_src text; v_merge_src text;
 v_guard_expected text; v_merge_expected text;
 v_guard_acl aclitem[]; v_merge_acl aclitem[];
 v_shape_query constant text := $shape$WITH expected(schema_name,table_name,constraint_name,column_name,delete_action,valid_shape) AS (
 VALUES
 ('public','club_members','club_members_player_profile_id_fkey','player_profile_id','c',true),
 ('public','event_participants','event_participants_player_profile_id_fkey','player_profile_id','a',true),
 ('public','event_team_matches','event_team_matches_team_a_player1_profile_id_fkey','team_a_player1_profile_id','n',true),
 ('public','event_team_matches','event_team_matches_team_a_player2_profile_id_fkey','team_a_player2_profile_id','n',true),
 ('public','event_team_matches','event_team_matches_team_b_player1_profile_id_fkey','team_b_player1_profile_id','n',true),
 ('public','event_team_matches','event_team_matches_team_b_player2_profile_id_fkey','team_b_player2_profile_id','n',true),
 ('public','join_requests','join_requests_consent_source_player_profile_id_fkey','consent_source_player_profile_id','a',true),
 ('public','join_requests','join_requests_requester_player_profile_id_fkey','requester_player_profile_id','n',true),
 ('public','player_profile_link_requests','player_profile_link_requests_expected_target_player_profil_fkey','expected_target_player_profile_id','a',true),
 ('public','player_profile_link_requests','player_profile_link_requests_source_player_profile_id_fkey','source_player_profile_id','a',true),
 ('public','player_profile_merges','player_profile_merges_source_player_profile_id_fkey','source_player_profile_id','a',true),
 ('public','player_profile_merges','player_profile_merges_target_player_profile_id_fkey','target_player_profile_id','a',true),
 ('public','player_profile_private','player_profile_private_profile_id_fkey','profile_id','c',true),
 ('public','profile_media_objects','profile_media_objects_profile_id_fkey','profile_id','n',true),
 ('public','profile_media_operations','profile_media_operations_profile_id_fkey','profile_id','n',true)
), actual AS (
 SELECT n.nspname::text,t.relname::text,c.conname::text,a.attname::text,c.confdeltype::text,
 coalesce(cardinality(c.conkey)=1 AND cardinality(c.confkey)=1
   AND a.atttypid='uuid'::regtype AND pa.atttypid='uuid'::regtype
   AND pa.attname='id' AND c.confupdtype='a' AND c.confmatchtype='s'
   AND c.convalidated AND NOT c.condeferrable AND NOT c.condeferred,false)
 FROM pg_catalog.pg_constraint c
 JOIN pg_catalog.pg_class t ON t.oid=c.conrelid
 JOIN pg_catalog.pg_namespace n ON n.oid=t.relnamespace
 LEFT JOIN pg_catalog.pg_attribute a ON a.attrelid=t.oid AND a.attnum=c.conkey[1] AND NOT a.attisdropped
 LEFT JOIN pg_catalog.pg_attribute pa ON pa.attrelid=c.confrelid AND pa.attnum=c.confkey[1] AND NOT pa.attisdropped
 WHERE c.contype='f' AND c.confrelid='public.player_profiles'::regclass
)
SELECT EXISTS (
 SELECT 1 FROM (
   (SELECT * FROM actual EXCEPT ALL SELECT * FROM expected)
   UNION ALL
   (SELECT * FROM expected EXCEPT ALL SELECT * FROM actual)
 ) AS difference
)$shape$;
 v_guard_start constant text := E'begin\n  if exists (';
 v_lock_line constant text := 'perform profile_link_private.lock_references();';
BEGIN
 IF current_user<>'postgres'
 OR current_setting('padel.s1_isolated_rehearsal',true) IS DISTINCT FROM 's0-restored-offline'
 OR inet_server_addr() IS NOT NULL OR inet_client_addr() IS NOT NULL
 OR to_regclass('public.event_fixed_pair_state') IS NULL
 OR to_regclass('public.player_profile_private') IS NULL
 OR to_regclass('public.profile_media_objects') IS NULL
 OR to_regclass('public.profile_media_operations') IS NULL
 OR to_regclass('pg_temp.task0802_stage_review_acl') IS NULL
 OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_attribute
 WHERE attrelid='public.club_members'::regclass AND attname='club_name_public_choice' AND NOT attisdropped)
 OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_attribute
 WHERE attrelid='public.player_profile_link_requests'::regclass AND attname='club_name_public_choice' AND NOT attisdropped)
 OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_proc
 WHERE oid=to_regprocedure('public.review_player_profile_link_named(uuid,text,text,text,boolean)')
 AND position('profile_link_private.review_player_profile_link_original' IN prosrc)>0
 AND position('club_name_public_choice' IN prosrc)>0)
 THEN RAISE EXCEPTION 'H52 requires isolated S1/S2/S3 prerequisites'; END IF;
 SELECT md5(coalesce(jsonb_agg(jsonb_build_array(version,name) ORDER BY version),'[]'::jsonb)::text)
 INTO v_history_hash FROM supabase_migrations.schema_migrations;
 IF (SELECT count(*) FROM supabase_migrations.schema_migrations)<>74
 OR v_history_hash IS DISTINCT FROM '02059ebfb06f8133732dbacf26716d67'
 THEN RAISE EXCEPTION 'H52 Stage history differs'; END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_proc
 WHERE oid=to_regprocedure('profile_link_private.review_player_profile_link_original(uuid,text,text)')
 AND md5(prosrc)='b135f4f631f2edb3c8dd687180c54e2e'
 AND pg_get_userbyid(proowner)='postgres' AND prosecdef
 AND proconfig=ARRAY['search_path=""']::text[])
 THEN RAISE EXCEPTION 'H52 protected original review differs'; END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_proc
 WHERE oid=to_regprocedure('profile_link_private.lock_references()')
 AND md5(prosrc)='406757f4aa4c9cd7d1f7b82a588e4215'
 AND pg_get_userbyid(proowner)='postgres' AND prosecdef
 AND proconfig=ARRAY['search_path=""']::text[])
 THEN RAISE EXCEPTION 'H52 lock contract differs'; END IF;
 -- Exact measured Stage 12 + expected three S2 FKs; fail on missing,
 -- duplicate, unexpected or changed shape. Official match columns have
 -- no FK in the measured Stage but their existing merge handling stays.
 EXECUTE v_shape_query INTO v_bad_shape;
 IF v_bad_shape IS DISTINCT FROM false THEN RAISE EXCEPTION 'H52 Stage FK set differs'; END IF;

 SELECT CASE WHEN count(*)=3 AND count(DISTINCT t.relname)=3 THEN 3 ELSE 0 END INTO v_fk_count
 FROM pg_constraint c
 JOIN pg_class t ON t.oid=c.conrelid
 JOIN pg_namespace n ON n.oid=t.relnamespace
 JOIN pg_attribute a ON a.attrelid=t.oid AND a.attnum=c.conkey[1]
 JOIN pg_attribute pa ON pa.attrelid=c.confrelid AND pa.attnum=c.confkey[1]
 WHERE c.contype='f' AND c.confrelid='public.player_profiles'::regclass
   AND n.nspname='public' AND cardinality(c.conkey)=1 AND cardinality(c.confkey)=1
   AND a.attname='profile_id' AND pa.attname='id'
   AND a.atttypid='uuid'::regtype AND pa.atttypid='uuid'::regtype
   AND c.confupdtype='a' AND NOT c.condeferrable AND c.convalidated
   AND ((t.relname='player_profile_private' AND c.confdeltype='c')
     OR (t.relname IN ('profile_media_objects','profile_media_operations') AND c.confdeltype='n'));
 IF v_fk_count<>3 THEN RAISE EXCEPTION 'H52_reviewed_media_FK_shape_drift'; END IF;

 SELECT pg_get_functiondef(p.oid),p.prosrc,p.proacl INTO v_guard,v_guard_src,v_guard_acl FROM pg_proc p
 WHERE p.oid=to_regprocedure('profile_link_private.check_reference_schema()')
   AND pg_get_userbyid(p.proowner)='postgres' AND p.prosecdef
   AND p.proconfig=ARRAY['search_path=""']::text[]
   AND md5(p.prosrc)='9e537bae4c7ae90b9d0c2d6c0058d5b1';
 SELECT pg_get_functiondef(p.oid),p.prosrc,p.proacl INTO v_merge,v_merge_src,v_merge_acl FROM pg_proc p
 WHERE p.oid=to_regprocedure('profile_link_private.merge_profiles(uuid,uuid,uuid,uuid,uuid,uuid,uuid,uuid)')
   AND pg_get_userbyid(p.proowner)='postgres' AND p.prosecdef
   AND p.proconfig=ARRAY['search_path=""']::text[]
   AND md5(p.prosrc)='1ad98da04d2274cb53b47747650ca68d';

 IF v_guard IS NULL OR v_merge IS NULL
 OR position('未確認の外部キーがあります' IN v_guard)=0
 OR (length(v_guard)-length(replace(v_guard,v_old,'')))<>length(v_old)
 OR position('profile_media_objects' IN v_guard)>0
 OR (length(v_merge)-length(replace(v_merge,v_anchor,'')))<>length(v_anchor)
 OR (length(v_guard)-length(replace(v_guard,v_guard_start,'')))<>length(v_guard_start)
 OR (length(v_merge)-length(replace(v_merge,v_lock_line,'')))<>length(v_lock_line)
 OR position('H52 source private/media' IN v_merge)>0
 OR position('perform profile_link_private.check_reference_schema();' IN v_merge)=0
 OR position('select * into source from public.player_profiles where id = p_source for update;' IN v_merge)=0
 OR position('select * into target from public.player_profiles where id = p_target for update;' IN v_merge)=0
 OR position('統合元の未連携状態と本人の正規プロフィールを確認してください' IN v_merge)=0
 THEN RAISE EXCEPTION 'H52_original_merge_or_FK_guard_contract_drift'; END IF;

 -- First prove the unchanged guard rejects the present schema for precisely
 -- the reviewed reason, rather than treating a generic P0001 as expected.
 BEGIN
  PERFORM profile_link_private.check_reference_schema();
  RAISE EXCEPTION 'H52_expected_old_FK_guard_to_reject';
 EXCEPTION WHEN SQLSTATE 'P0001' THEN
  IF position('未確認の外部キーがあります' IN SQLERRM)=0 THEN RAISE; END IF;
 END;

 -- Preserve the 0039 allowlist and add only the three S2 entries.
 -- Add an exact Stage shape guard; retain the original unknown-FK check.
 v_guard_new:=replace(replace(v_guard,v_old,v_new),v_guard_start,
   'begin' || E'\n  IF (' || v_shape_query ||
   E') THEN RAISE EXCEPTION ''未確認の外部キーがあります。Stage FK形状が変わりました''; END IF;\n  if exists (');
 v_guard_expected:=replace(replace(v_guard_src,v_old,v_new),v_guard_start,
   'begin' || E'\n  IF (' || v_shape_query ||
   E') THEN RAISE EXCEPTION ''未確認の外部キーがあります。Stage FK形状が変わりました''; END IF;\n  if exists (');
 -- Repeat the reference check after the existing lock, without changing
 -- the lock order or the Stage-specific old cumulative score contract.
 v_merge_new:=replace(replace(v_merge,v_lock_line,v_lock_line||E'\n  perform profile_link_private.check_reference_schema();'),
   v_anchor,v_source_guard||v_anchor);
 v_merge_expected:=replace(replace(v_merge_src,v_lock_line,v_lock_line||E'\n  perform profile_link_private.check_reference_schema();'),
   v_anchor,v_source_guard||v_anchor);
 EXECUTE v_guard_new;
 EXECUTE v_merge_new;
 -- Any other, unknown FK still aborts the candidate transaction.
 PERFORM profile_link_private.check_reference_schema();
 IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_proc WHERE oid=to_regprocedure('profile_link_private.check_reference_schema()')
  AND prosrc=v_guard_expected AND proacl IS NOT DISTINCT FROM v_guard_acl
  AND pg_get_userbyid(proowner)='postgres' AND prosecdef AND proconfig=ARRAY['search_path=""']::text[])
 OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_proc WHERE oid=to_regprocedure('profile_link_private.merge_profiles(uuid,uuid,uuid,uuid,uuid,uuid,uuid,uuid)')
  AND prosrc=v_merge_expected AND proacl IS NOT DISTINCT FROM v_merge_acl
  AND pg_get_userbyid(proowner)='postgres' AND prosecdef AND proconfig=ARRAY['search_path=""']::text[])
 THEN RAISE EXCEPTION 'H52 body or security changed beyond reviewed patch'; END IF;
 IF EXISTS (
   SELECT 1 FROM (VALUES
    ('profile_link_private.check_reference_schema()'),
    ('profile_link_private.merge_profiles(uuid,uuid,uuid,uuid,uuid,uuid,uuid,uuid)'),
    ('profile_link_private.review_player_profile_link_original(uuid,text,text)')
   ) v(sig) LEFT JOIN pg_catalog.pg_proc p ON p.oid=to_regprocedure(v.sig)
   WHERE p.oid IS NULL OR has_function_privilege('anon',p.oid,'EXECUTE')
    OR has_function_privilege('authenticated',p.oid,'EXECUTE')
    OR has_function_privilege('service_role',p.oid,'EXECUTE')
    OR EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
               WHERE a.grantee<>p.proowner AND a.privilege_type='EXECUTE')
 ) OR has_schema_privilege('anon','profile_link_private','USAGE')
 OR has_schema_privilege('authenticated','profile_link_private','USAGE')
 OR has_schema_privilege('service_role','profile_link_private','USAGE')
 OR has_table_privilege('anon','public.club_members','SELECT')
 THEN RAISE EXCEPTION 'H52 private or anon boundary drift'; END IF;
 IF EXISTS (
  SELECT 1 FROM pg_temp.task0802_stage_review_acl o
  LEFT JOIN pg_catalog.pg_proc p ON p.oid=o.oid
  WHERE p.oid IS NULL OR p.proacl IS DISTINCT FROM o.proacl
  OR p.proowner IS DISTINCT FROM o.proowner OR p.prosecdef IS DISTINCT FROM o.prosecdef
  OR p.proconfig IS DISTINCT FROM o.proconfig
 ) THEN RAISE EXCEPTION 'H52 public review ACL or security changed'; END IF;
 EXECUTE v_shape_query INTO v_bad_shape;
 IF v_bad_shape IS DISTINCT FROM false THEN RAISE EXCEPTION 'H52 final FK shape differs'; END IF;
END $h52_patch$;
-- No COMMIT: caller must verify and ROLLBACK the disposable transaction.
