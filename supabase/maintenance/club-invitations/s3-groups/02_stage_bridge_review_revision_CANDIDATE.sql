-- S3 Stage compatibility bridge REVISION DRAFT (2026-12-01).
-- REVIEW ONLY. Not wired into any runner. NEVER execute on hosted Stage or production.
-- Must be inside the already-reviewed disposable transaction; no standalone commit.
-- Adapted from H51; only the production-specific history-name check is replaced
-- by the exact observed Stage function-body fingerprint and S0 isolation guard.
DO $stage_pre$ BEGIN
 IF current_user<>'postgres' OR current_setting('padel.s1_isolated_rehearsal',true) IS DISTINCT FROM 's0-restored-offline' OR inet_server_addr() IS NOT NULL OR inet_client_addr() IS NOT NULL THEN RAISE EXCEPTION 'S3 isolated restore only'; END IF;
 IF to_regclass('public.event_fixed_pair_state') IS NULL OR to_regclass('public.player_profile_private') IS NULL THEN RAISE EXCEPTION 'S3 S1/S2 prerequisite missing'; END IF;
 IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=to_regprocedure('public.review_player_profile_link_named(uuid,text,text,text,boolean)')) IS DISTINCT FROM 'b2c99a353113bad278cea87abd24f83e' THEN RAISE EXCEPTION 'S3 Stage named baseline differs'; END IF;
 IF EXISTS(SELECT 1 FROM pg_proc p WHERE p.oid IN (to_regprocedure('public.review_player_profile_link(uuid,text,text)'),to_regprocedure('public.review_player_profile_link_named(uuid,text,text,text,boolean)')) AND (NOT p.prosecdef OR NOT coalesce('search_path=""'=ANY(p.proconfig),false))) THEN RAISE EXCEPTION 'S3 review function security differs'; END IF;
 IF (SELECT md5(prosrc) FROM pg_catalog.pg_proc WHERE oid=to_regprocedure('public.review_player_profile_link(uuid,text,text)')) IS DISTINCT FROM 'b135f4f631f2edb3c8dd687180c54e2e' THEN RAISE EXCEPTION 'S3 Stage legacy baseline differs'; END IF;
 IF EXISTS (
   SELECT 1 FROM (VALUES
     ('public.review_player_profile_link(uuid,text,text)'),
     ('public.review_player_profile_link_named(uuid,text,text,text,boolean)')
   ) AS v(sig)
   LEFT JOIN pg_catalog.pg_proc p ON p.oid=to_regprocedure(v.sig)
   WHERE p.oid IS NULL OR pg_get_userbyid(p.proowner)<>'postgres'
     OR NOT p.prosecdef OR p.proconfig IS DISTINCT FROM ARRAY['search_path=""']::text[]
     OR has_function_privilege('anon',p.oid,'EXECUTE')
     OR NOT has_function_privilege('authenticated',p.oid,'EXECUTE')
     OR NOT has_function_privilege('service_role',p.oid,'EXECUTE')
     OR EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a WHERE a.grantee=0 AND a.privilege_type='EXECUTE')
 ) THEN RAISE EXCEPTION 'S3 Stage review ACL or security differs'; END IF;
 IF has_schema_privilege('anon','profile_link_private','USAGE')
 OR has_schema_privilege('authenticated','profile_link_private','USAGE')
 OR has_schema_privilege('service_role','profile_link_private','USAGE')
 THEN RAISE EXCEPTION 'S3 private schema exposure'; END IF;
END $stage_pre$;
CREATE TEMP TABLE task0802_stage_review_acl ON COMMIT DROP AS
SELECT p.oid, p.proacl, p.proowner, p.prosecdef, p.proconfig
FROM pg_catalog.pg_proc p
WHERE p.oid IN (to_regprocedure('public.review_player_profile_link(uuid,text,text)'),
 to_regprocedure('public.review_player_profile_link_named(uuid,text,text,text,boolean)'));
-- Fail closed if each statement is accidentally run in autocommit mode.
DO $transaction_required$ BEGIN
 IF to_regclass('pg_temp.task0802_stage_review_acl') IS NULL THEN
  RAISE EXCEPTION 'S3 explicit transaction required';
 END IF;
END $transaction_required$;

-- TASK-08 / H51: ISOLATED REHEARSAL CANDIDATE ONLY. NOT A PROD MIGRATION.
-- After Phase2 COMMIT, preserve new name/public-consent approvals while blocking
-- legacy browser calls that would approve a link WITHOUT that confirmation.
-- Preserve legacy rejection/cancellation; maintain all existing business rows.
-- Do NOT restore anon club_members table-wide SELECT, old raw DTO or legacy ACL.
-- REVIEW REQUIRED before adding to a production release/rollback runbook.
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '45s';

DO $h51$
DECLARE
 v_original text;
 v_named text;
 v_old_needle constant text :=
   'CREATE OR REPLACE FUNCTION public.review_player_profile_link(';
 v_named_needle constant text :=
   'public.review_player_profile_link(p_request_id,''approved'',p_review_token)';
BEGIN
 IF current_user <> 'postgres'
 OR to_regnamespace('profile_link_private') IS NULL
 OR to_regprocedure('public.review_player_profile_link(uuid,text,text)') IS NULL
 OR to_regprocedure('public.review_player_profile_link_named(uuid,text,text,text,boolean)') IS NULL
 OR to_regprocedure('profile_link_private.review_player_profile_link_original(uuid,text,text)') IS NOT NULL
 OR to_regclass('public.club_owner_transfer_requests') IS NULL
 OR NOT EXISTS (SELECT 1 FROM information_schema.columns
                WHERE table_schema='public' AND table_name='club_members'
                  AND column_name='club_display_name_public_confirmed_at')
 THEN RAISE EXCEPTION 'H51_preflight_not_postcommit_or_already_applied';
 END IF;

 SELECT pg_get_functiondef('public.review_player_profile_link(uuid,text,text)'::regprocedure)
   INTO v_original;
 SELECT pg_get_functiondef('public.review_player_profile_link_named(uuid,text,text,text,boolean)'::regprocedure)
   INTO v_named;

 IF v_original IS NULL OR v_named IS NULL
 OR position(v_old_needle IN v_original) <> 1
 OR position('profile_link_private.merge_profiles' IN v_original) = 0
 OR position('profile_link_private.serialize_operations' IN v_original) = 0
 OR position(v_named_needle IN v_named) = 0
 OR position('p_public_confirmation' IN v_named) = 0
 OR (length(v_named)-length(replace(v_named,v_named_needle,''))) <> length(v_named_needle)
 OR (SELECT pg_get_userbyid(proowner)
     FROM pg_proc
     WHERE oid='public.review_player_profile_link(uuid,text,text)'::regprocedure) <> 'postgres'
 OR (SELECT pg_get_userbyid(proowner)
     FROM pg_proc
     WHERE oid='public.review_player_profile_link_named(uuid,text,text,text,boolean)'::regprocedure) <> 'postgres'
 THEN RAISE EXCEPTION 'H51_unreviewed_function_contract_do_not_replace';
 END IF;

 -- Relocate the ORIGINAL privileged implementation, unchanged, to a
 -- non-exposed schema. Only SECURITY DEFINER postgres routines can invoke it.
 EXECUTE replace(v_original, v_old_needle,
   'CREATE OR REPLACE FUNCTION profile_link_private.review_player_profile_link_original(');
 REVOKE ALL ON FUNCTION profile_link_private.review_player_profile_link_original(uuid,text,text)
  FROM PUBLIC,anon,authenticated,service_role;
 IF (SELECT md5(prosrc) FROM pg_catalog.pg_proc WHERE oid=to_regprocedure('profile_link_private.review_player_profile_link_original(uuid,text,text)')) IS DISTINCT FROM 'b135f4f631f2edb3c8dd687180c54e2e' THEN RAISE EXCEPTION 'S3 original body drift'; END IF;

 -- Existing NEW named approval keeps all its consent checks. Change only
 -- its protected internal call to the relocated original implementation.
 EXECUTE replace(v_named,v_named_needle,
   'profile_link_private.review_player_profile_link_original(p_request_id,''approved'',p_review_token)');

 IF position('profile_link_private.review_player_profile_link_original(p_request_id,''approved'',p_review_token)' IN
   (SELECT pg_get_functiondef(oid) FROM pg_proc
    WHERE oid='public.review_player_profile_link_named(uuid,text,text,text,boolean)'::regprocedure)) = 0
 THEN RAISE EXCEPTION 'H51_named_approval_internal_switch_failed';
 END IF;
END $h51$;

-- The legacy public RPC stays available for recipient rejection/admin
-- cancellation, but cannot grant approval without a group alias and consent.
CREATE OR REPLACE FUNCTION public.review_player_profile_link(
 p_request_id uuid, p_decision text, p_review_token text DEFAULT NULL::text
) RETURNS jsonb
 LANGUAGE plpgsql VOLATILE SECURITY DEFINER
 SET search_path=''
 AS $legacy_guard$
 BEGIN
   IF p_decision = 'approved' THEN
     RAISE EXCEPTION '公開範囲とグループ内表示名の確認が必要です。最新版の連携画面を使用してください'
       USING ERRCODE='42501';
   END IF;
   RETURN profile_link_private.review_player_profile_link_original(
     p_request_id,p_decision,p_review_token);
 END $legacy_guard$;

-- CREATE OR REPLACE preserves the existing public RPC ACL. No grant or
-- revoke on the two public functions: preserve the measured Stage contract.

DO $postflight$
BEGIN
 IF has_function_privilege('anon',
     'public.review_player_profile_link(uuid,text,text)','EXECUTE')
 OR NOT has_function_privilege('authenticated',
     'public.review_player_profile_link(uuid,text,text)','EXECUTE')
 OR has_function_privilege('anon',
     'profile_link_private.review_player_profile_link_original(uuid,text,text)','EXECUTE')
 OR has_function_privilege('authenticated',
     'profile_link_private.review_player_profile_link_original(uuid,text,text)','EXECUTE')
 OR has_table_privilege('anon','public.club_members','SELECT')
 THEN RAISE EXCEPTION 'H51_privacy_or_legacy_contract_postflight_failed';
 END IF;
END $postflight$;


DO $stage_post$ BEGIN
 IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=to_regprocedure('public.review_player_profile_link_named(uuid,text,text,text,boolean)')) IS DISTINCT FROM '3177a20ce5723492d99d9667adb194e8' THEN RAISE EXCEPTION 'S3 bridge named contract differs'; END IF;
 IF EXISTS (
  SELECT 1 FROM pg_temp.task0802_stage_review_acl o
  LEFT JOIN pg_catalog.pg_proc p ON p.oid=o.oid
  WHERE p.oid IS NULL OR p.proacl IS DISTINCT FROM o.proacl
  OR p.proowner IS DISTINCT FROM o.proowner OR p.prosecdef IS DISTINCT FROM o.prosecdef
  OR p.proconfig IS DISTINCT FROM o.proconfig
 ) THEN RAISE EXCEPTION 'S3 existing public review ACL or security changed'; END IF;
 IF NOT EXISTS (
  SELECT 1 FROM pg_catalog.pg_proc p
  WHERE p.oid=to_regprocedure('profile_link_private.review_player_profile_link_original(uuid,text,text)')
  AND pg_get_userbyid(p.proowner)='postgres' AND p.prosecdef
  AND p.proconfig=ARRAY['search_path=""']::text[]
  AND md5(p.prosrc)='b135f4f631f2edb3c8dd687180c54e2e'
  AND NOT has_function_privilege('anon',p.oid,'EXECUTE')
  AND NOT has_function_privilege('authenticated',p.oid,'EXECUTE')
  AND NOT has_function_privilege('service_role',p.oid,'EXECUTE')
  AND NOT EXISTS (SELECT 1 FROM aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
                  WHERE a.grantee<>p.proowner AND a.privilege_type='EXECUTE')
 ) THEN RAISE EXCEPTION 'S3 original body, owner, security or ACL differs'; END IF;
END $stage_post$;
