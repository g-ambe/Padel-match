-- TASK-08-02 S2 isolated candidate; NOT a Stage or production migration.
-- Requires independently verified network-isolated S0 restore. No standalone commit.
DO $s2_guard$
BEGIN
 IF current_user <> 'postgres' OR current_setting('padel.s1_isolated_rehearsal',true) IS DISTINCT FROM 's0-restored-offline' OR inet_server_addr() IS NOT NULL OR inet_client_addr() IS NOT NULL THEN RAISE EXCEPTION 'S2 isolated restore only'; END IF;
 IF to_regnamespace('profile_media_private') IS NOT NULL OR to_regclass('public.player_profile_private') IS NOT NULL OR to_regclass('public.profile_media_objects') IS NOT NULL OR to_regclass('public.profile_media_operations') IS NOT NULL OR to_regclass('public.profile_media_attempts') IS NOT NULL OR to_regclass('public.padel_facilities') IS NULL THEN RAISE EXCEPTION 'S2 existing objects differ'; END IF;
 IF EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid='public.padel_facilities'::regclass AND attname IN ('facility_key','aliases','availability','usage_note','verified_on') AND attnum>0 AND NOT attisdropped) THEN RAISE EXCEPTION 'S2 facilities already changed'; END IF;
END $s2_guard$;

CREATE TEMP TABLE s2_original_policies ON COMMIT DROP AS SELECT polrelid,polname,to_jsonb(p) AS value FROM pg_policy p WHERE polrelid IN ('public.player_profiles'::regclass,'public.clubs'::regclass,'public.club_members'::regclass,'public.padel_facilities'::regclass);
CREATE TEMP TABLE s2_original_triggers ON COMMIT DROP AS SELECT tgrelid,tgname,pg_get_triggerdef(oid) AS value,tgenabled FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN ('public.player_profiles'::regclass,'public.clubs'::regclass,'public.club_members'::regclass,'public.padel_facilities'::regclass);
CREATE TEMP TABLE s2_original_acl ON COMMIT DROP AS SELECT oid,relacl FROM pg_class WHERE oid IN ('public.player_profiles'::regclass,'public.clubs'::regclass,'public.club_members'::regclass,'public.padel_facilities'::regclass);
CREATE TEMP TABLE s2_original_column_acl ON COMMIT DROP AS SELECT a.attrelid,a.attnum,a.attname,a.attacl FROM pg_attribute a JOIN pg_temp.s2_original_acl t ON t.oid=a.attrelid WHERE a.attnum>0 AND NOT a.attisdropped;
-- immutable source 0048_private_profile_media.sql SHA256 32e1839393d7ed50f2950ba2a0f7045224f7c3b3b4f5780b0fec096739fad093
-- 本人専用プロフィール拡張。既存player_profilesの公開列・権限・集計は変更しない。
CREATE SCHEMA profile_media_private;
REVOKE ALL ON SCHEMA profile_media_private FROM PUBLIC, anon, authenticated;
CREATE TABLE profile_media_private.settings (
  singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton), commit_secret_sha256 bytea NOT NULL CHECK(octet_length(commit_secret_sha256)=32)
);
CREATE TABLE public.profile_media_objects (
  object_key text PRIMARY KEY, profile_id uuid REFERENCES public.player_profiles(id) ON DELETE SET NULL,
  request_id uuid NOT NULL UNIQUE, state text NOT NULL CHECK(state IN ('staged','active','garbage','deleting','deleted')),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(), collect_after timestamptz,
  claimed_at timestamptz, deleted_at timestamptz
);
CREATE TABLE public.player_profile_private (
  profile_id uuid PRIMARY KEY REFERENCES public.player_profiles(id) ON DELETE CASCADE,
  owner_id uuid, instagram_username text,
  instagram_version bigint NOT NULL DEFAULT 0, avatar_version bigint NOT NULL DEFAULT 0,
  avatar_key text UNIQUE REFERENCES public.profile_media_objects(object_key), updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK(owner_id IS NOT NULL OR (instagram_username IS NULL AND avatar_key IS NULL)),
  CHECK(instagram_username IS NULL OR (length(instagram_username) BETWEEN 1 AND 30 AND instagram_username ~ '^[A-Za-z0-9_](\.?[A-Za-z0-9_])*$'))
);
CREATE TABLE public.profile_media_operations (
  request_id uuid PRIMARY KEY, actor_id uuid NOT NULL, profile_id uuid REFERENCES public.player_profiles(id) ON DELETE SET NULL,
  kind text NOT NULL CHECK(kind IN ('upload','delete')), status text NOT NULL CHECK(status IN ('pending','committed','aborted')),
  object_key text UNIQUE, old_key text, expected_version bigint NOT NULL, content_sha256 text,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(), expires_at timestamptz NOT NULL DEFAULT clock_timestamp()+interval '15 minutes', committed_at timestamptz
);
CREATE UNIQUE INDEX profile_media_one_pending ON public.profile_media_operations(profile_id) WHERE status='pending';
CREATE INDEX profile_media_quota ON public.profile_media_operations(actor_id,committed_at) WHERE status='committed';
CREATE INDEX profile_media_profile_quota ON public.profile_media_operations(profile_id,committed_at) WHERE status='committed';
CREATE INDEX profile_media_expiry ON public.profile_media_operations(expires_at) WHERE status='pending';
CREATE INDEX profile_media_staged ON public.profile_media_objects(request_id) WHERE state='staged';
CREATE INDEX profile_media_gc ON public.profile_media_objects(collect_after) WHERE state IN ('garbage','deleting');
CREATE TABLE public.profile_media_attempts (ticket uuid PRIMARY KEY DEFAULT gen_random_uuid(), actor_id uuid NOT NULL, created_at timestamptz NOT NULL DEFAULT clock_timestamp(), used boolean NOT NULL DEFAULT false);
CREATE INDEX profile_media_attempt_actor ON public.profile_media_attempts(actor_id,created_at);
ALTER TABLE public.player_profile_private ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.profile_media_operations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.profile_media_objects ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.profile_media_attempts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.player_profile_private, public.profile_media_operations, public.profile_media_objects, public.profile_media_attempts FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.player_profile_private,public.profile_media_operations TO authenticated;
CREATE POLICY profile_private_owner_read ON public.player_profile_private FOR SELECT TO authenticated USING (
 owner_id=auth.uid() AND EXISTS(SELECT 1 FROM public.player_profiles p WHERE p.id=profile_id AND p.is_active AND p.linked_auth_user_id=auth.uid())
);
CREATE POLICY profile_media_operation_owner_read ON public.profile_media_operations FOR SELECT TO authenticated USING (
 actor_id=auth.uid() AND EXISTS(SELECT 1 FROM public.player_profiles p WHERE p.id=profile_id AND p.is_active AND p.linked_auth_user_id=auth.uid())
);
CREATE FUNCTION profile_media_private.owner(p_profile uuid) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE uid uuid:=auth.uid(); linked uuid;
BEGIN
 IF uid IS NULL THEN RAISE EXCEPTION 'ログインしてください' USING ERRCODE='42501'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('profile-media:'||uid::text,0));
 SELECT linked_auth_user_id INTO linked FROM public.player_profiles WHERE id=p_profile AND is_active FOR UPDATE;
 IF NOT FOUND OR linked IS DISTINCT FROM uid THEN RAISE EXCEPTION '本人の有効なプロフィールだけ変更できます' USING ERRCODE='42501'; END IF;
 IF (SELECT count(*) FROM public.player_profiles WHERE linked_auth_user_id=uid AND is_active)<>1 THEN RAISE EXCEPTION '正規プロフィールを一意に特定できません' USING ERRCODE='42501'; END IF;
 RETURN uid;
END; $$;
CREATE FUNCTION profile_media_private.proof(p_proof text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF p_proof IS NULL OR length(p_proof)<>64 OR NOT EXISTS(SELECT 1 FROM profile_media_private.settings WHERE commit_secret_sha256=sha256(convert_to(p_proof,'UTF8'))) THEN
  RAISE EXCEPTION '画像APIの設定を確認してください' USING ERRCODE='42501';
 END IF;
END; $$;
CREATE FUNCTION public.profile_media_ready(p_proof text) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT p_proof IS NOT NULL AND length(p_proof)=64 AND EXISTS(SELECT 1 FROM profile_media_private.settings WHERE commit_secret_sha256=sha256(convert_to(p_proof,'UTF8')));
$$;
CREATE FUNCTION public.profile_media_attempt() RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE uid uuid:=auth.uid(); result uuid;
BEGIN
 IF uid IS NULL THEN RAISE EXCEPTION 'ログインしてください' USING ERRCODE='42501'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('profile-media:'||uid::text,0));
 DELETE FROM public.profile_media_attempts WHERE actor_id=uid AND created_at<clock_timestamp()-interval '10 minutes';
 IF (SELECT count(*) FROM public.profile_media_attempts WHERE actor_id=uid)>=10 THEN RETURN NULL; END IF;
 INSERT INTO public.profile_media_attempts(actor_id) VALUES(uid) RETURNING ticket INTO result;
 RETURN result;
END; $$;
CREATE FUNCTION profile_media_private.consume(p_ticket uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 UPDATE public.profile_media_attempts SET used=true WHERE ticket=p_ticket AND actor_id=auth.uid() AND NOT used AND created_at>clock_timestamp()-interval '10 minutes';
 IF NOT FOUND THEN RAISE EXCEPTION '操作回数の制限です。時間をおいてください' USING ERRCODE='PT429'; END IF;
END; $$;
CREATE FUNCTION profile_media_private.quota(p_profile uuid, p_actor uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF EXISTS(SELECT 1 FROM public.profile_media_operations WHERE status='committed' AND committed_at>clock_timestamp()-interval '30 days' AND (actor_id=p_actor OR profile_id=p_profile)
 HAVING count(*) FILTER(WHERE actor_id=p_actor AND committed_at>clock_timestamp()-interval '24 hours')>=3
 OR count(*) FILTER(WHERE profile_id=p_profile AND committed_at>clock_timestamp()-interval '24 hours')>=3
 OR count(*) FILTER(WHERE actor_id=p_actor)>=10 OR count(*) FILTER(WHERE profile_id=p_profile)>=10) THEN
  RAISE EXCEPTION '画像変更の上限です（24時間3回・30日10回）' USING ERRCODE='PT429';
 END IF;
END; $$;
CREATE FUNCTION public.save_my_instagram(p_profile uuid,p_expected bigint,p_username text,p_ticket uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE uid uuid; m public.player_profile_private; name text:=nullif(regexp_replace(btrim(p_username),'^@',''),'');
BEGIN
 uid:=profile_media_private.owner(p_profile); PERFORM profile_media_private.consume(p_ticket);
 IF name IS NOT NULL AND (length(name)>30 OR name !~ '^[A-Za-z0-9_](\.?[A-Za-z0-9_])*$') THEN RAISE EXCEPTION 'Instagram IDの形式を確認してください' USING ERRCODE='22023'; END IF;
 INSERT INTO public.player_profile_private(profile_id,owner_id) VALUES(p_profile,uid) ON CONFLICT DO NOTHING;
 UPDATE public.player_profile_private SET instagram_username=name,instagram_version=instagram_version+1,updated_at=clock_timestamp() WHERE profile_id=p_profile AND owner_id=uid AND instagram_version=p_expected RETURNING * INTO m;
 IF NOT FOUND THEN RAISE EXCEPTION '別の画面で変更されています。再読み込みしてください' USING ERRCODE='40001'; END IF;
 RETURN to_jsonb(m);
END; $$;
CREATE FUNCTION public.prepare_profile_image(p_profile uuid,p_request uuid,p_expected bigint,p_kind text,p_ticket uuid,p_content_hash text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE uid uuid; m public.player_profile_private; op public.profile_media_operations; key text;
BEGIN
 uid:=profile_media_private.owner(p_profile); PERFORM profile_media_private.consume(p_ticket);
 IF p_request IS NULL OR p_expected IS NULL OR p_expected<0 OR coalesce(p_kind,'') NOT IN ('upload','delete') OR (p_kind='upload' AND (p_content_hash IS NULL OR p_content_hash !~ '^[0-9a-f]{64}$')) THEN RAISE EXCEPTION '入力内容を確認してください' USING ERRCODE='22023'; END IF;
 INSERT INTO public.player_profile_private(profile_id,owner_id) VALUES(p_profile,uid) ON CONFLICT DO NOTHING;
 SELECT * INTO m FROM public.player_profile_private WHERE profile_id=p_profile AND owner_id=uid FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'プロフィールの所有者が変わっています' USING ERRCODE='42501'; END IF;
 SELECT * INTO op FROM public.profile_media_operations WHERE request_id=p_request;
 IF FOUND THEN
  IF op.actor_id<>uid OR op.profile_id<>p_profile OR op.kind<>p_kind OR op.expected_version<>p_expected OR op.content_sha256 IS DISTINCT FROM p_content_hash THEN RAISE EXCEPTION '操作IDが一致しません' USING ERRCODE='40001'; END IF;
  RETURN jsonb_build_object('operation',to_jsonb(op),'profile',to_jsonb(m));
 END IF;
 IF m.avatar_version<>p_expected THEN RAISE EXCEPTION '画像が別の画面で変更されています' USING ERRCODE='40001'; END IF;
 UPDATE public.profile_media_operations SET status='aborted' WHERE profile_id=p_profile AND status='pending' AND expires_at<=clock_timestamp();
 UPDATE public.profile_media_objects o SET state='garbage',collect_after=clock_timestamp()+interval '24 hours' WHERE o.profile_id=p_profile AND o.state='staged' AND EXISTS(SELECT 1 FROM public.profile_media_operations q WHERE q.request_id=o.request_id AND q.status='aborted');
 IF EXISTS(SELECT 1 FROM public.profile_media_operations WHERE profile_id=p_profile AND status='pending') THEN RAISE EXCEPTION 'このプロフィールの画像を変更中です' USING ERRCODE='40001'; END IF;
 IF p_kind='delete' AND m.avatar_key IS NULL THEN RETURN jsonb_build_object('operation',jsonb_build_object('status','unchanged'),'profile',to_jsonb(m)); END IF;
 PERFORM profile_media_private.quota(p_profile,uid);
 key:=CASE WHEN p_kind='upload' THEN 'profiles/'||p_profile::text||'/'||p_request::text||'.webp' ELSE NULL END;
 INSERT INTO public.profile_media_operations(request_id,actor_id,profile_id,kind,status,object_key,old_key,expected_version,content_sha256) VALUES(p_request,uid,p_profile,p_kind,'pending',key,m.avatar_key,p_expected,p_content_hash) RETURNING * INTO op;
 IF key IS NOT NULL THEN INSERT INTO public.profile_media_objects(object_key,profile_id,request_id,state) VALUES(key,p_profile,p_request,'staged'); END IF;
 RETURN jsonb_build_object('operation',to_jsonb(op),'profile',to_jsonb(m));
END; $$;
CREATE FUNCTION public.commit_profile_image(p_profile uuid,p_request uuid,p_proof text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE uid uuid; m public.player_profile_private; op public.profile_media_operations;
BEGIN
 PERFORM profile_media_private.proof(p_proof); uid:=profile_media_private.owner(p_profile);
 SELECT * INTO m FROM public.player_profile_private WHERE profile_id=p_profile AND owner_id=uid FOR UPDATE;
 SELECT * INTO op FROM public.profile_media_operations WHERE request_id=p_request AND profile_id=p_profile AND actor_id=uid FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION '画像の操作を確認できません' USING ERRCODE='42501'; END IF;
 IF op.status='committed' THEN RETURN to_jsonb(m); END IF;
 IF op.status<>'pending' OR op.expires_at<=clock_timestamp() OR m.avatar_version<>op.expected_version OR m.avatar_key IS DISTINCT FROM op.old_key THEN RAISE EXCEPTION '画像が変更されています。状態を再確認してください' USING ERRCODE='40001'; END IF;
 PERFORM profile_media_private.quota(p_profile,uid);
 IF op.kind='upload' THEN
  UPDATE public.profile_media_objects SET state='active' WHERE object_key=op.object_key AND profile_id=p_profile AND request_id=p_request AND state='staged';
  IF NOT FOUND THEN RAISE EXCEPTION '保存先を確認できません' USING ERRCODE='40001'; END IF;
 END IF;
 UPDATE public.player_profile_private SET avatar_key=op.object_key,avatar_version=avatar_version+1,updated_at=clock_timestamp() WHERE profile_id=p_profile RETURNING * INTO m;
 UPDATE public.profile_media_operations SET status='committed',committed_at=clock_timestamp() WHERE request_id=p_request;
 UPDATE public.profile_media_objects SET state='garbage',collect_after=clock_timestamp() WHERE object_key=op.old_key;
 RETURN to_jsonb(m);
END; $$;
CREATE FUNCTION public.abort_profile_image(p_profile uuid,p_request uuid,p_proof text) RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 PERFORM profile_media_private.proof(p_proof); PERFORM profile_media_private.owner(p_profile);
 UPDATE public.profile_media_operations SET status='aborted' WHERE request_id=p_request AND profile_id=p_profile AND actor_id=auth.uid() AND status='pending';
 IF NOT FOUND THEN RETURN false; END IF;
 UPDATE public.profile_media_objects SET state='garbage',collect_after=clock_timestamp()+interval '24 hours' WHERE request_id=p_request AND state='staged';
 RETURN true;
END; $$;
CREATE FUNCTION public.profile_media_gc_candidates(p_proof text) RETURNS SETOF text LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 PERFORM profile_media_private.proof(p_proof);
 UPDATE public.profile_media_operations SET status='aborted' WHERE request_id IN(SELECT request_id FROM public.profile_media_operations WHERE status='pending' AND expires_at<=clock_timestamp() ORDER BY expires_at LIMIT 20 FOR UPDATE SKIP LOCKED);
 UPDATE public.profile_media_objects o SET state='garbage',collect_after=greatest(o.created_at+interval '24 hours',clock_timestamp()) WHERE o.object_key IN(SELECT b.object_key FROM public.profile_media_objects b WHERE b.state='staged' AND EXISTS(SELECT 1 FROM public.profile_media_operations q WHERE q.request_id=b.request_id AND q.status='aborted') ORDER BY b.created_at LIMIT 20 FOR UPDATE SKIP LOCKED);
 RETURN QUERY SELECT object_key FROM public.profile_media_objects WHERE (state='garbage' AND collect_after<=clock_timestamp()) OR (state='deleting' AND claimed_at<clock_timestamp()-interval '5 minutes') ORDER BY collect_after NULLS LAST LIMIT 20;
END; $$;
CREATE FUNCTION public.claim_profile_media_gc(p_key text,p_proof text) RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 PERFORM profile_media_private.proof(p_proof);
 UPDATE public.profile_media_objects o SET state='deleting',claimed_at=clock_timestamp() WHERE object_key=p_key
 AND ((state='garbage' AND collect_after<=clock_timestamp()) OR (state='deleting' AND claimed_at<clock_timestamp()-interval '5 minutes'))
 AND NOT EXISTS(SELECT 1 FROM public.player_profile_private m WHERE m.avatar_key=p_key)
 AND NOT EXISTS(SELECT 1 FROM public.profile_media_operations q WHERE q.object_key=p_key AND q.status='pending');
 RETURN FOUND;
END; $$;
CREATE FUNCTION public.finish_profile_media_gc(p_key text,p_proof text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 PERFORM profile_media_private.proof(p_proof);
 UPDATE public.profile_media_objects SET state='deleted',deleted_at=clock_timestamp() WHERE object_key=p_key AND state='deleting' AND NOT EXISTS(SELECT 1 FROM public.player_profile_private WHERE avatar_key=p_key);
END; $$;
-- 連携解除・統合・所有者変更で、以前の本人専用データを新しい所有者へ引き渡さない。
CREATE FUNCTION profile_media_private.detach() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF OLD.linked_auth_user_id IS DISTINCT FROM NEW.linked_auth_user_id OR OLD.is_active IS DISTINCT FROM NEW.is_active THEN
  UPDATE public.profile_media_objects SET state='garbage',collect_after=clock_timestamp()+interval '24 hours' WHERE object_key IN(SELECT avatar_key FROM public.player_profile_private WHERE profile_id=NEW.id);
  UPDATE public.player_profile_private SET owner_id=CASE WHEN NEW.is_active THEN NEW.linked_auth_user_id ELSE NULL END,instagram_username=NULL,instagram_version=instagram_version+1,avatar_key=NULL,avatar_version=avatar_version+1,updated_at=clock_timestamp() WHERE profile_id=NEW.id;
  UPDATE public.profile_media_operations SET status='aborted' WHERE profile_id=NEW.id AND status='pending';
 END IF;
 RETURN NEW;
END; $$;
CREATE TRIGGER profile_media_detach AFTER UPDATE OF linked_auth_user_id,is_active ON public.player_profiles FOR EACH ROW EXECUTE FUNCTION profile_media_private.detach();
CREATE FUNCTION profile_media_private.remove_profile() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 UPDATE public.player_profile_private SET avatar_key=NULL WHERE profile_id=OLD.id;
 UPDATE public.profile_media_operations SET status='aborted' WHERE profile_id=OLD.id AND status='pending';
 UPDATE public.profile_media_objects o SET state='garbage',collect_after=clock_timestamp()+interval '24 hours' WHERE profile_id=OLD.id AND state IN ('staged','active') AND NOT EXISTS(SELECT 1 FROM public.player_profile_private p WHERE p.avatar_key=o.object_key);
 RETURN OLD;
END; $$;
CREATE TRIGGER profile_media_remove BEFORE DELETE ON public.player_profiles FOR EACH ROW EXECUTE FUNCTION profile_media_private.remove_profile();
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA profile_media_private FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.profile_media_ready(text),public.profile_media_attempt(),public.save_my_instagram(uuid,bigint,text,uuid),public.prepare_profile_image(uuid,uuid,bigint,text,uuid,text),public.commit_profile_image(uuid,uuid,text),public.abort_profile_image(uuid,uuid,text),public.profile_media_gc_candidates(text),public.claim_profile_media_gc(text,text),public.finish_profile_media_gc(text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.profile_media_ready(text),public.profile_media_attempt(),public.save_my_instagram(uuid,bigint,text,uuid),public.prepare_profile_image(uuid,uuid,bigint,text,uuid,text),public.commit_profile_image(uuid,uuid,text),public.abort_profile_image(uuid,uuid,text),public.profile_media_gc_candidates(text),public.claim_profile_media_gc(text,text),public.finish_profile_media_gc(text,text) TO authenticated;

-- immutable source 0049_profile_avatar_position.sql SHA256 2c2d00e8f4ba98fd6b8efa757083b96eee4db100968ca6b0bd60e9e315b05f75
ALTER TABLE public.player_profile_private
 ADD COLUMN avatar_focus_x double precision NOT NULL DEFAULT 0.5,
 ADD COLUMN avatar_focus_y double precision NOT NULL DEFAULT 0.5,
 ADD COLUMN avatar_zoom double precision NOT NULL DEFAULT 1,
 ADD COLUMN avatar_pose_version bigint NOT NULL DEFAULT 0,
 ADD CONSTRAINT profile_avatar_position_bounds CHECK (
  avatar_focus_x >= 0 AND avatar_focus_x <= 1 AND avatar_focus_y >= 0 AND avatar_focus_y <= 1
  AND avatar_zoom >= 1 AND avatar_zoom <= 4 AND avatar_pose_version >= 0
 );

-- 0048の画像確定/連携解除RPCを置換せず、画像や所有者が変わる全経路を保護する。
CREATE FUNCTION profile_media_private.reset_avatar_position() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NEW.avatar_key IS DISTINCT FROM OLD.avatar_key OR NEW.avatar_version IS DISTINCT FROM OLD.avatar_version
    OR NEW.owner_id IS DISTINCT FROM OLD.owner_id THEN
  NEW.avatar_focus_x:=0.5; NEW.avatar_focus_y:=0.5; NEW.avatar_zoom:=1;
  NEW.avatar_pose_version:=OLD.avatar_pose_version+1;
 END IF;
 RETURN NEW;
END; $$;
REVOKE ALL ON FUNCTION profile_media_private.reset_avatar_position() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER profile_avatar_position_reset BEFORE UPDATE OF avatar_key,avatar_version,owner_id
 ON public.player_profile_private FOR EACH ROW EXECUTE FUNCTION profile_media_private.reset_avatar_position();

CREATE FUNCTION public.save_my_avatar_position(p_profile uuid,p_expected_avatar bigint,p_expected_pose bigint,
 p_x double precision,p_y double precision,p_zoom double precision,p_ticket uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE uid uuid; m public.player_profile_private;
BEGIN
 uid:=profile_media_private.owner(p_profile);
 PERFORM profile_media_private.consume(p_ticket);
 IF p_expected_avatar IS NULL OR p_expected_pose IS NULL OR p_expected_avatar<0 OR p_expected_pose<0
  OR p_x IS NULL OR p_y IS NULL OR p_zoom IS NULL
  OR NOT(p_x>=0 AND p_x<=1 AND p_y>=0 AND p_y<=1 AND p_zoom>=1 AND p_zoom<=4) THEN
  RAISE EXCEPTION '写真の表示設定を確認してください' USING ERRCODE='22023';
 END IF;
 UPDATE public.player_profile_private
  SET avatar_focus_x=p_x,avatar_focus_y=p_y,avatar_zoom=p_zoom,avatar_pose_version=avatar_pose_version+1,updated_at=clock_timestamp()
  WHERE profile_id=p_profile AND owner_id=uid AND avatar_key IS NOT NULL
    AND avatar_version=p_expected_avatar AND avatar_pose_version=p_expected_pose
  RETURNING * INTO m;
 IF NOT FOUND THEN RAISE EXCEPTION '写真または表示位置が別の画面で変更されています。再読み込みしてください' USING ERRCODE='40001'; END IF;
 RETURN to_jsonb(m);
END; $$;
REVOKE ALL ON FUNCTION public.save_my_avatar_position(uuid,bigint,bigint,double precision,double precision,double precision,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.save_my_avatar_position(uuid,bigint,bigint,double precision,double precision,double precision,uuid) TO authenticated;

-- 本人の履歴だけを集計する。呼出者の既存RLS/SELECT権限をそのまま使い、所属候補はUI側で維持する。
CREATE FUNCTION public.get_my_profile_group_usage() RETURNS TABLE(club_id uuid,event_count bigint,last_used_at timestamptz)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path='' AS $$
 WITH owned AS MATERIALIZED (SELECT p.id FROM public.player_profiles p WHERE p.linked_auth_user_id=auth.uid()),
 recent AS MATERIALIZED (
  SELECT e.id,e.club_id,e.event_mode,e.created_at,e.created_by_auth_user_id FROM public.events e
  WHERE NOT e.is_deleted AND e.created_at>=statement_timestamp()-interval '90 days' AND e.created_at<=statement_timestamp()
 ), personal AS (
  SELECT e.* FROM recent e WHERE e.created_by_auth_user_id=auth.uid()
  OR EXISTS(SELECT 1 FROM public.event_participants p WHERE p.event_id=e.id AND p.participant_type='member'
   AND (p.player_profile_id IN(SELECT id FROM owned) OR p.profile_id=auth.uid())
   AND (p.status IS DISTINCT FROM 'absent' OR EXISTS(SELECT 1 FROM public.match_players mp WHERE mp.participant_id=p.id)))
  OR (e.event_mode='team' AND (
   EXISTS(SELECT 1 FROM public.event_team_matches m WHERE m.event_id=e.id AND
    (m.team_a_player1_profile_id IN(SELECT id FROM owned) OR m.team_a_player2_profile_id IN(SELECT id FROM owned)
     OR m.team_b_player1_profile_id IN(SELECT id FROM owned) OR m.team_b_player2_profile_id IN(SELECT id FROM owned)))
   OR EXISTS(SELECT 1 FROM public.event_team_rounds r CROSS JOIN LATERAL jsonb_array_elements(r.eligible) p
    WHERE r.event_id=e.id AND p->>'profile_id' IN(SELECT id::text FROM owned))
   OR EXISTS(SELECT 1 FROM public.event_team_attendance a JOIN public.club_members cm ON cm.id=a.member_id
    WHERE a.event_id=e.id AND a.status='active' AND (cm.player_profile_id IN(SELECT id FROM owned) OR cm.profile_id=auth.uid()))
  ))
 ), activity AS (
  SELECT 'friendly:'||e.id::text event_key,e.club_id,e.created_at FROM personal e WHERE e.club_id IS NOT NULL
  UNION
  SELECT 'friendly:'||e.id::text,s.club_id,e.created_at FROM personal e JOIN public.event_team_sides s ON s.event_id=e.id
   WHERE e.event_mode='team' AND s.club_id IS NOT NULL
  UNION
  SELECT 'official:'||e.id::text,e.club_id,e.created_at FROM public.official_events e
   WHERE NOT e.is_deleted AND e.club_id IS NOT NULL AND e.created_at>=statement_timestamp()-interval '90 days' AND e.created_at<=statement_timestamp()
   AND (e.created_by_auth_user_id=auth.uid() OR EXISTS(SELECT 1 FROM public.official_opponents o JOIN public.official_matches m ON m.official_opponent_id=o.id
    WHERE o.official_event_id=e.id AND (m.our_player1_profile_id IN(SELECT id FROM owned) OR m.our_player2_profile_id IN(SELECT id FROM owned))))
 )
 SELECT a.club_id,count(DISTINCT a.event_key),max(a.created_at) FROM activity a GROUP BY a.club_id;
$$;
REVOKE ALL ON FUNCTION public.get_my_profile_group_usage() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_profile_group_usage() TO authenticated;

-- immutable source 0050_private_profile_home_court.sql SHA256 6fd3c1dc98aa231cff32eb6153008ae25ffdb2d928342a7476a825dd9315c978
ALTER TABLE public.player_profile_private
 ADD COLUMN home_court_name text,
 ADD COLUMN home_court_version bigint NOT NULL DEFAULT 0,
 ADD CONSTRAINT profile_home_court_name_bounds CHECK(home_court_name IS NULL OR (char_length(home_court_name)>=1 AND char_length(home_court_name)<=80 AND home_court_name !~ '[[:cntrl:]]')),
 ADD CONSTRAINT profile_home_court_version_bounds CHECK(home_court_version>=0);

CREATE FUNCTION profile_media_private.reset_home_court() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NEW.owner_id IS DISTINCT FROM OLD.owner_id THEN NEW.home_court_name:=NULL;NEW.home_court_version:=OLD.home_court_version+1;END IF;
 RETURN NEW;
END; $$;
REVOKE ALL ON FUNCTION profile_media_private.reset_home_court() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER profile_home_court_reset BEFORE UPDATE OF owner_id ON public.player_profile_private
 FOR EACH ROW EXECUTE FUNCTION profile_media_private.reset_home_court();

CREATE FUNCTION public.save_my_home_court(p_profile uuid,p_expected bigint,p_name text,p_ticket uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE uid uuid; m public.player_profile_private; court text:=nullif(btrim(p_name),'');
BEGIN
 uid:=profile_media_private.owner(p_profile);
 PERFORM profile_media_private.consume(p_ticket);
 IF p_expected IS NULL OR p_expected<0 OR (court IS NOT NULL AND (char_length(court)>80 OR court ~ '[[:cntrl:]]')) THEN
  RAISE EXCEPTION 'ホームコートは80文字以内のコート名を入力してください' USING ERRCODE='22023';
 END IF;
 INSERT INTO public.player_profile_private(profile_id,owner_id) VALUES(p_profile,uid) ON CONFLICT(profile_id) DO NOTHING;
 UPDATE public.player_profile_private SET home_court_name=court,home_court_version=home_court_version+1,updated_at=clock_timestamp()
 WHERE profile_id=p_profile AND owner_id=uid AND home_court_version=p_expected RETURNING * INTO m;
 IF NOT FOUND THEN RAISE EXCEPTION 'ホームコートが別の画面で変更されています。再読み込みしてください' USING ERRCODE='40001';END IF;
 RETURN to_jsonb(m);
END; $$;
REVOKE ALL ON FUNCTION public.save_my_home_court(uuid,bigint,text,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.save_my_home_court(uuid,bigint,text,uuid) TO authenticated;

-- immutable source 0051_shared_home_facility.sql SHA256 7a4f39374f3ad328f103a26089e1e2745e36d453dd1446f2d8c0a40b1073289d
-- 施設IDを保った共通マスター。施設の追加/補正データは別の確認済みMigrationに分離する。
ALTER TABLE public.padel_facilities
 ADD COLUMN facility_key text UNIQUE,
 ADD COLUMN aliases text[] NOT NULL DEFAULT '{}',
 ADD COLUMN availability text NOT NULL DEFAULT 'unverified' CHECK(availability IN('open','seasonal','limited','guests_only','closed','unverified')),
 ADD COLUMN usage_note text,
 ADD COLUMN verified_on date;
ALTER TABLE public.player_profile_private
 ADD COLUMN home_facility_id uuid,
 ADD CONSTRAINT profile_home_facility_fkey FOREIGN KEY(home_facility_id) REFERENCES public.padel_facilities(id) ON DELETE RESTRICT;

-- 旧0050クライアントの自由入力保存は施設選択を明示的に解除する。既存CAS/本人/試行制限は同じ。
CREATE OR REPLACE FUNCTION public.save_my_home_court(p_profile uuid,p_expected bigint,p_name text,p_ticket uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE uid uuid; m public.player_profile_private; court text:=nullif(btrim(p_name),'');
BEGIN
 uid:=profile_media_private.owner(p_profile);
 PERFORM profile_media_private.consume(p_ticket);
 IF p_expected IS NULL OR p_expected<0 OR (court IS NOT NULL AND (char_length(court)>80 OR court ~ '[[:cntrl:]]')) THEN
  RAISE EXCEPTION 'ホームコートは80文字以内のコート名を入力してください' USING ERRCODE='22023';
 END IF;
 INSERT INTO public.player_profile_private(profile_id,owner_id) VALUES(p_profile,uid) ON CONFLICT(profile_id) DO NOTHING;
 UPDATE public.player_profile_private SET home_facility_id=NULL,home_court_name=court,home_court_version=home_court_version+1,updated_at=clock_timestamp()
 WHERE profile_id=p_profile AND owner_id=uid AND home_court_version=p_expected RETURNING * INTO m;
 IF NOT FOUND THEN RAISE EXCEPTION 'ホームコートが別の画面で変更されています。再読み込みしてください' USING ERRCODE='40001';END IF;
 RETURN to_jsonb(m);
END; $$;

CREATE OR REPLACE FUNCTION profile_media_private.reset_home_court() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NEW.owner_id IS DISTINCT FROM OLD.owner_id THEN NEW.home_facility_id:=NULL;NEW.home_court_name:=NULL;NEW.home_court_version:=OLD.home_court_version+1;END IF;
 RETURN NEW;
END; $$;

CREATE FUNCTION public.save_my_home_court_selection(p_profile uuid,p_expected bigint,p_facility uuid,p_name text,p_ticket uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE uid uuid; m public.player_profile_private; court text:=nullif(btrim(p_name),''); selected public.padel_facilities;
BEGIN
 uid:=profile_media_private.owner(p_profile);PERFORM profile_media_private.consume(p_ticket);
 IF p_expected IS NULL OR p_expected<0 THEN RAISE EXCEPTION '変更情報を確認してください' USING ERRCODE='22023';END IF;
 IF p_facility IS NOT NULL THEN
  SELECT * INTO selected FROM public.padel_facilities WHERE id=p_facility FOR SHARE;
  IF NOT FOUND OR selected.availability='closed' THEN RAISE EXCEPTION 'この施設は現在選択できません' USING ERRCODE='22023';END IF;
  court:=selected.name;
 END IF;
 IF court IS NOT NULL AND (char_length(court)>80 OR court ~ '[[:cntrl:]]') THEN RAISE EXCEPTION 'ホームコートは80文字以内のコート名を入力してください' USING ERRCODE='22023';END IF;
 INSERT INTO public.player_profile_private(profile_id,owner_id) VALUES(p_profile,uid) ON CONFLICT(profile_id) DO NOTHING;
 UPDATE public.player_profile_private SET home_facility_id=p_facility,home_court_name=court,home_court_version=home_court_version+1,updated_at=clock_timestamp()
 WHERE profile_id=p_profile AND owner_id=uid AND home_court_version=p_expected RETURNING * INTO m;
 IF NOT FOUND THEN RAISE EXCEPTION 'ホームコートが別の画面で変更されています。再読み込みしてください' USING ERRCODE='40001';END IF;
 RETURN to_jsonb(m)||jsonb_build_object('home_facility',CASE WHEN p_facility IS NOT NULL THEN jsonb_build_object('id',selected.id,'name',selected.name,'prefecture',selected.prefecture,'availability',selected.availability,'usage_note',selected.usage_note,'aliases',selected.aliases) ELSE NULL END);
END; $$;
REVOKE ALL ON FUNCTION public.save_my_home_court_selection(uuid,bigint,uuid,text,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.save_my_home_court_selection(uuid,bigint,uuid,text,uuid) TO authenticated;

-- immutable source 20261125010859_home_court_master_only.sql SHA256 853c08b84a8ed2c4f205751bf1e3cf338ca74f5041bc1f2d84714ec7ccc03bd2
-- ChatGPT candidate ONLY; not approved for production.
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='30s';
DO $preflight$
BEGIN
 IF current_user <> 'postgres' THEN RAISE EXCEPTION 'Unexpected migration role'; END IF;
 IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=to_regprocedure('public.save_my_home_court(uuid, bigint, text, uuid)')) IS DISTINCT FROM '616651b00b92b2ec52f0d2f12907c656' THEN RAISE EXCEPTION 'Baseline changed: public.save_my_home_court'; END IF;
 IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=to_regprocedure('public.save_my_home_court_selection(uuid, bigint, uuid, text, uuid)')) IS DISTINCT FROM 'a2ba8834ad9d738b40c8c01cacf03a5a' THEN RAISE EXCEPTION 'Baseline changed: public.save_my_home_court_selection'; END IF;
END $preflight$;
CREATE OR REPLACE FUNCTION public.save_my_home_court(p_profile uuid, p_expected bigint, p_name text, p_ticket uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE uid uuid; m public.player_profile_private; court text:=nullif(btrim(p_name),'');
BEGIN
 uid:=profile_media_private.owner(p_profile);
 PERFORM profile_media_private.consume(p_ticket);
 IF court IS NOT NULL THEN
  RAISE EXCEPTION 'ホームコートは施設一覧から選択してください。画面を再読み込みしてください' USING ERRCODE='22023';
 END IF;
 IF p_expected IS NULL OR p_expected<0 THEN
  RAISE EXCEPTION '変更情報を確認してください' USING ERRCODE='22023';
 END IF;
 INSERT INTO public.player_profile_private(profile_id,owner_id) VALUES(p_profile,uid) ON CONFLICT(profile_id) DO NOTHING;
 UPDATE public.player_profile_private SET home_facility_id=NULL,home_court_name=court,home_court_version=home_court_version+1,updated_at=clock_timestamp()
 WHERE profile_id=p_profile AND owner_id=uid AND home_court_version=p_expected RETURNING * INTO m;
 IF NOT FOUND THEN RAISE EXCEPTION 'ホームコートが別の画面で変更されています。再読み込みしてください' USING ERRCODE='40001';END IF;
 RETURN to_jsonb(m);
END; $function$;

CREATE OR REPLACE FUNCTION public.save_my_home_court_selection(p_profile uuid, p_expected bigint, p_facility uuid, p_name text, p_ticket uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE uid uuid; m public.player_profile_private; court text:=nullif(btrim(p_name),''); selected public.padel_facilities;
BEGIN
 uid:=profile_media_private.owner(p_profile);PERFORM profile_media_private.consume(p_ticket);
 IF p_expected IS NULL OR p_expected<0 THEN RAISE EXCEPTION '変更情報を確認してください' USING ERRCODE='22023';END IF;
 IF p_facility IS NULL AND court IS NOT NULL THEN
  RAISE EXCEPTION 'ホームコートは施設一覧から選択してください。画面を再読み込みしてください' USING ERRCODE='22023';
 END IF;
 IF p_facility IS NOT NULL THEN
  SELECT * INTO selected FROM public.padel_facilities WHERE id=p_facility FOR SHARE;
  IF NOT FOUND OR selected.availability='closed' THEN RAISE EXCEPTION 'この施設は現在選択できません' USING ERRCODE='22023';END IF;
  court:=selected.name;
 END IF;
 IF court IS NOT NULL AND (char_length(court)>80 OR court ~ '[[:cntrl:]]') THEN RAISE EXCEPTION 'ホームコートは80文字以内のコート名を入力してください' USING ERRCODE='22023';END IF;
 INSERT INTO public.player_profile_private(profile_id,owner_id) VALUES(p_profile,uid) ON CONFLICT(profile_id) DO NOTHING;
 UPDATE public.player_profile_private SET home_facility_id=p_facility,home_court_name=court,home_court_version=home_court_version+1,updated_at=clock_timestamp()
 WHERE profile_id=p_profile AND owner_id=uid AND home_court_version=p_expected RETURNING * INTO m;
 IF NOT FOUND THEN RAISE EXCEPTION 'ホームコートが別の画面で変更されています。再読み込みしてください' USING ERRCODE='40001';END IF;
 RETURN to_jsonb(m)||jsonb_build_object('home_facility',CASE WHEN p_facility IS NOT NULL THEN jsonb_build_object('id',selected.id,'name',selected.name,'prefecture',selected.prefecture,'availability',selected.availability,'usage_note',selected.usage_note,'aliases',selected.aliases) ELSE NULL END);
END; $function$;

DO $s2_post$ BEGIN
 IF EXISTS (SELECT 1 FROM pg_temp.s2_original_column_acl o LEFT JOIN pg_attribute a ON a.attrelid=o.attrelid AND a.attnum=o.attnum AND NOT a.attisdropped WHERE a.attname IS DISTINCT FROM o.attname OR a.attacl IS DISTINCT FROM o.attacl) THEN RAISE EXCEPTION 'S2 existing column ACL changed'; END IF;
 IF EXISTS (SELECT 1 FROM pg_temp.s2_original_policies o LEFT JOIN pg_policy p ON p.polrelid=o.polrelid AND p.polname=o.polname WHERE p.oid IS NULL OR to_jsonb(p) IS DISTINCT FROM o.value) THEN RAISE EXCEPTION 'S2 existing policy changed'; END IF;
 IF EXISTS (SELECT 1 FROM pg_temp.s2_original_triggers o LEFT JOIN pg_trigger t ON t.tgrelid=o.tgrelid AND t.tgname=o.tgname WHERE t.oid IS NULL OR pg_get_triggerdef(t.oid) IS DISTINCT FROM o.value OR t.tgenabled IS DISTINCT FROM o.tgenabled) THEN RAISE EXCEPTION 'S2 existing trigger changed'; END IF;
 IF EXISTS (SELECT 1 FROM pg_temp.s2_original_acl o JOIN pg_class c ON c.oid=o.oid WHERE c.relacl IS DISTINCT FROM o.relacl) THEN RAISE EXCEPTION 'S2 existing table ACL changed'; END IF;
 IF EXISTS (SELECT 1 FROM pg_class WHERE oid IN ('public.player_profile_private'::regclass,'public.profile_media_objects'::regclass,'public.profile_media_operations'::regclass,'public.profile_media_attempts'::regclass) AND NOT relrowsecurity) THEN RAISE EXCEPTION 'S2 RLS missing'; END IF;
 IF has_table_privilege('anon','public.player_profile_private','SELECT') OR has_table_privilege('authenticated','public.profile_media_objects','SELECT') THEN RAISE EXCEPTION 'S2 private data accessible'; END IF;
END $s2_post$;
