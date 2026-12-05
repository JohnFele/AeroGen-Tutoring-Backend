import assert from 'node:assert/strict';
// Pass only a seeded disposable native Postgres fixture pool.
export async function assertBulkPreparationConcurrency(pool,owner,template,items){
 const identity=(await pool.query('select email from auth.users where id=$1',[owner])).rows[0];assert.match(identity?.email||'',/^test-\d+@example\.test$/);
 const ids=items.map(row=>row.planId),before=(await pool.query('select count(*)::int n from private.learning_goals where plan_id=any($1::uuid[])',[ids])).rows[0].n;
 const attempts=await Promise.all(Array.from({length:8},async(_,index)=>{
  const c=await pool.connect();try{await c.query('begin');await c.query("select set_config('request.jwt.claim.sub',$1,true),set_config('request.jwt.claims','{\"role\":\"authenticated\",\"aal\":\"aal2\"}',true)",[owner]);await c.query('set local role authenticated');
   const rows=index%2?[...items].reverse():items;const result=(await c.query('select public.apply_my_bulk_templates($1,$2,$3) value',[template.id,template.version,JSON.stringify(rows)])).rows[0].value;await c.query('commit');return result;
  }catch(error){await c.query('rollback');throw error}finally{c.release()}
 }));
 assert.equal(attempts.flatMap(row=>row.items).filter(row=>row.status==='failed').length,0,'Overlapping reversed-order batches must not deadlock or lose authorisation.');
 assert.equal(attempts.flatMap(row=>row.items).filter(row=>row.status==='proposed').length,items.length);
 assert.equal((await pool.query('select count(*)::int n from private.learning_goals where plan_id=any($1::uuid[])',[ids])).rows[0].n,before+items.length);
 for(const planId of ids)assert.equal(new Set(attempts.flatMap(row=>row.items).filter(row=>row.planId===planId).map(row=>row.receipt.goalId)).size,1);
 return{workers:8,plans:items.length,newGoals:items.length,deadlocks:0};
}
