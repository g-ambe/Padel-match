// Fresh PGlite synthetic fixture only. No hosted DB, backups, or external data.
const {test}=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),crypto=require('node:crypto');
const {memberPublicDatabase}=require('./fixtures/member-public-choice-db.cjs');
const read=p=>fs.readFileSync(p,'utf8');
const root='supabase/maintenance/club-invitations/s3-groups/';
const s3=read(root+'02_stage_bridge_review_revision_CANDIDATE.sql'),choice=read(root+'01_public_choice_CANDIDATE.sql'),h52=read(root+'03_stage_h52_review_CANDIDATE.sql');
const md5=s=>crypto.createHash('md5').update(s).digest('hex');
async function fixture(){
 const f=await memberPublicDatabase(false,undefined,undefined,{s2Candidate:true,skipH51:true}),d=f.db;
 const legacy=read('supabase/maintenance/group-foundation/28_h08_staging_consent_scope_guard_apply.sql').match(/CREATE OR REPLACE FUNCTION public\.review_player_profile_link\([\s\S]*?\$function\$;/)[0];await d.exec(legacy);
 await d.exec("grant execute on function public.review_player_profile_link(uuid,text,text), public.review_player_profile_link_named(uuid,text,text,text,boolean) to service_role; revoke all on schema profile_link_private from public,anon,authenticated,service_role;");
 const merge=await d.query("select pg_get_functiondef('profile_link_private.merge_profiles(uuid,uuid,uuid,uuid,uuid,uuid,uuid,uuid)'::regprocedure) def");
 const before='or (p_source <> p_user and exists (select 1 from public.player_stats where profile_id = p_source))',after='/* 旧累計は既存ID・数値のまま保持する */';
 assert.equal(merge.rows[0].def.split(before).length,2);await d.exec(merge.rows[0].def.replace(before,after));
 assert.equal((await d.query("select md5(prosrc) h from pg_proc where oid='profile_link_private.merge_profiles(uuid,uuid,uuid,uuid,uuid,uuid,uuid,uuid)'::regprocedure")).rows[0].h,'1ad98da04d2274cb53b47747650ca68d');
 await d.exec("delete from supabase_migrations.schema_migrations");
 const rows=read('tests/fixtures/task08-stage-history.txt').trim().split('\n').map(l=>l.split(' '));assert.equal(rows.length,74);
 for(const r of rows)await d.query('insert into supabase_migrations.schema_migrations(version,name) values($1,$2)',r);
 assert.equal((await d.query("select md5(coalesce(jsonb_agg(jsonb_build_array(version,name) order by version),'[]'::jsonb)::text) h from supabase_migrations.schema_migrations")).rows[0].h,'02059ebfb06f8133732dbacf26716d67');
 // Stage recorded no official_matches FK; modify only ephemeral synthetic schema.
 const fks=(await d.query("select c.conname from pg_constraint c where c.contype='f' and c.conrelid='public.official_matches'::regclass and c.confrelid='public.player_profiles'::regclass")).rows;
 for(const {conname} of fks)await d.exec('alter table public.official_matches drop constraint "'+conname.replaceAll('"','""')+'"');
 return f;
}
async function tx(d,fn){await d.exec('BEGIN');try{await d.exec("set local padel.s1_isolated_rehearsal='s0-restored-offline'");return await fn()}finally{await d.exec('ROLLBACK')}}
test('exact Stage H52 candidate applies with reconstructed body/history and rolls back',async()=>{
 const f=await fixture(),d=f.db;try{
 const before=(await d.query("select md5(prosrc) h,proacl::text acl from pg_proc where oid='profile_link_private.merge_profiles(uuid,uuid,uuid,uuid,uuid,uuid,uuid,uuid)'::regprocedure")).rows[0];
 await tx(d,async()=>{await d.exec(s3);await d.exec(choice);await d.exec(h52);await d.exec('select profile_link_private.check_reference_schema()');
 assert.notEqual((await d.query("select md5(prosrc) h from pg_proc where oid='profile_link_private.merge_profiles(uuid,uuid,uuid,uuid,uuid,uuid,uuid,uuid)'::regprocedure")).rows[0].h,before.h);
 await assert.rejects(()=>d.exec(h52));});
 assert.deepEqual((await d.query("select md5(prosrc) h,proacl::text acl from pg_proc where oid='profile_link_private.merge_profiles(uuid,uuid,uuid,uuid,uuid,uuid,uuid,uuid)'::regprocedure")).rows[0],before);
 }finally{await d.close()}
});
test('exact H52 protects source media, target image, unknown FK, merge and audit in synthetic DB',async()=>{
 const f=await fixture(),d=f.db,id=f.id;try{await tx(d,async()=>{
 await d.exec(s3);await d.exec(choice);await d.exec(h52);
 await d.query("update clubs set visibility='public' where id=$1",[id(600)]);
 const key='profiles/synthetic/h52-target.webp';
 await d.query("insert into profile_media_objects(object_key,profile_id,request_id,state) values($1,$2,$3,'active')",[key,id(106),id(9001)]);
 await d.query('insert into player_profile_private(profile_id,owner_id,avatar_key,avatar_version) values($1,$2,$3,1)',[id(106),id(6),key]);
 const target=(await d.query('select to_jsonb(t) v from player_profile_private t where profile_id=$1',[id(106)])).rows[0].v;
 await d.query('insert into player_profiles(id,display_name) values($1,$2)',[id(310),'架空画像参照']);
 const m=(await d.query("insert into club_members(club_id,player_profile_id,role) values($1,$2,'member') returning id",[id(600),id(310)])).rows[0].id;
 await d.query("insert into profile_media_objects(object_key,profile_id,request_id,state) values($1,$2,$3,'garbage')",['profiles/synthetic/h52-source.webp',id(310),id(9002)]);
 await f.as(1);const bad=await f.rpc('request_player_profile_link',[id(600),m,id(6)]);await f.as(6);const bp=await f.rpc('get_player_profile_link_request',[bad]);
 await d.exec('SAVEPOINT deny_source');await assert.rejects(()=>f.rpc('review_player_profile_link_named',[bad,bp.review_token,'架空',null,false]),/H52 source private\/media references/);await d.exec('ROLLBACK TO SAVEPOINT deny_source');await d.exec('reset role');
 assert.equal((await d.query('select status from player_profile_link_requests where id=$1',[bad])).rows[0].status,'pending');
 await d.query('insert into player_profiles(id,display_name) values($1,$2)',[id(311),'架空通常']);
 const n=(await d.query("insert into club_members(club_id,player_profile_id,role) values($1,$2,'member') returning id",[id(600),id(311)])).rows[0].id;
 await d.query('insert into official_events(id,club_id,title) values($1,$2,$3)',[id(720),id(600),'架空公式戦']);
 await d.query('insert into official_opponents(id,official_event_id,opponent_team_name) values($1,$2,$3)',[id(721),id(720),'架空対戦相手']);
 await d.query('insert into official_matches(id,official_event_id,official_opponent_id,match_order,our_player1_profile_id,our_score,opponent_score,youtube_url) values($1,$2,$3,1,$4,6,4,$5)',[id(722),id(720),id(721),id(311),'https://example.test/synthetic']);
 await f.as(1);const link=await f.rpc('request_player_profile_link',[id(600),n,id(6)]);await f.as(6);const preview=await f.rpc('get_player_profile_link_request',[link]);
 const result=await f.rpc('review_player_profile_link_named',[link,preview.review_token,'架空本人',null,false]);await d.exec('reset role');
 assert.deepEqual((await d.query('select to_jsonb(t) v from player_profile_private t where profile_id=$1',[id(106)])).rows[0].v,target);
 assert.equal((await d.query('select player_profile_id from club_members where id=$1',[n])).rows[0].player_profile_id,id(106));
 const official= (await d.query('select our_player1_profile_id,our_score,opponent_score,youtube_url from official_matches where id=$1',[id(722)])).rows[0];
 assert.deepEqual(official,{our_player1_profile_id:id(106),our_score:6,opponent_score:4,youtube_url:'https://example.test/synthetic'});
 const officialAudit=(await d.query("select before_row,after_row from profile_link_private.merge_changes where merge_id=$1 and source_table='official_matches' and row_id=$2",[result.merge_id,id(722)])).rows[0];
 assert.equal(officialAudit.before_row.our_player1_profile_id,id(311));assert.equal(officialAudit.after_row.our_player1_profile_id,id(106));

 assert.equal((await d.query("select count(*)::int n from profile_link_private.merge_changes where merge_id=$1 and source_table='club_members'",[result.merge_id])).rows[0].n,1);
 let restore=read('supabase/maintenance/group-member-public-choice/02_restore_compat_candidate.sql');
 restore=restore.replace(/^begin;\s*$/im,'').replace(/^rollback;\s*$/im,'').replace('-- 復旧対象挿入位置',`insert into reviewed_merge_restore values ('${result.merge_id}');`);
 await d.exec(restore);
 assert.equal((await d.query('select player_profile_id from club_members where id=$1',[n])).rows[0].player_profile_id,id(311));
 assert((await d.query('select restored_at from player_profile_merges where id=$1',[result.merge_id])).rows[0].restored_at);
 assert.deepEqual((await d.query('select our_player1_profile_id,our_score,opponent_score,youtube_url from official_matches where id=$1',[id(722)])).rows[0],{our_player1_profile_id:id(311),our_score:6,opponent_score:4,youtube_url:'https://example.test/synthetic'});

 assert.deepEqual((await d.query('select to_jsonb(t) v from player_profile_private t where profile_id=$1',[id(106)])).rows[0].v,target);
 await d.exec('create table synthetic_extra_fk(id uuid references player_profiles(id))');await d.exec('SAVEPOINT unknown_fk');await assert.rejects(()=>d.exec('select profile_link_private.check_reference_schema()'),/未確認の外部キー/);await d.exec('ROLLBACK TO SAVEPOINT unknown_fk');
 })}finally{await d.close()}
});
