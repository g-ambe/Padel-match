// Synthetic-only PGlite, no external connections, backup, or real data.
const {test}=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),crypto=require('node:crypto');
const {memberPublicDatabase}=require('./fixtures/member-public-choice-db.cjs');
const read=p=>fs.readFileSync(p,'utf8');
const s3=read('supabase/maintenance/club-invitations/s3-groups/02_stage_bridge_review_revision_CANDIDATE.sql');
const h52=read('supabase/maintenance/club-invitations/s3-groups/03_stage_h52_review_CANDIDATE.sql');
const choice=read('supabase/maintenance/club-invitations/s3-groups/01_public_choice_CANDIDATE.sql');
const md5=s=>crypto.createHash('md5').update(s).digest('hex');
const extract=(text,name)=>{const start=text.toLowerCase().indexOf('function '+name.toLowerCase()+'(');assert(start>=0);const tail=text.slice(start);const m=tail.match(/\bAS\s+(\$\w*\$)([\s\S]*?)\1/i);assert(m);return m[2]};
test('Stage recorded function fingerprints independently reproduced from checked-in source',()=>{
 const old=read('supabase/maintenance/group-foundation/28_h08_staging_consent_scope_guard_apply.sql');
 const migration=read('supabase/migrations/0039_player_profile_consent_linking.sql');
 const named=read('supabase/migrations/0061_receiver_named_profile_link.sql');
 for(const [s,n,expected] of [[old,'public.review_player_profile_link','b135f4f631f2edb3c8dd687180c54e2e'],[named,'public.review_player_profile_link_named','b2c99a353113bad278cea87abd24f83e'],[migration,'profile_link_private.lock_references','406757f4aa4c9cd7d1f7b82a588e4215'],[migration,'profile_link_private.check_reference_schema','9e537bae4c7ae90b9d0c2d6c0058d5b1']]) assert.equal(md5(extract(s,n)),expected,n);
});
async function fixture(){
 const f=await memberPublicDatabase(false,undefined,undefined,{s2Candidate:true,skipH51:true});const d=f.db;
 const sql=read('supabase/maintenance/group-foundation/28_h08_staging_consent_scope_guard_apply.sql');
 const match=sql.match(/CREATE OR REPLACE FUNCTION public\.review_player_profile_link\([\s\S]*?\$function\$;/);assert(match);await d.exec(match[0]);
 await d.exec("grant execute on function public.review_player_profile_link(uuid,text,text), public.review_player_profile_link_named(uuid,text,text,text,boolean) to service_role; revoke all on schema profile_link_private from public,anon,authenticated,service_role;");return f;
}
// Only PGlite's fresh in-memory DB is accepted; no host, network, or supplied connection.
async function isolatedTransaction(d,body){await d.exec('BEGIN');try{await d.exec("SET LOCAL padel.s1_isolated_rehearsal='s0-restored-offline'");return await body()}finally{await d.exec('ROLLBACK')}}
test('actual revised S3 applies within one synthetic transaction and rolls back ACL and functions on success and error',async()=>{
 const f=await fixture(),d=f.db;try{
 const sig="'public.review_player_profile_link(uuid,text,text)'::regprocedure";
 const state=async()=> (await d.query(`select md5(prosrc) h,proacl::text acl from pg_proc where oid=${sig}`)).rows[0];
 const before=await state();assert.equal(before.h,'b135f4f631f2edb3c8dd687180c54e2e');
 await isolatedTransaction(d,async()=>{await d.exec(s3);await d.exec(choice);assert.equal((await d.query("select has_function_privilege('service_role','public.review_player_profile_link(uuid,text,text)','execute') ok")).rows[0].ok,true);assert.equal((await d.query("select has_function_privilege('service_role','profile_link_private.review_player_profile_link_original(uuid,text,text)','execute') ok")).rows[0].ok,false)});
 assert.deepEqual(await state(),before);assert.equal((await d.query("select to_regprocedure('profile_link_private.review_player_profile_link_original(uuid,text,text)') is null absent")).rows[0].absent,true);
 await assert.rejects(()=>isolatedTransaction(d,async()=>{await d.exec(s3);await d.exec('select 1/0')}),e=>e.code==='22012');assert.deepEqual(await state(),before);
 await assert.rejects(()=>isolatedTransaction(d,async()=>{await d.exec(s3);await d.exec(s3)}));assert.deepEqual(await state(),before);
 }finally{await d.close()}
});
test('actual H52 refuses incomplete synthetic Stage history and leaves earlier S3 DDL rolled back',async()=>{
 const f=await fixture(),d=f.db;try{
 await assert.rejects(()=>isolatedTransaction(d,async()=>{await d.exec(s3);await d.exec(choice);await d.exec(h52)}),/H52 Stage history differs/);
 assert.equal((await d.query("select to_regprocedure('profile_link_private.review_player_profile_link_original(uuid,text,text)') is null absent")).rows[0].absent,true);
 }finally{await d.close()}
});
test('revised S3 preserves H08 other-club rejection and third-party authorization with synthetic records',async()=>{
 const f=await fixture(),d=f.db,id=f.id;try{await isolatedTransaction(d,async()=>{
  await d.exec(s3);await d.exec(choice);
  await d.query('insert into player_profiles(id,display_name) values($1,$2)',[id(310),'架空未連携']);
  const member=(await d.query("insert into club_members(club_id,player_profile_id,role) values($1,$2,'member') returning id",[id(600),id(310)])).rows[0].id;
  await f.as(1);const link=await f.rpc('request_player_profile_link',[id(600),member,id(6)]);
  await f.as(6);const preview=await f.rpc('get_player_profile_link_request',[link]);
  await d.exec('SAVEPOINT third_party');await f.as(4);
  await assert.rejects(()=>f.rpc('review_player_profile_link_named',[link,preview.review_token,'架空名',null,false]),e=>e.code==='42501');
  await d.exec('ROLLBACK TO SAVEPOINT third_party');await d.exec('reset role');
  await d.query("insert into club_members(club_id,player_profile_id,role) values($1,$2,'member')",[id(601),id(310)]);
  await d.exec('SAVEPOINT cross_club');await f.as(6);
  await assert.rejects(()=>f.rpc('review_player_profile_link_named',[link,preview.review_token,'架空名',null,false]),/別グループの所属/);
  await d.exec('ROLLBACK TO SAVEPOINT cross_club');await d.exec('reset role');
  assert.equal((await d.query('select status from player_profile_link_requests where id=$1',[link])).rows[0].status,'pending');
  assert.equal((await d.query('select count(*)::int n from player_profile_merges where link_request_id=$1',[link])).rows[0].n,0);
 })}finally{await d.close()}
});
