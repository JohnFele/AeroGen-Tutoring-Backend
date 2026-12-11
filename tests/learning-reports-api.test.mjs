import test from 'node:test';
import assert from 'node:assert/strict';
import {createLearningReport} from '../src/controllers/learningReports.controller.js';
const plan='a9300000-0000-4000-8000-000000000010',snapshot={reportId:crypto.randomUUID(),recipientId:'owner',plan:{id:plan,version:2}};
const response=()=>({code:200,status(n){this.code=n;return this},json(value){this.body=value;return this},set(value){this.headers=value;return this},vary(){},attachment(name){this.filename=name;return this},type(mime){this.mime=mime;return this},send(value){this.body=value;return this}});
test('PDF requests reject invalid dates and supplied owners before reading data',async()=>{
 let calls=0;const req={params:{plan},body:{from:'2026-02-30',to:'2026-03-01'},supabase:{rpc(){calls++}}};let res=response();await createLearningReport()(req,res,assert.ifError);assert.equal(res.code,400);
 req.body={from:'2026-11-01',to:'2026-11-30',recipient:'another-person'};res=response();await createLearningReport()(req,res,assert.ifError);assert.equal(res.code,400);assert.equal(calls,0);
});
test('Rendering uses only server data, checks permission again, and delivers private PDF bytes',async()=>{
 const events=[],req={params:{plan},body:{from:'2026-11-01',to:'2026-11-30'},supabase:{rpc:name=>({abortSignal:async()=>{events.push(name);return{data:name==='my_learning_report'?snapshot:{ownerId:'owner',planVersion:2}}}})}};
 const handler=createLearningReport(async data=>{assert.equal(data,snapshot);events.push('render');return Buffer.from('%PDF-fixture')});let res=response();await handler(req,res,assert.ifError);
 assert.deepEqual(events,['my_learning_report','render','check_learning_report_access']);assert.equal(res.mime,'application/pdf');assert.equal(res.headers['Cache-Control'],'private, no-store');assert.equal(res.headers['X-Content-Type-Options'],'nosniff');assert.ok(Buffer.isBuffer(res.body));
 req.supabase.rpc=name=>({abortSignal:async()=>name==='my_learning_report'?{data:snapshot}:{error:{code:'42501',message:'Access revoked'}}});res=response();await handler(req,res,assert.ifError);assert.equal(res.code,403);assert.equal(Buffer.isBuffer(res.body),false);
 req.supabase.rpc=name=>({abortSignal:async()=>({data:name==='my_learning_report'?snapshot:{ownerId:'different',planVersion:2}})});res=response();await handler(req,res,assert.ifError);assert.equal(res.code,409);assert.equal(Buffer.isBuffer(res.body),false);
});
