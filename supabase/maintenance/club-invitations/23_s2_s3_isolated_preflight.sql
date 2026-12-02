-- TASK-08-02 S2/S3 metadata-only preflight; never a migration or live apply.
-- Run only after the restored S0 database has been verified and isolated.
BEGIN READ ONLY;
SET LOCAL search_path = '';
SELECT jsonb_build_object(
 's2', jsonb_build_object(
  'private_profile',to_regclass('public.player_profile_private') IS NOT NULL,
  'media_objects',to_regclass('public.profile_media_objects') IS NOT NULL,
  'media_operations',to_regclass('public.profile_media_operations') IS NOT NULL,
  'media_attempts',to_regclass('public.profile_media_attempts') IS NOT NULL,
  'facility_master',to_regclass('public.padel_facilities') IS NOT NULL,
  'facility_selection',to_regprocedure('public.save_my_home_court_selection(uuid,bigint,uuid,text,uuid)') IS NOT NULL),
 's3', jsonb_build_object(
  'clubs',to_regclass('public.clubs') IS NOT NULL,
  'members',to_regclass('public.club_members') IS NOT NULL,
  'player_profiles',to_regclass('public.player_profiles') IS NOT NULL,
  'public_directory',to_regprocedure('public.get_public_club_directory(uuid)') IS NOT NULL,
  'member_roster',to_regprocedure('public.get_club_roster(uuid)') IS NOT NULL,
  'membership_list',to_regprocedure('public.get_my_club_memberships()') IS NOT NULL,
  'named_join',to_regprocedure('public.submit_public_club_claim(uuid,uuid,text,text)') IS NOT NULL,
  'member_rls',(SELECT c.relrowsecurity FROM pg_catalog.pg_class c WHERE c.oid=to_regclass('public.club_members')),
  'profiles_rls',(SELECT c.relrowsecurity FROM pg_catalog.pg_class c WHERE c.oid=to_regclass('public.player_profiles')))) AS result;
ROLLBACK;
