const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const {fixedPairDatabase}=require('./fixtures/fixed-pair-db.cjs');
test('S1 new generation and score use actual migration RPC in synthetic PostgreSQL',async()=>{
 const f=await fixedPairDatabase(true),d=f.db;
 try{
  for(const n of ['0041_atomic_round_lineups.sql','0042_round_lineup_safety.sql','0043_match_results_one_per_match.sql','20261125010835_nonfixed_round_lineup_protection.sql'])await d.exec(fs.readFileSync('supabase/migrations/'+n,'utf8'));
  let probe=fs.readFileSync('supabase/maintenance/club-invitations/s1-compat/02_real_function_probe.sql','utf8');
  // The restored Stage legacy functions are unavailable in this separate fixture.
  probe=probe.split('\n').filter(x=>!x.includes('old auto delete denied')&&!x.includes('old auto create denied')&&!x.startsWith('\\echo')).join('\n');
  await d.exec('BEGIN;');await d.exec(probe);await d.exec('ROLLBACK;');
  assert.equal((await d.query("select count(*)::int n from public.events where name='架空S1'")).rows[0].n,0);
 }finally{await d.close()}
});
