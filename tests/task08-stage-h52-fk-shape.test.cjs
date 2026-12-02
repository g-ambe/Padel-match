// Tests only the unchanged H52 shape query in ephemeral, empty PGlite.
// It is not H52 application, a reconstructed Stage catalog, or an Auth test.
const {test}=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs');
const {PGlite}=require('@electric-sql/pglite');
test('H52 exact FK comparison rejects additions, omissions, and altered actions',async()=>{
 const db=new PGlite();try{
  const sql=fs.readFileSync('supabase/maintenance/club-invitations/s3-groups/03_stage_h52_review_CANDIDATE.sql','utf8');
  const match=sql.match(/v_shape_query constant text := \$shape\$([\s\S]*?)\$shape\$/);assert(match);const query=match[1];
  await db.exec(`create table player_profiles(id uuid primary key);
create table club_members(player_profile_id uuid references player_profiles(id) on delete cascade);
create table event_participants(player_profile_id uuid references player_profiles(id));
create table event_team_matches(team_a_player1_profile_id uuid references player_profiles(id) on delete set null, team_a_player2_profile_id uuid references player_profiles(id) on delete set null, team_b_player1_profile_id uuid references player_profiles(id) on delete set null, team_b_player2_profile_id uuid references player_profiles(id) on delete set null);
create table join_requests(consent_source_player_profile_id uuid references player_profiles(id), requester_player_profile_id uuid references player_profiles(id) on delete set null);
create table player_profile_link_requests(expected_target_player_profile_id uuid references player_profiles(id), source_player_profile_id uuid references player_profiles(id));
create table player_profile_merges(source_player_profile_id uuid references player_profiles(id), target_player_profile_id uuid references player_profiles(id));
create table player_profile_private(profile_id uuid references player_profiles(id) on delete cascade);
create table profile_media_objects(profile_id uuid references player_profiles(id) on delete set null);
create table profile_media_operations(profile_id uuid references player_profiles(id) on delete set null);`);
  const changed=async()=>(await db.query(query)).rows[0].exists;
  assert.equal(await changed(),false,'matching 15 synthetic constraints');
  await db.exec('create table extra_profile_reference(id uuid references player_profiles(id))');assert.equal(await changed(),true,'unknown FK');await db.exec('drop table extra_profile_reference');
  await db.exec('alter table club_members drop constraint club_members_player_profile_id_fkey');assert.equal(await changed(),true,'missing FK');
  await db.exec('alter table club_members add constraint club_members_player_profile_id_fkey foreign key(player_profile_id) references player_profiles(id) on delete set null');assert.equal(await changed(),true,'changed delete action');
 }finally{await db.close()}
});
