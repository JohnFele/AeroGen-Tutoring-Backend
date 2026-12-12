import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {assertFeaturedEditorial} from './featuredEditorialChecks.mjs';
import {id,as} from './learningDatabase.mjs';
export async function assertFeaturedConsideration(db,t){
 await assertFeaturedEditorial(db,{test:async(_,run)=>run()});await db.exec('reset role');
 await db.exec("create function private.billing_account() returns uuid language plpgsql stable set search_path='' as $$begin if auth.uid() is null or not exists(select 1 from public.profiles where id=auth.uid() and role in('student','tutor')) then raise exception 'Own account required.' using errcode='42501';end if;return auth.uid();end$$;create function private.assert_platform_available() returns void language plpgsql as $$begin end$$;");
 await db.exec('create table public.notifications(id uuid primary key default gen_random_uuid(),user_id uuid,kind text,title text,body text,data jsonb)');
 await db.exec(await readFile(new URL('../../supabase/migrations/20261212082719_tutor_featured_consideration.sql',import.meta.url),'utf8'));
 await db.query('insert into public.tutor_subjects(tutor_id,subject_id) values($1,1)',[id(20)]);await db.query("insert into private.fixture_slots values($1,now()+interval '1 day')",[id(20)]);
 await db.query("insert into private.tutor_course_progress(owner,item_id,content_version,lesson_id,source) select $1,item_id,content_version,lesson_id,source from private.tutor_course_progress where owner=$2",[id(20),id(3)]);
 const value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const status=()=>value('select public.my_featured_status() value');
 const save=(request,version,data)=>value('select public.save_my_featured_request($1,$2,$3) value',[request,version,data]);
 const motivation={reason:'curriculum_support',motivation:'I offer a reviewed curriculum demonstration and useful local availability.'};let selection,request=crypto.randomUUID();
 const decide=(action,data,award=selection)=>value('select public.admin_featured_decision($1,$2,$3,$4,$5) value',[id(20),action,data,award.id,award.version]);
 await t.test('Tutors see only readiness and safe outcomes; staff endpoints and raw tables stay private',async()=>{
  await as(db,id(20));const own=await status();assert.equal(own.canSubmit,true);assert.equal(own.ownerId,id(20));assert.equal(own.latestDecision,null);assert.equal('notes' in own,false);
  await assert.rejects(value('select public.admin_featured_review($1,null) value',[id(20)]),/MFA/);await assert.rejects(db.query('select * from private.featured_consideration_requests'),/permission denied/);
  await as(db,id(5));await assert.rejects(status(),/Own account/);await as(db,null,'anon');await assert.rejects(status(),/permission denied/);await as(db,id(20));
 });
 await t.test('One request reaches the actual staff queue; exact retries do not create duplicates',async()=>{
  let saved=await save(request,null,motivation);assert.equal(saved.request.pending,true);assert.equal(saved.pendingReview,true);assert.equal(saved.canSubmit,false);assert.equal(saved.selection.state,'nominated');
  saved=await save(request,null,motivation);assert.equal(saved.request.version,1);await assert.rejects(save(crypto.randomUUID(),null,motivation),/open request/);
  await as(db,id(5));const queue=await value("select public.admin_featured_queue('nominated','queue-20@',1) value");assert.equal(queue.total,1);const review=await value('select public.admin_featured_review($1,null) value',[id(20)]);assert.equal(review.considerationRequest.motivation,motivation.motivation);selection=review.selections[0];
 });
 await t.test('Other tutors cannot edit an owner request; pending edits retain the nomination',async()=>{
  await as(db,id(21));await assert.rejects(save(request,1,motivation),/unavailable/);await as(db,id(20));
  const updated=await save(request,1,{...motivation,motivation:'Updated evidence explaining the same curriculum demonstration and hours.'});assert.equal(updated.request.version,2);assert.equal((await save(request,1,{...motivation,motivation:'Updated evidence explaining the same curriculum demonstration and hours.'})).request.version,2);
  await assert.rejects(save(request,1,{...motivation,motivation:'Another update from a stale device that must not overwrite saved evidence.'}),/changed/);
  await as(db,id(5));await assert.rejects(decide('decline',{notes:'Earlier request context was replaced and needs another look.'}),/changed/);selection=(await value('select public.admin_featured_review($1,null) value',[id(20)])).selections[0];
 });
 await t.test('Private staff rationale never reaches the tutor; a decision starts an exact 30-day cooldown',async()=>{
  await as(db,id(5));await decide('decline',{notes:'PRIVATE reviewer rationale and confidential verification reference.',feedbackCode:'profile_evidence'});
  await as(db,id(20));const own=await status();assert.equal(own.latestDecision.state,'declined');assert.equal(own.latestDecision.feedbackCode,'profile_evidence');assert.equal(own.request.pending,false);assert.equal(own.reconsideration,true);assert.equal(own.canSubmit,false);assert.ok(!JSON.stringify(own).includes('PRIVATE'));assert.ok(!JSON.stringify(own).includes('reviewer_id'));
  assert.equal(Date.parse(own.cooldownEndsAt)-Date.parse(own.latestDecision.decidedAt),30*864e5);await assert.rejects(save(crypto.randomUUID(),null,motivation),/30 days/);await assert.rejects(save(request,2,{...motivation,motivation:'An edit after the decision must not silently reopen the reviewed request.'}),/already been reviewed/);
 });
 await t.test('Reconsideration becomes available at the cooldown boundary and requires another reviewer',async()=>{
  await db.exec('reset role');await db.query("update private.featured_history h set created_at=now()-interval '720 hours' from private.featured_selections s where h.selection_id=s.id and s.tutor_id=$1 and h.actor_id is not null and h.actor_id<>$1",[id(20)]);await as(db,id(20));assert.equal((await status()).canSubmit,true);
  request=crypto.randomUUID();const sent=await save(request,null,motivation);assert.equal(sent.request.reconsideration,true);await as(db,id(5));selection=(await value('select public.admin_featured_review($1,null) value',[id(20)])).selections[0];
  await assert.rejects(decide('decline',{notes:'A reconsideration must be reviewed independently.',feedbackCode:'selection_capacity'}),/independent reviewer/);
  await as(db,id(6));await decide('approve',{notes:'Independently reviewed the new evidence and current readiness.',feedbackCode:'selected',conflictFree:true,evidence:{reference:'INDEPENDENT-RECONSIDERATION-42'},endsAt:new Date(Date.now()+864e5).toISOString()});
  await as(db,id(20));const own=await status();assert.equal(own.selection.visible,true);assert.equal(own.latestDecision.state,'active');assert.equal(own.selection.reason,'curriculum_support');assert.equal(own.canSubmit,false);assert.ok(!JSON.stringify(own).includes('INDEPENDENT-RECONSIDERATION'));
 });
 await t.test('Only final third-party outcomes notify the owner; a renewal sends no intermediate revocation notice',async()=>{
  await db.exec('reset role');let notices=(await db.query('select * from public.notifications where user_id=$1',[id(20)])).rows;assert.equal(notices.length,2);assert.ok(!JSON.stringify(notices).includes('PRIVATE'));
  await as(db,id(6));const current=(await value('select public.admin_featured_review($1,null) value',[id(20)])).selections[0];await value('select public.admin_renew_featured_selection($1,$2,$3,$4) value',[id(20),current.id,current.version,{notes:'Freshly reviewed current evidence for a new editorial term.',reason:'local_availability',conflictFree:true,evidence:{reference:'RENEWAL-REVIEW-42'},endsAt:new Date(Date.now()+864e5).toISOString()}]);
  await db.exec('reset role');notices=(await db.query('select * from public.notifications where user_id=$1',[id(20)])).rows;assert.equal(notices.length,3);assert.equal(new Set(notices.map(n=>n.data.featuredEvent)).size,3);
  await as(db,id(20));assert.equal((await status()).selection.visible,true);
 });
 await t.test('A staff nomination can accept tutor context without a duplicate nomination',async()=>{
  await db.exec('reset role');await db.query('insert into public.tutor_subjects(tutor_id,subject_id) values($1,1)',[id(21)]);await db.query("insert into private.fixture_slots values($1,now()+interval '1 day')",[id(21)]);await db.query('insert into private.tutor_course_progress select $1,item_id,content_version,lesson_id,source from private.tutor_course_progress where owner=$2',[id(21),id(3)]);await as(db,id(5));await value('select public.admin_featured_selection($1,$2,$3) value',[id(21),'nominate',{reason:'local_availability',notes:'Staff nominated a new tutor before their own request arrived.'}]);
  await as(db,id(21));assert.equal((await status()).canAttach,true);const own=await save(crypto.randomUUID(),null,motivation);assert.equal(own.request.pending,true);assert.equal(own.selection.reason,'local_availability');
 });
}
