import test from 'node:test';
import assert from 'node:assert/strict';
import {examPlanner,previewExamSchedule} from '../src/controllers/learning.controller.js';
const response=()=>({statusCode:200,status(code){this.statusCode=code;return this},set(){return this},json(data){this.body=data;return this}});
test('Exam API validates paging, ids, preview and mutation boundaries without accepting caller identity',async()=>{
 let called;const supabase={rpc:(name,args)=>({abortSignal:async()=>{called={name,args};return{data:{ownerId:'server'}}}})};
 const run=async(req,handler=examPlanner)=>{const res=response();await handler({query:{},params:{},...req,supabase},res,assert.ifError);return res};
 await run({method:'GET',query:{page:'2'}});assert.equal(called.args._page,2);assert.equal(called.name,'my_exam_planner');
 await run({method:'GET',params:{exam:crypto.randomUUID()}});assert.equal(called.args._status,'all');
 await run({method:'POST',body:{data:{topics:[]}}},previewExamSchedule);assert.equal(called.name,'preview_my_exam_schedule');assert.equal(called.args._suggest,true);
 const body={action:'create',requestId:crypto.randomUUID(),data:{}};await run({method:'POST',body});assert.equal(called.name,'change_my_exam_planner');
 for(const bad of [{...body,owner:'someone'},{...body,action:'delete'},{...body,action:'restore'},{...body,version:1},{...body,requestId:'bad'}])assert.equal((await run({method:'POST',body:bad})).statusCode,400);
 for(const bad of [{data:{},owner:'other'},{data:[]},{data:{},suggest:'yes'},{data:{},examId:'bad'}])assert.equal((await run({method:'POST',body:bad},previewExamSchedule)).statusCode,400);
 for(const query of [{page:0},{page:10001},{owner:'other'},{status:'bad'}])assert.equal((await run({method:'GET',query})).statusCode,400);
});
