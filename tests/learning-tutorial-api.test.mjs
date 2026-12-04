import test from 'node:test';
import assert from 'node:assert/strict';
import {learningTutorial,markLearningTutorialSeen} from '../src/controllers/learning.controller.js';
const response=()=>({statusCode:200,status(code){this.statusCode=code;return this},set(){return this},json(data){this.body=data;return this}});
test('Tutorial endpoints derive identity from the authenticated RPC and validate metadata requests',async()=>{
 let called;const supabase={rpc:(name,args)=>({abortSignal:async()=>{called={name,args};return{data:{tutorial:{step:1}}}}})};
 const read=response();await learningTutorial({query:{},supabase},read,assert.ifError);assert.equal(called.name,'my_learning_tutorial');assert.deepEqual(called.args,{});
 const body={event:'pause',version:1,requestId:crypto.randomUUID(),planId:null,goalId:null};const saved=response();await markLearningTutorialSeen({body,supabase},saved,assert.ifError);assert.equal(called.name,'save_my_learning_tutorial');assert.equal(called.args._event,'pause');
 for(const bad of [{...body,event:'next'},{...body,version:1e15},{...body,owner:'another'},{...body,planId:'wrong'}]){const res=response();await markLearningTutorialSeen({body:bad,supabase:{rpc:()=>assert.fail('Invalid request reached SQL')}},res,assert.ifError);assert.equal(res.statusCode,400)}
 const query=response();await learningTutorial({query:{owner:'another'}},query,assert.ifError);assert.equal(query.statusCode,400);
});
