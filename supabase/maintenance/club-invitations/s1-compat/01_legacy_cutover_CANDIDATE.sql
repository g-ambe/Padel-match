-- Isolated candidate only. Apply after S1 18 fragments in one transaction.
-- Old auto requests are rejected, not rewritten with fabricated expectations.
-- Formal Stage rollout requires old-client cutover and separate approval.
DO $guard$
DECLARE p oid; n integer;
BEGIN
 IF to_regnamespace('lineup_private') IS NULL THEN RAISE EXCEPTION 'S1 required'; END IF;
 IF to_regprocedure('security_private.create_round_s1_legacy(uuid,integer,jsonb,uuid)') IS NOT NULL
 OR to_regprocedure('security_private.delete_match_s1_legacy(uuid,uuid,uuid)') IS NOT NULL THEN RAISE EXCEPTION 'already applied'; END IF;
 FOREACH p IN ARRAY ARRAY[to_regprocedure('security_private.create_round(uuid,integer,jsonb,uuid)')::oid,to_regprocedure('security_private.delete_match(uuid,uuid,uuid)')::oid] LOOP
  IF p IS NULL OR (SELECT pg_get_function_result(p)) <> 'jsonb' THEN RAISE EXCEPTION 'unexpected legacy signature'; END IF;
  IF (SELECT pg_get_userbyid(proowner) FROM pg_proc WHERE oid=p) <> current_user
  OR NOT has_function_privilege('authenticated',p,'execute')
  OR has_function_privilege('anon',p,'execute') OR has_function_privilege('service_role',p,'execute')
  OR EXISTS (SELECT 1 FROM pg_proc f, LATERAL aclexplode(coalesce(f.proacl,acldefault('f',f.proowner))) a
             WHERE f.oid=p AND a.grantee NOT IN (f.proowner,'authenticated'::regrole::oid))
  THEN RAISE EXCEPTION 'unexpected legacy owner or ACL'; END IF;
  -- OID-bound callers would bypass the renamed-function guard. Refuse them.
  SELECT count(*) INTO n FROM pg_depend d WHERE d.refclassid='pg_proc'::regclass AND d.refobjid=p AND d.classid='pg_proc'::regclass AND d.deptype='n';
  IF n<>0 THEN RAISE EXCEPTION 'legacy function has bound callers'; END IF;
 END LOOP;
 IF md5(pg_get_functiondef('security_private.create_round(uuid,integer,jsonb,uuid)'::regprocedure)) <> '4bb464014f9e4148bbcf8c1f05494c09'
 OR md5(pg_get_functiondef('security_private.delete_match(uuid,uuid,uuid)'::regprocedure)) <> 'a1020d260a5e0695542b1f6f47ebe8be' THEN RAISE EXCEPTION 'legacy definition changed'; END IF;
END $guard$;
ALTER FUNCTION security_private.create_round(uuid,integer,jsonb,uuid) RENAME TO create_round_s1_legacy;
ALTER FUNCTION security_private.delete_match(uuid,uuid,uuid) RENAME TO delete_match_s1_legacy;
REVOKE ALL ON FUNCTION security_private.create_round_s1_legacy(uuid,integer,jsonb,uuid), security_private.delete_match_s1_legacy(uuid,uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION security_private.create_round(p_event uuid,p_expected integer,p_matches jsonb,p_request uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $body$
DECLARE mode text;
BEGIN
 IF NOT coalesce(security_private.can_operate_event(p_event,false),false) THEN RAISE EXCEPTION '開催の操作権限がありません' USING ERRCODE='42501'; END IF;
 SELECT event_mode INTO mode FROM public.events WHERE id=p_event FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION '開催が見つかりません' USING ERRCODE='42501'; END IF;
 IF NOT coalesce(security_private.can_operate_event(p_event,false),false) THEN RAISE EXCEPTION '開催の操作権限がありません' USING ERRCODE='42501'; END IF;
 IF coalesce(mode,'auto') <> 'manual' THEN RAISE EXCEPTION '画面を再読み込みし、最新の操作を確認してください' USING ERRCODE='42501'; END IF;
 RETURN security_private.create_round_s1_legacy(p_event,p_expected,p_matches,p_request);
END $body$;
CREATE FUNCTION security_private.delete_match(p_event uuid,p_match uuid,p_request uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $body$
DECLARE mode text; match_event uuid;
BEGIN
 IF NOT coalesce(security_private.can_operate_event(p_event,false),false) THEN RAISE EXCEPTION '開催の操作権限がありません' USING ERRCODE='42501'; END IF;
 SELECT event_mode INTO mode FROM public.events WHERE id=p_event FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION '開催が見つかりません' USING ERRCODE='42501'; END IF;
 IF NOT coalesce(security_private.can_operate_event(p_event,false),false) THEN RAISE EXCEPTION '開催の操作権限がありません' USING ERRCODE='42501'; END IF;
 IF coalesce(mode,'auto') <> 'manual' THEN RAISE EXCEPTION '画面を再読み込みし、削除内容を確認してください' USING ERRCODE='42501'; END IF;
 SELECT event_id INTO match_event FROM public.matches WHERE id=p_match FOR UPDATE;
 IF FOUND AND match_event IS DISTINCT FROM p_event THEN RAISE EXCEPTION '対象の試合を確認してください' USING ERRCODE='42501'; END IF;
 RETURN security_private.delete_match_s1_legacy(p_event,p_match,p_request);
END $body$;
REVOKE ALL ON FUNCTION security_private.create_round(uuid,integer,jsonb,uuid),security_private.delete_match(uuid,uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION security_private.create_round(uuid,integer,jsonb,uuid),security_private.delete_match(uuid,uuid,uuid) TO authenticated;
