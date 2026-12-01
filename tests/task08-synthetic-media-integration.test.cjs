// Synthetic-only PGlite: S2 -> Stage bridge -> synthetic H52 -> S3 choice.
// Fake DB metadata only; no R2, hosted DB, real Auth or real users.
const {test}=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs');
const {memberPublicDatabase}=require('./fixtures/member-public-choice-db.cjs');
const read=p=>fs.readFileSync(p,'utf8');
test('integrated media references, consent, merge, restore and unknown FK boundaries',async()=>{
 const f=await memberPublicDatabase(true,undefined,undefined,{s2Candidate:true,stageBridge:true,s3Candidate:true}),d=f.db,id=f.id;
 const imageKey='profiles/synthetic/target.webp',sourceKey='profiles/synthetic/source.webp';
 const table=async(name,where,args)=>(await d.query(`select to_jsonb(t) row from ${name} t where ${where}`,args)).rows.map(x=>x.row);
 try{
  const acl=async()=>JSON.stringify((await d.query("select c.oid::text,c.relacl::text,c.relrowsecurity,c.relforcerowsecurity from pg_class c where c.oid in ('public.club_members'::regclass,'public.player_profiles'::regclass,'public.player_profile_private'::regclass,'public.profile_media_objects'::regclass,'public.profile_media_operations'::regclass) order by c.oid")).rows);
  const beforeAcl=await acl();
  await d.query("update clubs set visibility='public' where id=$1",[id(600)]);
  await d.query("insert into profile_media_objects(object_key,profile_id,request_id,state) values($1,$2,$3,'active')",[imageKey,id(106),id(9001)]);
  await d.query('insert into player_profile_private(profile_id,owner_id,avatar_key,avatar_version) values($1,$2,$3,1)',[id(106),id(6),imageKey]);
  await d.query("insert into profile_media_operations(request_id,actor_id,profile_id,kind,status,object_key,expected_version,committed_at) values($1,$2,$3,'upload','committed',$4,0,now())",[id(9001),id(6),id(106),imageKey]);
  const operationBefore=await table('profile_media_operations','request_id=$1',[id(9001)]);
  const targetBefore=await table('player_profile_private','profile_id=$1',[id(106)]), imageBefore=await table('profile_media_objects','object_key=$1',[imageKey]);
  await d.query('insert into player_profiles(id,display_name) values($1,$2)',[id(210),'仮の画像参照']);
  const srcMember=(await d.query("insert into club_members(club_id,player_profile_id,role) values($1,$2,'member') returning id",[id(600),id(210)])).rows[0].id;
  await d.query("insert into profile_media_objects(object_key,profile_id,request_id,state) values($1,$2,$3,'garbage')",[sourceKey,id(210),id(9002)]);
  const sourceBefore=await table('profile_media_objects','object_key=$1',[sourceKey]);
  await f.as(1);const badLink=await f.rpc('request_player_profile_link',[id(600),srcMember,id(6)]);
  await f.as(6);const badPreview=await f.rpc('get_player_profile_link_request',[badLink]);
  await f.as(4);await assert.rejects(()=>f.rpc('review_player_profile_link_named',[badLink,badPreview.review_token,'架空',null,false]),e=>e.code==='42501');
  await f.as(6);await assert.rejects(()=>f.rpc('review_player_profile_link_named',[badLink,badPreview.review_token,'架空',null,false]),/H52 source private\/media references require separate review/);
  await d.exec('reset role');assert.deepEqual(await table('profile_media_objects','object_key=$1',[sourceKey]),sourceBefore);assert.deepEqual(await table('player_profile_private','profile_id=$1',[id(106)]),targetBefore);
  assert.equal((await d.query('select status from player_profile_link_requests where id=$1',[badLink])).rows[0].status,'pending');
  assert.equal((await d.query('select count(*)::int n from player_profile_merges where link_request_id=$1',[badLink])).rows[0].n,0);
  await d.query('insert into player_profiles(id,display_name) values($1,$2)',[id(211),'架空通常仮']);
  const member=(await d.query("insert into club_members(club_id,player_profile_id,role) values($1,$2,'member') returning id",[id(600),id(211)])).rows[0].id;
  await f.as(1);const link=await f.rpc('request_player_profile_link',[id(600),member,id(6)]);
  await f.as(6);const preview=await f.rpc('get_player_profile_link_request',[link]);
  const merged=await f.rpc('review_player_profile_link_named',[link,preview.review_token,'架空本人',null,false]);
  await d.exec('reset role');assert.deepEqual(await table('player_profile_private','profile_id=$1',[id(106)]),targetBefore);assert.deepEqual(await table('profile_media_objects','object_key=$1',[imageKey]),imageBefore);
  const audit=(await d.query("select after_row from profile_link_private.merge_changes where merge_id=$1 and source_table='club_members' and row_id=$2",[merged.merge_id,member])).rows[0];assert(audit&&audit.after_row.club_name_public_choice==='off');
  let restore=read('supabase/maintenance/group-member-public-choice/02_restore_compat_candidate.sql');
  assert.equal((restore.match(/\nrollback;\s*$/ig)||[]).length,1);
  restore=restore.replace('-- 復旧対象挿入位置',`insert into reviewed_merge_restore values ('${merged.merge_id}');`).replace(/\nrollback;\s*$/i,'\ncommit;');
  await d.exec(restore);
  assert.equal((await d.query('select player_profile_id from club_members where id=$1',[member])).rows[0].player_profile_id,id(211));
  assert((await d.query('select restored_at from player_profile_merges where id=$1',[merged.merge_id])).rows[0].restored_at);
  assert.deepEqual(await table('player_profile_private','profile_id=$1',[id(106)]),targetBefore);assert.deepEqual(await table('profile_media_objects','object_key=$1',[imageKey]),imageBefore);
  await assert.rejects(()=>d.exec(restore),/復旧済み/);await d.exec('rollback;');
  assert.deepEqual(await table('profile_media_operations','request_id=$1',[id(9001)]),operationBefore);
  assert.equal((await d.query("select count(*)::int n from notifications where type='profile_merge_restored' and related_profile_link_request_id=$1",[link])).rows[0].n,1);
  await d.query('insert into player_profiles(id,display_name) values($1,$2)',[id(212),'架空未知FK']);
  const unknownMember=(await d.query("insert into club_members(club_id,player_profile_id,role) values($1,$2,'member') returning id",[id(600),id(212)])).rows[0].id;
  await f.as(1);const unknownLink=await f.rpc('request_player_profile_link',[id(600),unknownMember,id(6)]);
  await f.as(6);const unknownPreview=await f.rpc('get_player_profile_link_request',[unknownLink]);await d.exec('reset role');
  await d.exec('create table public.synthetic_unknown_profile_fk(id uuid primary key,profile_id uuid references public.player_profiles(id));');
  await assert.rejects(()=>d.query('select profile_link_private.check_reference_schema()'),/未確認の外部キー/);
  await f.as(6);await assert.rejects(()=>f.rpc('review_player_profile_link_named',[unknownLink,unknownPreview.review_token,'架空',null,false]),/未確認の外部キー/);
  await d.exec('reset role');assert.equal((await d.query('select status from player_profile_link_requests where id=$1',[unknownLink])).rows[0].status,'pending');
  assert.equal((await d.query('select count(*)::int n from player_profile_merges where link_request_id=$1',[unknownLink])).rows[0].n,0);
  await d.exec('drop table public.synthetic_unknown_profile_fk;');
  assert.deepEqual(await table('profile_media_objects','object_key=$1',[sourceKey]),sourceBefore);assert.equal(await acl(),beforeAcl);
 }finally{await d.close()}
});
