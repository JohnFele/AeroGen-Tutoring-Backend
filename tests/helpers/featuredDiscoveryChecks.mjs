import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {assertFeaturedConsideration} from './featuredConsiderationChecks.mjs';
import {id,as} from './learningDatabase.mjs';
export async function assertFeaturedDiscovery(db,t){
 await assertFeaturedConsideration(db,{test:async(_,run)=>run()});await db.exec('reset role');
 await db.exec(`alter table public.subjects add column aliases text[] default '{}';
 create table public.tutor_booking_hours(tutor_id uuid,weekday integer,start_minute integer,end_minute integer);
 create table private.booking_day_overrides(owner uuid,day date,start_minute integer,end_minute integer);
 create table public.bookings(id uuid,tutor_id uuid,student_id uuid);
 create or replace view public.tutor_directory with(security_invoker=true) as select tp.user_id id,private.featured_active(tp.user_id) is_featured,p.role from public.tutor_profiles tp join public.profiles p on p.id=tp.user_id where tp.is_approved and tp.is_accepting_students and tp.demo_dataset is null and private.tutor_identity_is_clear(tp.user_id);`);
 await db.exec(await readFile(new URL('../../supabase/migrations/20261212090139_featured_discovery_consistency.sql',import.meta.url),'utf8'));
 const row=async()=> (await db.query('select * from public.tutor_directory where id=$1',[id(20)])).rows[0];
 const revision=async()=> (await db.query('select * from public.tutor_discovery_revisions where tutor_id=$1',[id(20)])).rows[0];
 await t.test('Anonymous discovery has a safe reviewed explanation and a bounded server freshness lease',async()=>{
  await as(db,null,'anon');const current=await row();assert.equal(current.is_featured,true);
  assert.deepEqual(Object.keys(current.featured_selection).sort(),['endsAt','reason','reviewedAt','startsAt']);
  assert.equal(current.featured_selection.reason,'local_availability');assert.equal(new Date(current.discovery_valid_until)-new Date(current.discovery_checked_at),30000);
  assert.ok(!JSON.stringify(current).includes('INDEPENDENT'));await assert.rejects(db.query('select notes from private.featured_selections'),/permission denied/);
  await assert.rejects(db.query('update public.tutor_discovery_revisions set is_featured=true'),/permission denied/);
 });
 await t.test('Safeguarding and training eligibility changes immediately revoke the public badge and emit a safe revision',async()=>{
  await db.exec('reset role');const before=await revision();
  await db.query("delete from private.tutor_course_progress where owner=$1 and item_id='platform-practice'",[id(20)]);
  let current=await row();assert.equal(current.is_featured,false);assert.equal(current.featured_selection,null);assert.equal(Number((await revision()).revision),Number(before.revision)+1);
  await db.query('insert into private.tutor_course_progress select $1,item_id,content_version,lesson_id,source from private.tutor_course_progress where owner=$2',[id(20),id(3)]);
  assert.equal((await row()).is_featured,true);
  await db.query("insert into private.featured_safety_restrictions(tutor_id,restricted,decision_reference,notes,recorded_by) values($1,true,'SAFE-42','Confidential verified safety finding',$2)",[id(20),id(5)]);
  assert.equal((await row()).featured_selection,null);assert.equal((await revision()).is_featured,false);
  assert.ok(!JSON.stringify(await revision()).includes('Confidential'));await db.query('delete from private.featured_safety_restrictions where tutor_id=$1',[id(20)]);
 });
 await t.test('Expiry is effective on read before a worker runs; no raw legacy flag becomes Featured',async()=>{
  await db.query("update private.featured_selections set starts_at=now()-interval '2 days',ends_at=now()-interval '1 day' where tutor_id=$1 and state='active'",[id(20)]);
  await as(db,id(21));assert.equal((await row()).is_featured,false);assert.equal((await row()).featured_selection,null);
 });
 await t.test('Public signals cannot reveal unpublished applicants or learner data',async()=>{
  await db.exec('reset role');await db.query("insert into public.profiles(id,role,email) values($1,'student','PRIVATE-student@example.invalid')",[id(90)]);
  await db.query('insert into private.booking_day_overrides values($1,current_date,540,600)',[id(90)]);
  await db.query("insert into public.profiles(id,role,email) values($1,'tutor','PRIVATE-applicant@example.invalid')",[id(91)]);
  await db.query('insert into public.tutor_profiles(user_id,is_approved) values($1,false)',[id(91)]);
  await as(db,null,'anon');assert.equal((await db.query('select * from public.tutor_discovery_revisions where tutor_id=any($1)',[[id(90),id(91)]])).rows.length,0);
  assert.deepEqual(Object.keys((await db.query('select * from public.tutor_discovery_revisions limit 1')).rows[0]).sort(),['is_featured','is_published','revision','tutor_id','updated_at']);
 });
}
