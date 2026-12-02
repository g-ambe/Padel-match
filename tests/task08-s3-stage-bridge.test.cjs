const {test}=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs');
const {memberPublicDatabase}=require('./fixtures/member-public-choice-db.cjs');
const read=p=>fs.readFileSync(p,'utf8');
test('S3 bridge upgrades exact pre-H51 named path, preserves privacy and allows public-choice candidate',async()=>{
 const f=await memberPublicDatabase(false,undefined,undefined,{skipH51:true}),d=f.db;
 try{
  assert.equal((await d.query("select md5(prosrc) h from pg_proc where oid='public.review_player_profile_link_named(uuid,text,text,text,boolean)'::regprocedure")).rows[0].h,'b2c99a353113bad278cea87abd24f83e');
  const original=(await d.query("select md5(prosrc) h from pg_proc where oid='public.review_player_profile_link(uuid,text,text)'::regprocedure")).rows[0].h;
  await d.exec("BEGIN; SET LOCAL padel.s1_isolated_rehearsal='s0-restored-offline';");
  await d.exec(read('supabase/maintenance/club-invitations/s3-groups/00_stage_named_bridge_CANDIDATE.sql'));
  assert.equal((await d.query("select md5(prosrc) h from pg_proc where oid='profile_link_private.review_player_profile_link_original(uuid,text,text)'::regprocedure")).rows[0].h,original);
  assert.equal((await d.query("select md5(prosrc) h from pg_proc where oid='public.review_player_profile_link_named(uuid,text,text,text,boolean)'::regprocedure")).rows[0].h,'3177a20ce5723492d99d9667adb194e8');
  await assert.rejects(()=>d.query("select public.review_player_profile_link($1,'approved',null)",[f.id(999)]),e=>e.code==='42501');
  // Rejected statements abort the outer transaction; retry setup and verify 01 in its own transaction.
  await d.exec('ROLLBACK;');
  await d.exec("BEGIN; SET LOCAL padel.s1_isolated_rehearsal='s0-restored-offline';");
  await d.exec(read('supabase/maintenance/club-invitations/s3-groups/00_stage_named_bridge_CANDIDATE.sql'));
  await d.exec(read('supabase/maintenance/club-invitations/s3-groups/01_public_choice_CANDIDATE.sql'));
  assert.equal((await d.query("select has_function_privilege('authenticated','profile_link_private.review_player_profile_link_original(uuid,text,text)','EXECUTE') allowed")).rows[0].allowed,false);
  await d.exec('ROLLBACK;');
  assert.equal((await d.query("select md5(prosrc) h from pg_proc where oid='public.review_player_profile_link_named(uuid,text,text,text,boolean)'::regprocedure")).rows[0].h,'b2c99a353113bad278cea87abd24f83e');
 }finally{await d.close()}
});
test('S3 bridge supports named OFF approval, blocks third party and keeps merge audit in synthetic DB',async()=>{
 const f=await memberPublicDatabase(false,undefined,undefined,{skipH51:true}),d=f.db,id=f.id;
 try{
  await d.exec("BEGIN; SET LOCAL padel.s1_isolated_rehearsal='s0-restored-offline';");
  await d.exec(read('supabase/maintenance/club-invitations/s3-groups/00_stage_named_bridge_CANDIDATE.sql'));
  // H52 is a separate candidate, included here solely in this synthetic test;
  // its production FK assumptions are not asserted for Stage.
  const h52=read('supabase/maintenance/group-foundation/168_h52_media_reference_guard_CANDIDATE.sql').split('\n').filter(line=>!['begin;','commit;'].includes(line.trim().toLowerCase())).join('\n');
  await d.exec("create table public.h51_postcutover_data_preservation(marker text);insert into public.h51_postcutover_data_preservation values('retained');");
  await d.exec(h52);await d.exec('drop table public.h51_postcutover_data_preservation');
  await d.exec(read('supabase/maintenance/club-invitations/s3-groups/01_public_choice_CANDIDATE.sql'));
  await d.query("update clubs set visibility='public' where id=$1",[id(600)]);
  await d.query('insert into player_profiles(id,display_name) values($1,$2)',[id(210),'架空未連携']);
  const member=(await d.query("insert into club_members(club_id,player_profile_id,role) values($1,$2,'member') returning id",[id(600),id(210)])).rows[0].id;
  await f.as(1);const link=await f.rpc('request_player_profile_link',[id(600),member,id(6)]);
  await f.as(6);const preview=await f.rpc('get_player_profile_link_request',[link]);
  await d.exec('SAVEPOINT unauthorized');await f.as(4);
  await assert.rejects(()=>f.rpc('review_player_profile_link_named',[link,preview.review_token,'架空名',null,false]),e=>e.code==='42501');
  await d.exec('ROLLBACK TO SAVEPOINT unauthorized');
  await f.as(6);const result=await f.rpc('review_player_profile_link_named',[link,preview.review_token,'架空名',null,false]);
  assert.equal(result.public_name_enabled,false);assert.equal(result.public_name_confirmed,false);
  await d.exec('reset role');const cm=(await d.query('select * from club_members where id=$1',[member])).rows[0];assert.equal(cm.club_name_public_choice,'off');
  const audit=(await d.query("select after_row from profile_link_private.merge_changes where merge_id=$1 and source_table='club_members' and row_id=$2",[result.merge_id,member])).rows[0];assert.equal(audit.after_row.club_name_public_choice,'off');
  await d.exec('ROLLBACK;');
 }finally{await d.close()}
});
test('S3 bridge fails closed when named baseline differs',async()=>{
 const f=await memberPublicDatabase(false,undefined,undefined,{skipH51:true}),d=f.db;
 try{
  const def=(await d.query("select pg_get_functiondef('public.review_player_profile_link_named(uuid,text,text,text,boolean)'::regprocedure) def")).rows[0].def;
  assert(def.includes('v_user:=auth.uid();'));
  await d.exec(def.replace('v_user:=auth.uid();','v_user:=auth.uid(); -- synthetic difference'));
  await d.exec("BEGIN; SET LOCAL padel.s1_isolated_rehearsal='s0-restored-offline';");
  await assert.rejects(()=>d.exec(read('supabase/maintenance/club-invitations/s3-groups/00_stage_named_bridge_CANDIDATE.sql')),/S3 Stage named baseline differs/);
  await d.exec('ROLLBACK;');
  assert.equal((await d.query("select to_regprocedure('profile_link_private.review_player_profile_link_original(uuid,text,text)') is null absent")).rows[0].absent,true);
 }finally{await d.close()}
});
test('S3 bridge preserves recipient rejection and manager cancellation',async()=>{
 const f=await memberPublicDatabase(false,undefined,undefined,{skipH51:true}),d=f.db,id=f.id;
 try{
  await d.exec("BEGIN; SET LOCAL padel.s1_isolated_rehearsal='s0-restored-offline';");
  await d.exec(read('supabase/maintenance/club-invitations/s3-groups/00_stage_named_bridge_CANDIDATE.sql'));
  for(const [n,decision] of [[220,'rejected'],[221,'cancelled']]){
   await d.exec('reset role');await d.query('insert into player_profiles(id,display_name) values($1,$2)',[id(n),'架空未連携']);
   const member=(await d.query("insert into club_members(club_id,player_profile_id,role) values($1,$2,'member') returning id",[id(600),id(n)])).rows[0].id;
   await f.as(1);const link=await f.rpc('request_player_profile_link',[id(600),member,id(6)]);
   await f.as(decision==='rejected'?6:1);const result=await f.rpc('review_player_profile_link',[link,decision,null]);assert.equal(result.status,decision);
  }
  await d.exec('reset role');await d.exec('ROLLBACK;');
 }finally{await d.close()}
});
