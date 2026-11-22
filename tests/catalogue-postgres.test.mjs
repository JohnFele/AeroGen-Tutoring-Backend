import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { PGlite } from '@electric-sql/pglite';

// A disposable in-process Postgres instance. Auth/notifications and the legacy
// ledger are minimal fixtures; the actual new migration is executed unmodified.
test('catalogue governance and immutable contracts in isolated Postgres', async t => {
 const db = new PGlite();
 try {
  await db.exec(await readFile(new URL('./fixtures/catalogue-base.sql',import.meta.url),'utf8'));
  await db.exec(await readFile(new URL('../supabase/migrations/20261121190421_membership_catalogue_governance.sql',import.meta.url),'utf8'));
  await db.exec(await readFile(new URL('../supabase/migrations/20261121205047_approved_membership_preview.sql',import.meta.url),'utf8'));
  const ids=Array.from({length:6},(_,i)=>'a7100000-0000-4000-8000-'+String(i+1).padStart(12,'0'));
  for(const [i,id] of ids.entries()) await db.query("insert into public.profiles values($1,'Test',$2,$3)",[id,String(i+1),i===5?'student':'admin']);
  const as=async(id,aal='aal2')=>{await db.query("select set_config('request.jwt.claim.sub',$1,false),set_config('request.jwt.claims',$2,false)",[id,JSON.stringify({aal})]);};
  const val=async(sql,args=[])=> (await db.query(sql,args)).rows[0].value;
  const active=await val("select public.public_membership_catalogue() value");
  const base=await val("select payload value from private.membership_catalogues where status='published'");
  const draft=async(count=2)=>{await as(ids[0]);return val("select public.save_membership_catalogue(null,null,$1) value",[{...base,name:'Test release',reason:'Test precise reviewed commercial terms',requiredApprovals:count,packages:base.packages.map(p=>p.key==='learning'?{...p,priceCents:180000,name:'Learning revised'}:p)}]);};
  const review=async(c,action='approve')=>val("select public.review_membership_catalogue($1,$2,$3,'Reviewed exact package terms') value",[c.id,c.revision,action]);
  let c;
  await t.test('public preview uses the frozen commercial approval, not a private mutable draft', async () => {
   const before = await val('select public.public_membership_catalogue() value');
   assert.equal(before.model, 'legacy');
   assert.equal(before.approvedBaseline.packages.length, 6);
   assert.equal(before.approvedBaseline.packages.find(p => p.key === 'student-pro').priceCents, 7900);
   const original = await val("select payload value from private.membership_catalogues where payload->>'model'='software' order by version limit 1");
   await db.query("update private.membership_catalogues set payload=jsonb_set(payload,'{packages,1,priceCents}','9900') where payload->>'model'='software'");
   const after = await val('select public.public_membership_catalogue() value');
   assert.deepEqual(after, before);
   assert.equal(Object.hasOwn(after.approvedBaseline, 'proposer'), false);
   await db.query("update private.membership_catalogues set payload=$1 where payload->>'model'='software'", [original]);
   assert.ok(after.approvedBaseline.packages.every(p => Object.keys(p).every(k => ['key','audience','tier','name','priceCents','commissionBps'].includes(k))));
   await db.exec('set role anon');
   assert.deepEqual(await val('select public.public_membership_catalogue() value'), before);
   await assert.rejects(db.query('select * from private.membership_catalogue_audit'), /permission denied/);
   await db.exec('reset role');
  });
  await t.test('retried draft creation reuses the result and rejects a reused key with different content',async()=>{
   await as(ids[0]);const key='a7200000-0000-4000-8000-000000000001';
   const first=await val("select public.save_membership_catalogue(null,null,$1,$2) value",[base,key]);
   const again=await val("select public.save_membership_catalogue(null,null,$1,$2) value",[base,key]);
   assert.equal(again.id,first.id);
   await assert.rejects(val("select public.save_membership_catalogue(null,null,$1,$2) value",[{...base,name:'Different payload'},key]),/request key/);
  });
  await t.test('unapproved changes are private and one approver cannot publish',async()=>{
   c=await draft();await review(c,'submit');
   assert.equal((await val("select public.public_membership_catalogue() value")).version,active.version);
   await assert.rejects(review(c),/proposer cannot/);
   await as(ids[1]);await review(c);
   assert.equal((await val("select public.public_membership_catalogue() value")).version,active.version);
   await review(c);
   assert.equal(await val("select count(*)::int value from private.membership_catalogue_votes where catalogue_id=$1",[c.id]),1);
   assert.equal(await val("select count(*)::int value from private.membership_catalogue_audit where catalogue_id=$1 and action='approve'",[c.id]),1);
  });
  await t.test('the second independent approval publishes atomically and preserves existing paid contracts',async()=>{
   await db.query("insert into private.memberships(owner,plan_id,period_start,period_end) values($1,'learning',now(),now()+interval '30 days')",[ids[5]]);
   await as(ids[2]);const result=await review(c);assert.equal(result.status,'published');
   const live=await val("select public.public_membership_catalogue() value");assert.equal(live.version,c.version);
   assert.equal(live.plans.find(p=>p.package_key==='learning').price_cents,180000);
   assert.equal(await val("select price_cents value from private.billing_plans where id='learning'"),179900);
   await as(ids[5]);const billing=await val("select public.my_account_billing() value");
   assert.equal(billing.membership.plan_id,'learning');
   assert.equal(billing.plans.find(p=>p.id==='learning').offered,false);
   assert.equal(billing.plans.filter(p=>p.offered).length,3);
  });
  await t.test('editing a pending revision invalidates approvals and stale review requests',async()=>{
   c=await draft();await review(c,'submit');await as(ids[1]);await review(c);
   await as(ids[0]);const revised=await val("select public.save_membership_catalogue($1,$2,$3) value",[c.id,c.revision,{...c.payload,reason:'Corrected release after an independent review'}]);
   assert.equal(revised.status,'draft');assert.equal(revised.revision,c.revision+1);assert.equal(revised.votes.length,0);
   await as(ids[2]);await assert.rejects(review(c),/changed/);
   c=revised;
  });
  await t.test('three reviewers means three different accounts beyond the proposer',async()=>{
   c=await draft(3);await review(c,'submit');
   for(const actor of [ids[1],ids[2]]){await as(actor);assert.equal((await review(c)).status,'pending');}
   await as(ids[3]);assert.equal((await review(c)).status,'published');
  });
  await t.test('a competing stale release must be rebased rather than overwrite a newer live release',async()=>{
   const a=await draft(),b=await draft();await review(a,'submit');await review(b,'submit');
   await as(ids[1]);await review(a);await as(ids[2]);await review(a);
   await as(ids[3]);await assert.rejects(review(b),/Another release was published/);
  });
  await t.test('removed staff votes no longer count',async()=>{
   c=await draft();await review(c,'submit');await as(ids[1]);await review(c);
   await db.query("update public.profiles set role='student' where id=$1",[ids[1]]);
   await as(ids[2]);assert.equal((await review(c)).status,'pending');
   await as(ids[3]);assert.equal((await review(c)).status,'published');
   await db.query("update public.profiles set role='admin' where id=$1",[ids[1]]);
  });
  await t.test('software baseline is editable but cannot publish unavailable paid functionality',async()=>{
   await as(ids[0]);const software=await val("select payload value from private.membership_catalogues where payload->>'model'='software' limit 1");
   c=await val("select public.save_membership_catalogue(null,null,$1) value",[software]);await review(c,'submit');
   await as(ids[1]);await assert.rejects(review(c),/staged/);
   assert.equal((await review(c,'reject')).status,'rejected');
  });
  await t.test('SQL validates direct RPC payloads and protects immutable prices',async()=>{
   await as(ids[0]);
   for(const bad of [{...base,requiredApprovals:1},{...base,requiredApprovals:'2'},{...base,packages:[]},{...base,packages:[...base.packages,base.packages[0]]}]){
    await assert.rejects(val("select public.save_membership_catalogue(null,null,$1) value",[bad]));
   }
   await assert.rejects(db.exec("update private.billing_plans set price_cents=1 where id='learning'"),/immutable/);
  });
  await t.test('students, anonymous callers and unverified admins cannot write or read drafts',async()=>{
   await as(ids[5]);await assert.rejects(val("select public.admin_membership_catalogues(1) value"),/administrator/);
   await as(ids[0],'aal1');await assert.rejects(val("select public.save_membership_catalogue(null,null,$1) value",[base]),/administrator/);
   await db.exec('set role anon');
   assert.ok(await val("select public.public_membership_catalogue() value"));
   await assert.rejects(val("select public.admin_membership_catalogues(1) value"),/permission denied/);
   await assert.rejects(db.exec('select * from private.membership_catalogues'),/permission denied/);
   await db.exec('reset role');
  });
 } finally { await db.close(); }
});
