import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {as,id} from './learningDatabase.mjs';

export async function assertFeaturedSelection(db,t){
 const value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const action=(operation,data={},selection=null,version=null)=>value('select public.admin_featured_selection($1,$2,$3,$4,$5) value',[id(3),operation,data,selection,version]);
 const rationale='Reviewed the tutor profile and applicable evidence.';
 const nominate=()=>action('nominate',{reason:'curriculum_support',notes:rationale});
 let selection;
 {
  await db.exec(await readFile(new URL('../fixtures/featured-base.sql',import.meta.url),'utf8'));
  await db.exec(await readFile(new URL('../../supabase/migrations/20261212073116_audited_featured_selection.sql',import.meta.url),'utf8'));
  await db.exec(`insert into public.profiles(id,role,email) values('${id(3)}','tutor','tutor@example.invalid'),('${id(5)}','admin','first@example.invalid'),('${id(6)}','superUser','second@example.invalid');insert into public.tutor_profiles(user_id) values('${id(3)}');insert into public.subjects values(1,true);insert into public.tutor_subjects(tutor_id,subject_id) values('${id(3)}',1);insert into private.fixture_slots values('${id(3)}',now()+interval '1 day');insert into private.tutor_library_items(id,kind,lessons) values('platform-practice','course','[{"id":"practice"}]'),('goal-setting-lab','course','[{"id":"goals"}]');`);
  await t.test('Only staff with MFA can read private review evidence',async()=>{
   await as(db,id(3));await assert.rejects(action('read'),/MFA/);await as(db,id(5));
   await db.query("select set_config('request.jwt.claims','{\"role\":\"authenticated\",\"aal\":\"aal1\"}',false)");await assert.rejects(action('read'),/MFA/);await as(db,id(5));
  });
  await t.test('Raw flag writes and private-table writes do not award Featured',async()=>{
   await assert.rejects(db.query('update public.tutor_profiles set is_featured=true where user_id=$1',[id(3)]),/audited/);
   await assert.rejects(db.query('insert into private.featured_selections(tutor_id) values($1)',[id(3)]),/permission denied/);
   assert.equal(await value('select private.featured_active($1) value',[id(3)]),false);
  });
  await t.test('Duplicate nominations and undeclared conflicts fail',async()=>{
   selection=(await nominate()).selections[0];await assert.rejects(nominate(),/open nomination/);
   await assert.rejects(action('approve',{notes:rationale},selection.id,1),/conflict-free/);
   await as(db,id(6));await assert.rejects(action('approve',{notes:rationale,conflictFree:true},selection.id,1),/eligibility/);
  });
  await t.test('Own and same-email account reviews cannot pass an independence declaration',async()=>{
   await db.exec('reset role');await db.query("update public.profiles set role='admin' where id=$1",[id(3)]);await as(db,id(3));await assert.rejects(nominate(),/independent/);
   await db.exec('reset role');await db.query("update public.profiles set role='tutor' where id=$1",[id(3)]);await db.query("update public.profiles set email='tutor@example.invalid' where id=$1",[id(6)]);await as(db,id(6));await assert.rejects(nominate(),/independent/);
   await db.exec('reset role');await db.query("update public.profiles set email='second@example.invalid' where id=$1",[id(6)]);await as(db,id(6));
  });
  await t.test('Imported completion and old content versions cannot qualify',async()=>{
   await db.exec('reset role');await db.query("insert into private.tutor_course_progress select $1,i.id,i.content_version,l->>'id','browser_import' from private.tutor_library_items i cross join lateral jsonb_array_elements(i.lessons) l",[id(3)]);await as(db,id(6));
   assert.equal((await action('read')).eligibility.checks.training,false);
   await db.exec("reset role;update private.tutor_course_progress set source='quiz';update private.tutor_library_items set content_version=2 where id='platform-practice';");await as(db,id(6));assert.equal((await action('read')).eligibility.checks.training,false);
   await db.exec("reset role;update private.tutor_course_progress set content_version=2 where item_id='platform-practice'");await as(db,id(6));assert.equal((await action('read')).eligibility.eligible,true);
  });
  const approve=endsAt=>action('approve',{notes:rationale,conflictFree:true,evidence:{reference:'Reviewed subject demonstration REF-42'},endsAt},selection.id,1);
  await t.test('Maximum duration, stale version and public projection are enforced',async()=>{
   await assert.rejects(approve(new Date(Date.now()+31*864e5).toISOString()),/30 days/);
   await assert.rejects(action('approve',{notes:rationale},selection.id,0),/changed/);
   selection=(await approve(new Date(Date.now()+29*864e5).toISOString())).selections[0];
   await as(db,null,'anon');assert.equal(await value('select is_featured value from public.tutor_directory'),true);await assert.rejects(value('select private.featured_eligibility($1) value',[id(3)]),/permission denied/);
  });
  await t.test('Paid membership is irrelevant; no reviews are required; availability and identity changes affect reads',async()=>{
   // The fixture has no memberships or reviews: eligibility and the active award still hold.
   await db.exec('reset role');await db.query('delete from private.fixture_slots where tutor_id=$1',[id(3)]);await as(db,null,'anon');assert.equal(await value('select is_featured value from public.tutor_directory'),false);
   await db.exec('reset role');await db.query("insert into private.fixture_slots values($1,now()+interval '1 day')",[id(3)]);await db.query('update public.profiles set identity_correction_required=true where id=$1',[id(3)]);await as(db,null,'anon');assert.equal(await value('select is_featured value from public.tutor_directory'),false);
   await db.exec('reset role');await db.query('update public.profiles set identity_correction_required=false where id=$1',[id(3)]);
  });
  await t.test('Confirmed safety restrictions suspend with a reference; clearing does not silently reinstate',async()=>{
   await as(db,id(5));await assert.rejects(action('restrict',{notes:rationale}),/reference/);
   await action('restrict',{notes:rationale,decisionReference:'CASE-42-confirmed',conflictFree:true});assert.equal(await value('select private.featured_active($1) value',[id(3)]),false);
   const cleared=await action('clear_restriction',{notes:rationale,decisionReference:'CASE-42-reviewed',conflictFree:true});assert.equal(cleared.selections[0].state,'suspended');
   await action('revoke',{notes:rationale},selection.id,3);
   selection=(await nominate()).selections[0];await as(db,id(6));selection=(await approve(new Date(Date.now()+864e5).toISOString())).selections[0];
  });
  await t.test('Expiry is exclusive at the boundary and worker runs are idempotent',async()=>{
   await db.exec('reset role');await db.query("update private.featured_selections set starts_at=now()-interval '1 day',ends_at=now() where id=$1",[selection.id]);await as(db,null,'anon');assert.equal(await value('select is_featured value from public.tutor_directory'),false);
   await as(db,id(5));await assert.rejects(value('select public.process_featured_selections(100) value'),/permission denied/);
   await as(db,null,'service_role');assert.equal((await value('select public.process_featured_selections(100) value')).processed,1);assert.equal((await value('select public.process_featured_selections(100) value')).processed,0);
   await as(db,id(5));const result=await action('read');assert.equal(result.selections[0].state,'expired');assert.ok(result.history.some(h=>h.action==='revoked'));assert.ok(result.history.some(h=>h.action==='expired'));
  });
  await t.test('A new required content version removes visibility immediately and the worker records suspension',async()=>{
   selection=(await nominate()).selections[0];await as(db,id(6));selection=(await approve(new Date(Date.now()+864e5).toISOString())).selections[0];
   await db.exec("reset role;update private.tutor_library_items set content_version=content_version+1 where id='safeguarding-practice'");await as(db,null,'anon');assert.equal(await value('select is_featured value from public.tutor_directory'),false);
   await as(db,null,'service_role');assert.equal((await value('select public.process_featured_selections(100) value')).processed,1);assert.equal((await value('select public.process_featured_selections(100) value')).processed,0);
   await as(db,id(5));assert.equal((await action('read')).selections[0].state,'suspended');
   await action('revoke',{notes:rationale},selection.id,3);
   await db.exec("reset role;update private.tutor_course_progress p set content_version=i.content_version from private.tutor_library_items i where i.id=p.item_id");await as(db,id(5));
  });
 }
}
