const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const {fixedPairDatabase,id}=require('./fixtures/fixed-pair-db.cjs');
const {memberPublicDatabase}=require('./fixtures/member-public-choice-db.cjs');
const read=p=>fs.readFileSync(p,'utf8');
test('S2 candidate applies to synthetic base and protects profile and facility references',async()=>{
 const f=await fixedPairDatabase(true); const d=f.db;
 try{
  for(const n of ['0044_friendly_team_attendance.sql','0045_friendly_team_random_rounds.sql','0046_user_preferences_tutorial_status.sql','0047_event_result_video.sql']) await d.exec(read('supabase/migrations/'+n));
  const before=(await d.query('select id,main_facility_id from public.clubs order by id')).rows;
  await d.exec("BEGIN; SET LOCAL padel.s1_isolated_rehearsal='s0-restored-offline';");
  await d.exec(read('supabase/maintenance/club-invitations/s2-profile/01_profile_media_CANDIDATE.sql'));
  assert.deepEqual((await d.query('select id,main_facility_id from public.clubs order by id')).rows,before);
  const c=(await d.query("select relrowsecurity from pg_class where oid='public.player_profile_private'::regclass")).rows[0]; assert.equal(c.relrowsecurity,true);
  assert.equal((await d.query("select has_table_privilege('anon','public.player_profile_private','SELECT') allowed")).rows[0].allowed,false);
  await f.as(1);const ticket=await f.rpc('profile_media_attempt',[]);
  const result=await f.rpc('save_my_home_court_selection',[id(101),0,null,null,ticket]);assert.equal(result.home_facility_id,null);assert.equal(result.home_court_name,null);
  await d.exec('reset role');await d.exec('ROLLBACK;');
  assert.equal((await d.query("select to_regclass('public.player_profile_private') is null absent")).rows[0].absent,true);
 }finally{await d.close()}
});
test('S3 candidate applies to synthetic baseline without relaxing member RLS',async()=>{
 const f=await memberPublicDatabase(false);const d=f.db;
 try{
  await d.exec("BEGIN; SET LOCAL padel.s1_isolated_rehearsal='s0-restored-offline';");
  await d.exec(read('supabase/maintenance/club-invitations/s3-groups/01_public_choice_CANDIDATE.sql'));
  assert.equal((await d.query("select relrowsecurity from pg_class where oid='public.club_members'::regclass")).rows[0].relrowsecurity,true);
  assert.equal((await d.query("select has_table_privilege('anon','public.club_members','SELECT') allowed")).rows[0].allowed,false);
  assert.equal((await d.query("select to_regprocedure('public.save_club_member_field_v2(uuid,uuid,text,text,boolean,text,text,boolean,text)') is not null present")).rows[0].present,true);
  await d.exec('ROLLBACK;');
 }finally{await d.close()}
});
test('S2 candidate refuses a change to an existing column grant and rolls it back',async()=>{
 const f=await fixedPairDatabase(true),d=f.db;
 try{
  for(const n of ['0044_friendly_team_attendance.sql','0045_friendly_team_random_rounds.sql','0046_user_preferences_tutorial_status.sql','0047_event_result_video.sql'])await d.exec(read('supabase/migrations/'+n));
  await d.exec('GRANT SELECT (display_name) ON public.player_profiles TO authenticated');
  const before=(await d.query("select attacl::text acl from pg_attribute where attrelid='public.player_profiles'::regclass and attname='display_name'")).rows[0].acl;
  await d.exec("BEGIN; SET LOCAL padel.s1_isolated_rehearsal='s0-restored-offline';");
  const candidate=read('supabase/maintenance/club-invitations/s2-profile/01_profile_media_CANDIDATE.sql').replace('DO $s2_post$ BEGIN', 'REVOKE SELECT (display_name) ON public.player_profiles FROM authenticated;\nDO $s2_post$ BEGIN');
  await assert.rejects(()=>d.exec(candidate),/S2 existing column ACL changed/);await d.exec('ROLLBACK;');
  assert.equal((await d.query("select attacl::text acl from pg_attribute where attrelid='public.player_profiles'::regclass and attname='display_name'")).rows[0].acl,before);
 }finally{await d.close()}
});
test('S3 candidate refuses a change to an existing column grant and rolls it back',async()=>{
 const f=await memberPublicDatabase(false),d=f.db;
 try{
  await d.exec('GRANT SELECT (display_name) ON public.player_profiles TO authenticated');
  const before=(await d.query("select attacl::text acl from pg_attribute where attrelid='public.player_profiles'::regclass and attname='display_name'")).rows[0].acl;
  await d.exec("BEGIN; SET LOCAL padel.s1_isolated_rehearsal='s0-restored-offline';");
  const candidate=read('supabase/maintenance/club-invitations/s3-groups/01_public_choice_CANDIDATE.sql').replace('DO $s3_post$ BEGIN', 'REVOKE SELECT (display_name) ON public.player_profiles FROM authenticated;\nDO $s3_post$ BEGIN');
  await assert.rejects(()=>d.exec(candidate),/S3 existing column ACL changed/);await d.exec('ROLLBACK;');
  assert.equal((await d.query("select attacl::text acl from pg_attribute where attrelid='public.player_profiles'::regclass and attname='display_name'")).rows[0].acl,before);
 }finally{await d.close()}
});
