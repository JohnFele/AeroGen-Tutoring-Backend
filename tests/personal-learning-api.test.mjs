import test from 'node:test';
import assert from 'node:assert/strict';
import {learningAction,personalLearningOptions,personalPlanLinkOptions} from '../src/controllers/learning.controller.js';
const response=()=>({statusCode:200,headers:{},set(k,v){this.headers[k]=v;return this;},status(v){this.statusCode=v;return this;},json(v){this.body=v;return this;}});
const client=fn=>({rpc(name,args){return{abortSignal:async()=>({data:fn(name,args)})}}});
test('Tutor requests and owner link options use the checked SQL boundaries',async()=>{
 const res=response();await learningAction({body:{action:'requestPersonalPlanAccess',requestId:'a9300000-0000-4000-8000-000000000010',data:{bookingId:'a9300000-0000-4000-8000-000000000011'}},supabase:client((name,args)=>{assert.equal(args._action,'requestPersonalPlanAccess');assert.equal(args._plan,null);return{requested:true}})},res,assert.ifError);assert.equal(res.body.requested,true);
 const options=response();await personalPlanLinkOptions({params:{plan:'a9300000-0000-4000-8000-000000000012'},query:{},supabase:client((name,args)=>{assert.equal(name,'my_personal_plan_link_options');assert.equal(args._plan,'a9300000-0000-4000-8000-000000000012');return{options:[]}})},options,assert.ifError);assert.equal(options.headers['Cache-Control'],'private, no-store');
 const forged=response();await personalPlanLinkOptions({params:{plan:'a9300000-0000-4000-8000-000000000012'},query:{ownerId:'other'}},forged,assert.ifError);assert.equal(forged.statusCode,400);
});
test('Personal creation uses the authenticated learning boundary without inventing a lesson',async()=>{
 const res=response();let called=false;
 const data={subjectId:1,title:'Mathematics'};
 await learningAction({body:{action:'startPersonalPlan',requestId:'a9300000-0000-4000-8000-000000000010',data},supabase:client((name,args)=>{
  called=true;assert.equal(name,'apply_learning_action');assert.equal(args._plan,null);assert.equal(args._version,null);assert.equal(args._action,'startPersonalPlan');assert.deepEqual(args._data,data);return{planId:'one',personal:true};
 })},res,assert.ifError);
 assert.equal(called,true);assert.equal(res.headers['Cache-Control'],'private, no-store');assert.equal(res.body.personal,true);
});
test('Personal options cannot select another learner and preserve normal input validation',async()=>{
 const res=response();await personalLearningOptions({query:{ownerId:'forged'},supabase:client(()=>assert.fail('forged owner reached RPC'))},res,assert.ifError);assert.equal(res.statusCode,400);
 const valid=response();await personalLearningOptions({query:{},supabase:client((name,args)=>{assert.equal(name,'my_personal_learning_options');assert.deepEqual(args,{});return{subjects:[]}})},valid,assert.ifError);assert.equal(valid.statusCode,200);
 const bad=response();await learningAction({body:{action:'startPersonalPlan',requestId:'invalid',data:{}},supabase:client(()=>assert.fail('bad request reached RPC'))},bad,assert.ifError);assert.equal(bad.statusCode,400);
});
