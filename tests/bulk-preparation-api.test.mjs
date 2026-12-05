import test from 'node:test';
import assert from 'node:assert/strict';
import {previewBulkTemplates,applyBulkTemplates} from '../src/controllers/learning.controller.js';
const response=()=>({statusCode:200,status(n){this.statusCode=n;return this},set(){return this},json(body){this.body=body;return this}});
test('Bulk API enforces bounded distinct plan/request keys and versioned adaptations without caller identity',async()=>{
 let called;const supabase={rpc:(name,args)=>({abortSignal:async()=>{called={name,args};return{data:{ownerId:'server'}}}})};
 const run=async(body,handler)=>{const res=response();await handler({body,supabase},res,assert.ifError);return res};
 const templateId=crypto.randomUUID(),planId=crypto.randomUUID(),requestId=crypto.randomUUID(),preview={templateId,planIds:[planId]};
 await run(preview,previewBulkTemplates);assert.equal(called.name,'preview_my_bulk_templates');
 for(const body of [{...preview,planIds:[]},{...preview,planIds:[planId,planId]},{...preview,owner:'other'},{...preview,planIds:['bad']},{...preview,planIds:Array.from({length:21},()=>crypto.randomUUID())}])assert.equal((await run(body,previewBulkTemplates)).statusCode,400);
 const item={planId,planVersion:1,requestId,data:{}},apply={templateId,templateVersion:1,items:[item]};await run(apply,applyBulkTemplates);assert.equal(called.name,'apply_my_bulk_templates');
 for(const body of [{...apply,items:[]},{...apply,items:[item,item]},{...apply,items:[item,{...item,planId:crypto.randomUUID()}]},{...apply,items:[{...item,planVersion:0}]},{...apply,items:[{...item,studentId:crypto.randomUUID()}]},{...apply,templateVersion:2.5},{...apply,owner:'other'}])assert.equal((await run(body,applyBulkTemplates)).statusCode,400);
});
