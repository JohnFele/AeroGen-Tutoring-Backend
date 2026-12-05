import assert from 'node:assert/strict';

// Native Postgres verification: pass a disposable seeded test pool, never a live project pool.
// The lightweight SQL suite uses one PGlite connection and cannot reproduce concurrent snapshots.
export async function assertExamReminderConcurrency(pool,owner){
 const identity=(await pool.query('select email from auth.users where id=$1',[owner])).rows[0];
 assert.match(identity?.email||'',/^test-\d+@example\.test$/,'Concurrent reminder checks require the seeded disposable fixture identity.');
 for(let round=0;round<12;round++){
  await pool.query('delete from private.exam_reminder_days where owner=$1',[owner]);
  await pool.query("delete from public.notifications where user_id=$1 and data->>'event'='exam_reminder'",[owner]);
  const attempts=await Promise.all(Array.from({length:6},()=>pool.query('select private.process_exam_reminders(100) result')));
  assert.equal(attempts.reduce((total,result)=>total+result.rows[0].result.notifications,0),1,`One digest across overlapping worker snapshots, round ${round+1}`);
  assert.equal((await pool.query("select count(*)::int n from public.notifications where user_id=$1 and data->>'event'='exam_reminder'",[owner])).rows[0].n,1);
  assert.equal((await pool.query('select count(*)::int n from private.exam_reminder_days where owner=$1',[owner])).rows[0].n,1);
 }
 return {rounds:12,workersPerRound:6,notificationsPerRound:1};
}
