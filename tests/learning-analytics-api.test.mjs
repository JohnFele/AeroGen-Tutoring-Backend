import test from 'node:test';import assert from 'node:assert/strict';
import {learningAnalytics} from '../src/controllers/learningAnalytics.controller.js';
const id='b3000000-0000-4000-8000-000000000001';const res=()=>({set(){return this},status(code){this.code=code;return this},json(body){this.body=body;return this}});
test('Analysis validates dates, modes, selected UUIDs and rejects substitute owners',async()=>{
 for(const query of [{plans:id,from:'2026-02-30',to:'2026-03-01'},{plans:id,from:'2026-11-01',to:'2026-11-30',ownerId:id},{plans:Array(11).fill(id).join(','),from:'2026-11-01',to:'2026-11-30'}]){const response=res();await learningAnalytics({query},response,e=>{throw e});assert.equal(response.code,400)}
});
test('Analysis forwards caller-scoped RPC data and entitlement denial',async()=>{
 const request={query:{plans:id,from:'2026-11-01',to:'2026-11-30'},supabase:{rpc:(name,args)=>{assert.equal(name,'my_learning_analytics');assert.deepEqual(args._plans,[id]);return{abortSignal:async()=>({data:{ownerId:id,rows:[]}})}}}};const response=res();await learningAnalytics(request,response,e=>{throw e});assert.equal(response.body.ownerId,id);
 request.supabase.rpc=()=>({abortSignal:async()=>({error:{code:'42501',message:'Current learner permission is required.'}})});const denied=res();await learningAnalytics(request,denied,e=>{throw e});assert.equal(denied.code,403);
});
