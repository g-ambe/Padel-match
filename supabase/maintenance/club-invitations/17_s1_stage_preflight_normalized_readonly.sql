-- TASK-08-02 S1: role-name normalized Stage baseline (isolation comparison); never execute on production.
-- READ ONLY. No business rows, secrets, tokens, role passwords or raw function definitions.
BEGIN READ ONLY;
SET LOCAL statement_timeout='30s';
SET LOCAL search_path='';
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
ROLLBACK;
