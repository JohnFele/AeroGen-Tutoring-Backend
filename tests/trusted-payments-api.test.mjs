import test from 'node:test';
import assert from 'node:assert/strict';
import {tutorPayout,refreshPayout,changePlan,checkoutLesson} from '../src/controllers/billingSupport.controller.js';
const id='a9300000-0000-4000-8000-000000000001';
const response=()=>({statusCode:200,set(){return this},status(code){this.statusCode=code;return this},json(data){this.body=data;return this}});
test('Financial APIs reject client outcomes, ownership and environment overrides',async()=>{
 let calls=0;const supabase={rpc(){calls++;return{abortSignal:async()=>({data:{}})}}};
 for(const [handler,base] of [[tutorPayout,{cents:10000,requestId:id}],[changePlan,{plan:'student-pro',requestId:id}],[checkoutLesson,{source:'checkout',requestId:id}]]){
  for(const extra of [{success:true},{status:'paid'},{owner:id},{environment:'live'},{provider:'real'}]){
   const res=response();await handler({body:{...base,...extra},params:{id},supabase},res,assert.ifError);assert.equal(res.statusCode,400);
  }
 }
 assert.equal(calls,0);
});
test('Payout request and reconciliation contain no caller-supplied provider decision',async()=>{
 const seen=[];const supabase={rpc(name,args){seen.push([name,args]);return{abortSignal:async()=>({data:{status:'queued'}})}}};
 await tutorPayout({body:{cents:10000,requestId:id},params:{},supabase},response(),assert.ifError);
 await refreshPayout({body:{},params:{id},supabase},response(),assert.ifError);
 assert.deepEqual(seen,[['request_payout',{_cents:10000,_request:id}],['refresh_payout',{_id:id}]]);
 const res=response();await refreshPayout({body:{status:'paid'},params:{id},supabase},res,assert.ifError);assert.equal(res.statusCode,400);
});
