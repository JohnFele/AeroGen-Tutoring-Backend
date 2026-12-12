import test from 'node:test';
import assert from 'node:assert/strict';
import {myFeaturedStatus,saveFeaturedRequest,validateFeaturedRequest} from '../src/controllers/featured.controller.js';
const requestId='a9300000-0000-4000-8000-000000000020',valid={requestId,reason:'curriculum_support',motivation:'Reviewed curriculum-specific teaching demonstration and local support.'};
const response=()=>({status(code){this.statusCode=code;return this},json(body){this.body=body;return this},set(){return this}});
test('Tutor requests validate content, UUID/version and reject substitute owners or private staff fields',()=>{
 assert.deepEqual(validateFeaturedRequest(valid),{_request:requestId,_version:null,_data:{reason:valid.reason,motivation:valid.motivation}});
 for(const body of [{...valid,ownerId:'other'},{...valid,notes:'private'},{...valid,reason:'guaranteed_results'},{...valid,motivation:'Too short'},{...valid,version:0},{...valid,requestId:'bad'}])assert.throws(()=>validateFeaturedRequest(body));
});
test('Status and submits use the caller-scoped client with no selectable owner',async()=>{
 const calls=[],req={body:valid,supabase:{rpc(name,args){calls.push([name,args]);return{abortSignal:async()=>({data:{ownerId:'own',request:{id:requestId}}})}}}};
 await myFeaturedStatus(req,response(),error=>{throw error});await saveFeaturedRequest(req,response(),error=>{throw error});assert.deepEqual(calls[0],['my_featured_status',{}]);assert.equal(calls[1][0],'save_my_featured_request');assert.equal('_owner' in calls[1][1],false);
});
test('Permission, validation and cooldown conflicts remain errors, not successful requests',async()=>{
 for(const [code,status] of [['42501',403],['22023',400],['PT409',409],['23505',409],['PGRST202',503]]){const res=response();await saveFeaturedRequest({body:valid,supabase:{rpc:()=>({abortSignal:async()=>({error:{code,message:'Request unavailable'}})})}},res,error=>{throw error});assert.equal(res.statusCode,status)}
});
