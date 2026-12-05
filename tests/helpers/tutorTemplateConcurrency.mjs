import assert from 'node:assert/strict';
// Requires a disposable seeded native Postgres pool; never pass a live project pool.
export async function assertTutorTemplateConcurrency(pool,owner,body){
 const identity=(await pool.query('select email from auth.users where id=$1',[owner])).rows[0];
 assert.match(identity?.email||'',/^test-\d+@example\.test$/,'Template concurrency checks require the disposable fixture identity.');
 const call=async(action='create',item=null,data=body)=>{
  const c=await pool.connect();
  try{await c.query('begin');await c.query("select set_config('request.jwt.claim.sub',$1,true),set_config('request.jwt.claims','{\"role\":\"authenticated\",\"aal\":\"aal2\"}',true)",[owner]);await c.query('set local role authenticated');
   const result=(await c.query('select public.change_my_tutor_template($1,$2,$3,$4,$5) value',[action,item?.id||null,item?.version||null,crypto.randomUUID(),JSON.stringify(data)])).rows[0].value;await c.query('commit');return{result};
  }catch(error){await c.query('rollback');return{error};}finally{c.release();}
 };
 await pool.query('delete from private.tutor_templates where owner=$1',[owner]);
 await pool.query("update private.memberships set plan_id=(select id from private.billing_plans where audience='tutor' and tier='pro' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)) where owner=$1",[owner]);
 let item;for(let n=0;n<9;n++){const outcome=await call();assert.ifError(outcome.error);item=outcome.result.item;}
 const attempts=await Promise.all(Array.from({length:8},(_,n)=>n%2?call('duplicate',item,{name:'Concurrent clone',privacyReviewed:true}):call()));
 assert.equal(attempts.filter(row=>row.result).length,1,'One remaining slot can be filled only once.');
 assert.equal(attempts.filter(row=>row.error&&/capacity|limit|slots/i.test(row.error.message)).length,7);
 assert.equal((await pool.query('select count(*)::int n from private.tutor_templates where owner=$1',[owner])).rows[0].n,10);
 return{workers:8,lastSlotsAvailable:1,saved:1};
}
