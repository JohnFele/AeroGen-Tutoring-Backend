import test from 'node:test';import assert from 'node:assert/strict';import {quotePack,confirmPack,refundPack,savePackRule,applyPack} from '../src/controllers/lessonPacks.controller.js';
const id='a9300000-0000-4000-8000-000000000003';
const response=()=>({status(code){this.code=code;return this},set(){return this},json(data){this.data=data;return this}});
test('Pack API rejects client prices, success flags, invalid quantities and unbounded discounts before RPC',async()=>{
 for(const [handler,body,params] of [[quotePack,{tutorId:id,mode:'online',duration:60,quantity:4,price:1},{}],[quotePack,{tutorId:id,mode:'online',duration:60,quantity:5},{}],[confirmPack,{quoteId:id,requestId:id,succeeds:true},{}],[savePackRule,{mode:'online',duration:60,quantity:4,discountBps:3001,enabled:true},{}],[refundPack,{requestId:id,expectedUnits:0},{id}],[applyPack,{packId:id,owner:id},{id}]]){
  const res=response();await handler({body,params,supabase:{rpc(){assert.fail('Invalid input reached RPC')}}},res,assert.ifError);assert.equal(res.code,400);
 }
});
test('Reviewed pack purchases send only quote and idempotency keys under caller authorisation',async()=>{
 const res=response();await confirmPack({body:{quoteId:id,requestId:id},supabase:{rpc(name,args){assert.equal(name,'confirm_tutor_lesson_pack');assert.deepEqual(args,{_quote:id,_request:id});return{abortSignal:async()=>({data:{ownerId:'caller'}})}}}},res,assert.ifError);assert.equal(res.data.ownerId,'caller');
});
test('Pack conflicts preserve actionable server errors',async()=>{
 const res=response();await refundPack({body:{requestId:id,expectedUnits:4},params:{id},supabase:{rpc(){return{abortSignal:async()=>({error:{code:'PT409',message:'Your unused balance changed.'}})}}}},res,assert.ifError);assert.equal(res.code,409);assert.equal(res.data.message,'Your unused balance changed.');
});
