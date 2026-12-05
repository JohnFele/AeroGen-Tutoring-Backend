import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import {buildLearningDatabase,seedLearner,setPlan,as,id} from './helpers/learningDatabase.mjs';
test('Protected tutor content, quiz provenance and attachments enforce current package access',async t=>{
 const db=new PGlite(),value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const library=()=>value('select public.my_tutor_resource_library() value');
 const read=(item='marketing-kit',version=null)=>value('select public.read_tutor_library_item($1,$2) value',[item,version]);
 const objects=async operation=>{await db.query("select set_config('storage.operation',$1,false)",[operation]);return(await db.query("select name from storage.objects where bucket_id='tutor-library-assets'")).rows;};
 let asset;
 try{
  await buildLearningDatabase(db,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql']);await seedLearner(db);
  await db.exec('create function private.platform_runtime_allowed() returns boolean language sql stable as $$select true$$');
  await db.exec(await readFile(new URL('./fixtures/library-storage-base.sql',import.meta.url),'utf8'));
  await db.exec(await readFile(new URL('../supabase/migrations/20261205122419_protected_tutor_resource_delivery.sql',import.meta.url),'utf8'));
  await db.exec(await readFile(new URL('../supabase/migrations/20261205125135_backend_only_library_assets.sql',import.meta.url),'utf8'));
  await t.test('Free/Pro/Premium bodies, direct item guesses, quiz answers and backup RPCs are gated',async()=>{
   await as(db,id(3));let data=await library();assert.equal(data.ownerId,id(3));assert.equal(data.resources.find(row=>row.id==='marketing-kit').locked,true);assert.deepEqual(data.resources.find(row=>row.id==='marketing-kit').sections,[]);assert.equal(data.courses.find(row=>row.id==='effective-lessons').lessons.length,0);await assert.rejects(read());await assert.rejects(value('select public.my_tutor_resource_library_before_delivery() value'));
   assert.ok((await read('safeguarding-basics')).item.sections.length);await setPlan(db,id(3),'pro');await as(db,id(3));assert.ok((await read('assessment-pack')).item.sections.length);await assert.rejects(read());
   await setPlan(db,id(3),'premium');await as(db,id(3));data=await library();assert.ok((await read()).item.sections.length);assert.equal(data.courses[0].lessons.some(lesson=>Object.hasOwn(lesson,'answer')||Object.hasOwn(lesson,'explanation')),false);await assert.rejects(read('marketing-kit',999));
  });
  await t.test('Imports stay unverified; actual quiz checks upgrade provenance and cannot grant another tier',async()=>{
   await value('select public.import_tutor_library_progress($1,$2) value',[[],['clear-outcomes']]);let data=await library();assert.ok(data.completedLessons.some(key=>key.endsWith(':clear-outcomes')));assert.equal(data.verifiedCompletedLessons.length,0);
   const course=data.courses.find(row=>row.id==='effective-lessons');await db.exec('reset role');const answer=(await db.query("select (lesson->>'answer')::int answer from private.tutor_library_items cross join jsonb_array_elements(lessons)lesson where id=$1 and lesson->>'id'='clear-outcomes'",[course.id])).rows[0].answer;await as(db,id(3));await value('select public.answer_tutor_course_lesson($1,$2,$3,$4) value',[course.id,'clear-outcomes',answer,course.contentVersion]);data=await library();assert.ok(data.verifiedCompletedLessons.some(key=>key.endsWith(':clear-outcomes')));
   await setPlan(db,id(3),'free');await as(db,id(3));assert.equal((await library()).completedLessons.some(key=>key.startsWith('effective-lessons:')),false);await assert.rejects(value('select public.answer_tutor_course_lesson($1,$2,$3,$4) value',[course.id,'clear-outcomes',0,course.contentVersion]));
  });
  await t.test('Essential content cannot be paywalled and public references are labelled without leaking paid bodies',async()=>{
   await as(db,id(5));await assert.rejects(value("select public.admin_prepare_library_asset('marketing-kit','bad.svg','image/svg+xml',10) value"));
   await db.exec('reset role');await assert.rejects(db.query("update private.tutor_library_items set minimum_tier='pro' where id='safeguarding-basics'"));await db.query("update private.tutor_library_items set source_url='https://example.org/public-guide' where id='marketing-kit'");
   await as(db,id(3));const item=(await library()).resources.find(row=>row.id==='marketing-kit');assert.equal(item.sourceType,'public_external');assert.equal(item.sourceUrl,'https://example.org/public-guide');assert.deepEqual(item.sections,[]);
  });
  await t.test('Private files permit authorised backend locators; direct Storage is denied at every tier',async()=>{
   await as(db,id(3));await assert.rejects(value("select public.admin_prepare_library_asset('marketing-kit','guide.txt','text/plain',5) value"));
   await as(db,id(5));await db.query("select set_config('request.jwt.claims','{\"role\":\"authenticated\",\"aal\":\"aal1\"}',false)");await assert.rejects(value("select public.admin_prepare_library_asset('marketing-kit','guide.txt','text/plain',5) value"));
   await as(db,id(5));asset=await value("select public.admin_prepare_library_asset('marketing-kit','guide.txt','text/plain',5) value");await assert.rejects(value('select public.admin_finish_library_asset($1,false) value',[asset.id]));
   await db.query("select set_config('storage.operation','storage.object.upload',false)");await db.exec('reset role');await db.query('insert into storage.objects(bucket_id,name,metadata) values($1,$2,$3)',[asset.bucket,asset.path,JSON.stringify({size:5,mimetype:'text/plain'})]);await as(db,id(5));await value('select public.admin_finish_library_asset($1,false) value',[asset.id]);
   await as(db,id(3));assert.equal((await objects('storage.object.get_authenticated')).length,0);assert.deepEqual((await library()).resources.find(row=>row.id==='marketing-kit').assets,[]);await assert.rejects(value('select public.read_tutor_library_asset($1,$2,false) value',['marketing-kit',asset.id]));
   await setPlan(db,id(3),'premium');await as(db,id(3));assert.equal((await objects('storage.object.get_authenticated')).length,0);assert.equal((await read()).item.assets.length,1);for(const op of ['storage.object.sign','storage.object.sign_many','storage.object.list','storage.object.get_public',''])assert.equal((await objects(op)).length,0);
   assert.equal((await read()).item.assets[0].filename,'guide.txt');await as(db,null,'anon');assert.equal((await objects('storage.object.get_authenticated')).length,0);await assert.rejects(read());
  });
  await t.test('Trial expiry, archive and withdrawn tutor approval close direct file/content access',async()=>{
   await setPlan(db,id(3),'free');await db.query("insert into private.membership_feature_trials(owner,plan_id,starts_at,expires_at) select $1,id,now()-interval '1 day',now()+interval '29 days' from private.billing_plans where audience='tutor' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)",[id(3)]);await as(db,id(3));assert.equal((await objects('storage.object.get_authenticated')).length,0);assert.equal((await read()).item.assets.length,1);
   await db.exec('reset role');await db.query("update private.membership_feature_trials set starts_at=now()-interval '31 days',expires_at=now()-interval '1 day' where owner=$1",[id(3)]);await as(db,id(3));assert.equal((await objects('storage.object.get_authenticated')).length,0);await assert.rejects(read());
   await setPlan(db,id(3),'premium');await db.query("update private.tutor_library_items set status='archived' where id='marketing-kit'");await as(db,id(3));await assert.rejects(read());assert.equal((await objects('storage.object.get_authenticated')).length,0);await db.exec('reset role');await db.query('update public.tutor_profiles set is_approved=false where user_id=$1',[id(3)]);await as(db,id(3));await assert.rejects(library());
  });
 }finally{await db.close()}
});
