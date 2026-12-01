const {test}=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),crypto=require('node:crypto');
const read=p=>fs.readFileSync(p,'utf8');
const sha=s=>crypto.createHash('sha256').update(s).digest('hex');
const body=s=>s.split(/(?<=\n)/).filter(line=>!['begin;','commit;',"notify pgrst,'reload schema';"].includes(line.trim().toLowerCase())).join('');
test('S2 and S3 candidates retain exact source statements and pinned digests',()=>{
 const targets=[['supabase/maintenance/club-invitations/s2-profile/01_profile_media_CANDIDATE.sql',['0048_private_profile_media.sql','0049_profile_avatar_position.sql','0050_private_profile_home_court.sql','0051_shared_home_facility.sql','20261125010859_home_court_master_only.sql']],['supabase/maintenance/club-invitations/s3-groups/01_public_choice_CANDIDATE.sql',['20261125032915_group_member_public_choice.sql']]];
 const runner=read('supabase/maintenance/event-fixed-pairs/s1_isolated_rehearsal.py');
 for(const [path,names] of targets){const candidate=read(path);assert(runner.includes(sha(candidate)),`unpinned: ${path}`);let last=-1;for(const name of names){const source=read('supabase/migrations/'+name);assert(candidate.includes(sha(source)),`source digest missing: ${name}`);const pos=candidate.indexOf(body(source));assert(pos>last,`source content/order mismatch: ${name}`);last=pos;}assert(candidate.includes('existing column ACL changed'));}
});
