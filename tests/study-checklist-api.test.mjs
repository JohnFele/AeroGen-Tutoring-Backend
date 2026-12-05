import test from 'node:test';
import assert from 'node:assert/strict';
import {studyChecklist} from '../src/controllers/learning.controller.js';
const response=()=>({statusCode:200,status(code){this.statusCode=code;return this},set(){return this},json(data){this.body=data;return this}});
test('Checklist API validates bounded pages/actions and never accepts a caller-supplied owner',async()=>{
 let called;const supabase={rpc:(name,args)=>({abortSignal:async()=>{called={name,args};return{data:{ownerId:'server-owner'}}}})};
 const run=async req=>{const res=response();await studyChecklist({query:{},...req,supabase},res,assert.ifError);return res};
 await run({method:'GET',query:{status:'completed',page:'2'}});assert.equal(called.name,'my_study_checklist');assert.equal(called.args._page,2);
 const body={action:'create',requestId:crypto.randomUUID(),data:{title:'Task'}};await run({method:'POST',body});assert.equal(called.name,'change_my_study_checklist');assert.equal(called.args._item,null);
 for(const query of [{owner:'other'},{page:0},{page:10001},{status:'unsafe'},{page:['1','2']}])assert.equal((await run({method:'GET',query})).statusCode,400);
 for(const bad of [{...body,owner:'other'},{...body,action:'delete'},{...body,action:'complete'},{...body,version:2},{...body,data:null},{...body,data:[]},{...body,requestId:'bad'}])assert.equal((await run({method:'POST',body:bad})).statusCode,400);
});
