import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import {buildLearningDatabase,seedLearner,as,id,setPlan} from './helpers/learningDatabase.mjs';
test('Resource curation separates publication, audience and tier with an immutable revision trail',async t=>{
 const db=new PGlite();const value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const save=(item,expected=null)=>value('select public.admin_save_tutor_library_item($1,$2) value',[item,expected]);
 const draft={id:'curation-guide',kind:'resource',title:'Reviewed tutoring guide',description:'A useful reviewed teaching guide.',category:'Teaching practice',format:'Guide',minutes:5,status:'draft',minimum_tier:'pro',audience:'tutors',sections:[{heading:'Prepare',body:'Choose a suitable task.'}],lessons:[]};let item;
 try{
  await buildLearningDatabase(db,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql']);await seedLearner(db);
  await db.exec('create function private.platform_runtime_allowed() returns boolean language sql stable as $$select true$$');
  for(const path of ['tests/fixtures/library-storage-base.sql','supabase/migrations/20261205122419_protected_tutor_resource_delivery.sql','supabase/migrations/20261205125135_backend_only_library_assets.sql','supabase/migrations/20261211084928_curated_library_publication.sql'])await db.exec(await readFile(new URL('../'+path,import.meta.url),'utf8'));
  await t.test('Staff save drafts; publication requires explicit review and valid content',async()=>{
   await as(db,id(5));item=await save(draft);assert.equal(item.audience,'tutors');
   await assert.rejects(save({...draft,status:'published'},item.version));await assert.rejects(save({...draft,status:'published',publication_reviewed:true,sections:[]},item.version));
   item=await save({...draft,status:'published',publication_reviewed:true},item.version);assert.equal(item.version,2);
  });
  await t.test('Free sees only paid metadata, Pro sees content; staff-only material cannot leak through direct RPC',async()=>{
   await as(db,id(3));let library=await value('select public.my_tutor_resource_library() value');assert.deepEqual(library.resources.find(r=>r.id===item.id).sections,[]);
   await setPlan(db,id(3),'pro');await as(db,id(3));assert.ok((await value('select public.read_tutor_library_item($1) value',[item.id])).item.sections.length);
   await as(db,id(5));item=await save({...draft,status:'published',audience:'staff',publication_reviewed:true},item.version);
   await as(db,id(3));library=await value('select public.my_tutor_resource_library() value');assert.equal(library.resources.some(r=>r.id===item.id),false);await assert.rejects(value('select public.read_tutor_library_item($1) value',[item.id]));
  });
  await t.test('Revision history is staff/MFA-only, paginated and retains earlier content',async()=>{
   await assert.rejects(value('select public.admin_tutor_library_history($1,null) value',[item.id]));await as(db,id(5));
   const history=await value('select public.admin_tutor_library_history($1,null) value',[item.id]);assert.equal(history.items.length,3);assert.equal(history.items.at(-1).snapshot.status,'draft');assert.equal(history.items[0].snapshot.audience,'staff');
   assert.equal((await value('select public.admin_tutor_library_history($1,2) value',[item.id])).items.length,1);
   await db.query("select set_config('request.jwt.claims','{\"role\":\"authenticated\",\"aal\":\"aal1\"}',false)");await assert.rejects(value('select public.admin_tutor_library_history($1,null) value',[item.id]));
  });
  await t.test('Essential guidance cannot be paywalled or hidden as staff-only; stale writes fail',async()=>{
   await as(db,id(5));const mandatory=(await value('select public.admin_tutor_library() value')).find(r=>r.id==='safeguarding-basics');
   for(const change of [{minimum_tier:'premium'},{audience:'staff'}])await assert.rejects(save({...Object.fromEntries(Object.keys(draft).map(key=>[key,mandatory[key]])),...change,publication_reviewed:true},mandatory.version));
   await assert.rejects(save({...draft,status:'published',publication_reviewed:true},1));
  });
  await t.test('Course content revisions reset current completion while metadata changes preserve it; training changes no academic data',async()=>{
   await as(db,id(5));let course=(await value('select public.admin_tutor_library() value')).find(r=>r.id==='effective-lessons');
   const payload=()=>Object.fromEntries(['id','kind','title','description','category','format','minutes','status','minimum_tier','audience','sections','lessons','supporting_resource_id'].map(k=>[k,course[k]]));
   await db.exec('reset role');const before=(await db.query('select count(*) n from private.learning_entries')).rows[0].n;
   await as(db,id(3));await value('select public.answer_tutor_course_lesson($1,$2,$3,$4) value',[course.id,course.lessons[0].id,course.lessons[0].answer,course.content_version]);
   await as(db,id(5));course=await save({...payload(),title:'Updated course title',publication_reviewed:true},course.version);assert.equal(course.content_version,1);
   course.lessons[0].body+=' Revised instructions.';course=await save({...payload(),publication_reviewed:true},course.version);assert.equal(course.content_version,2);
   await as(db,id(3));assert.equal((await value('select public.my_tutor_resource_library() value')).verifiedCompletedLessons.length,0);
   await db.exec('reset role');assert.equal((await db.query('select count(*) n from private.learning_entries')).rows[0].n,before);
  });
  await t.test('Long history uses stable twenty-revision pages and cannot be changed directly',async()=>{
   await as(db,id(5));for(let n=0;n<23;n++)item=await save({...draft,title:'Revision example '+n},item.version);
   const first=await value('select public.admin_tutor_library_history($1,null) value',[item.id]);assert.equal(first.items.length,20);assert.ok(first.nextBeforeVersion);
   const second=await value('select public.admin_tutor_library_history($1,$2) value',[item.id,first.nextBeforeVersion]);assert.equal(second.items.length,6);assert.equal(new Set([...first.items,...second.items].map(row=>row.version)).size,26);
   await assert.rejects(db.query('delete from private.tutor_library_history where item_id=$1',[item.id]));
  });
 }finally{await db.close()}
});
