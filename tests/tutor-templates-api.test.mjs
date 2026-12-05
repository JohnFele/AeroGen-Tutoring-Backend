import test from 'node:test';
import assert from 'node:assert/strict';
import {tutorTemplates,previewTutorTemplate,applyTutorTemplate} from '../src/controllers/learning.controller.js';
const response=()=>({statusCode:200,status(code){this.statusCode=code;return this},set(){return this},json(data){this.body=data;return this}});
test('Template API validates pagination, versions and identities before user-scoped RPC calls',async()=>{
 let called;const supabase={rpc:(name,args)=>({abortSignal:async()=>{called={name,args};return{data:{ownerId:'server'}}}})};
 const run=async(req,handler=tutorTemplates)=>{const res=response();await handler({query:{},params:{},...req,supabase},res,assert.ifError);return res};
 await run({method:'GET',query:{page:'2',status:'excess'}});assert.equal(called.name,'my_tutor_templates');assert.equal(called.args._page,2);
 const body={action:'create',requestId:crypto.randomUUID(),data:{}};await run({method:'POST',body});assert.equal(called.name,'change_my_tutor_template');
 for(const bad of [{...body,owner:'other'},{...body,action:'accept'},{...body,action:'delete'},{...body,version:1},{...body,requestId:'bad'}])assert.equal((await run({method:'POST',body:bad})).statusCode,400);
 for(const query of [{page:0},{page:10001},{owner:'other'},{status:'closed'}])assert.equal((await run({method:'GET',query})).statusCode,400);
 const preview={templateId:crypto.randomUUID(),planId:crypto.randomUUID()};await run({body:preview},previewTutorTemplate);assert.equal(called.name,'preview_my_tutor_template');
 assert.equal((await run({body:{...preview,studentId:crypto.randomUUID()}},previewTutorTemplate)).statusCode,400);
 const apply={...preview,templateVersion:1,planVersion:2,requestId:crypto.randomUUID(),data:{}};await run({body:apply},applyTutorTemplate);assert.equal(called.name,'apply_my_tutor_template');
 for(const bad of [{...apply,templateVersion:0},{...apply,planVersion:2.5},{...apply,owner:'other'},{...apply,requestId:'bad'}])assert.equal((await run({body:bad},applyTutorTemplate)).statusCode,400);
});
