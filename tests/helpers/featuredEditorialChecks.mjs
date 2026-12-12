import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {assertFeaturedSelection} from './featuredSelectionChecks.mjs';
import {id,as} from './learningDatabase.mjs';
export async function assertFeaturedEditorial(db,t){
 await assertFeaturedSelection(db,{test:async(_,run)=>run()});await db.exec('reset role');
 await db.exec("alter table public.profiles add column first_name text default 'Review',add column last_name text default 'Fixture',add column demo_dataset text;alter table public.subjects add column name text default 'Mathematics'");
 await db.exec(await readFile(new URL('../../supabase/migrations/20261212075857_featured_editorial_workflow.sql',import.meta.url),'utf8'));
 const value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const queue=(state='all',query='',page=1)=>value('select public.admin_featured_queue($1,$2,$3) value',[state,query,page]);
 const read=before=>value('select public.admin_featured_review($1,$2) value',[id(3),before||null]);
 const action=(name,data={},selection=null,version=null)=>value('select public.admin_featured_selection($1,$2,$3,$4,$5) value',[id(3),name,data,selection,version]);
 const notes='Reviewed the new demonstration and current training evidence.';
 const decision={notes,conflictFree:true,reason:'curriculum_support',evidence:{reference:'NEW-REVIEW-REFERENCE-42'},endsAt:new Date(Date.now()+20*864e5).toISOString()};
 const renew=(selection,data=decision)=>value('select public.admin_renew_featured_selection($1,$2,$3,$4) value',[id(3),selection.id,selection.version,data]);let selected;
 await t.test('Queues, reviewer evidence and history require staff MFA',async()=>{
  await as(db,id(3));await assert.rejects(queue(),/MFA/);await assert.rejects(read(),/MFA/);
  await as(db,null,'anon');await assert.rejects(queue(),/permission denied/);await as(db,id(5));
  await db.query("select set_config('request.jwt.claims','{\"aal\":\"aal1\",\"role\":\"authenticated\"}',false)");await assert.rejects(queue(),/MFA/);await as(db,id(5));
 });
 await t.test('Nominated and active queues reflect real transitions without exposing private notes',async()=>{
  selected=(await action('nominate',{notes,reason:'curriculum_support'})).selections[0];let q=await queue('nominated');assert.equal(q.total,1);assert.equal('notes' in q.items[0],false);
  await action('approve',decision,selected.id,1);q=await queue('active');assert.equal(q.total,1);assert.equal(q.items[0].publicVisible,true);assert.equal((await queue('nominated')).total,0);
  selected=(await read()).selections[0];assert.ok((await read()).actors[id(5)]);assert.equal((await read()).tutor.subjects[0],'Mathematics');
 });
 await t.test('Failed renewals roll back the previous selection and create no extra nomination',async()=>{
  for(const invalid of [{...decision,conflictFree:false},{...decision,evidence:{}},{...decision,endsAt:new Date(Date.now()+31*864e5).toISOString()}])await assert.rejects(renew(selected,invalid));
  const state=await read();assert.equal(state.selections[0].id,selected.id);assert.equal(state.selections[0].version,selected.version);assert.equal(state.publicVisible,true);assert.equal((await queue('nominated')).total,0);
 });
 await t.test('Renewal is a new reviewed award, with a link and immutable prior history',async()=>{
  const before=selected;const result=await renew(selected);selected=result.selections[0];assert.notEqual(selected.id,before.id);assert.equal(selected.renewed_from,before.id);assert.equal(selected.reason,'curriculum_support');assert.equal(selected.evidence.reference,decision.evidence.reference);assert.equal(result.selections.find(s=>s.id===before.id).state,'revoked');
  await assert.rejects(renew(before),/changed|latest/);assert.equal(result.publicVisible,true);
 });
 await t.test('Expiring, expired and suspended queues are accurate even before the worker',async()=>{
  await db.exec('reset role');await db.query("update private.featured_selections set ends_at=now()+interval '2 days' where id=$1",[selected.id]);await as(db,id(5));assert.equal((await queue('expiring')).total,1);assert.equal((await queue('active')).total,0);
  await db.exec('reset role');await db.query("update private.featured_selections set starts_at=now()-interval '1 day',ends_at=now() where id=$1",[selected.id]);await as(db,id(5));assert.equal((await queue('expired')).total,1);
  selected=(await renew((await read()).selections[0])).selections[0];await db.exec('reset role');await db.query('update public.profiles set identity_correction_required=true where id=$1',[id(3)]);await as(db,id(5));assert.equal((await queue('suspended')).total,1);assert.equal((await queue('suspended')).items[0].publicVisible,false);
  await db.exec('reset role');await db.query('update public.profiles set identity_correction_required=false where id=$1',[id(3)]);await as(db,id(5));
 });
 await t.test('Queues are bounded, searchable and cursor history reaches earlier decisions',async()=>{
  await db.exec('reset role');
  for(let n=20;n<43;n++){await db.query("insert into public.profiles(id,role,email) values($1,'tutor',$2)",[id(n),`queue-${n}@example.invalid`]);await db.query("insert into public.tutor_profiles(user_id,public_name) values($1,$2)",[id(n),`Queue tutor ${n}`])}
  await as(db,id(5));const first=await queue('unselected'),second=await queue('unselected','',2);assert.equal(first.total,23);assert.equal(first.items.length,20);assert.equal(second.items.length,3);assert.equal(new Set([...first.items,...second.items].map(r=>r.tutorId)).size,23);assert.equal((await queue('all','queue-20@')).total,1);
  for(let n=0;n<5;n++){await action('suspend',{notes},selected.id,selected.version);selected=(await read()).selections[0];await action('revoke',{notes},selected.id,selected.version);selected=(await renew((await read()).selections[0])).selections[0]}
  const history=await read();assert.equal(history.history.length,30);assert.ok(history.nextHistoryCursor);const older=await read(history.nextHistoryCursor);assert.ok(older.history.length);assert.equal(history.history.some(h=>older.history.some(o=>o.id===h.id)),false);
  await assert.rejects(queue('invalid'));await assert.rejects(queue('all','',0));await assert.rejects(read('-1'));
 });
}
