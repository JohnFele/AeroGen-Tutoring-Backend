import test from 'node:test';import assert from 'node:assert/strict';import{checkoutLesson,lessonQuote}from'../src/controllers/billingSupport.controller.js';
const id='a9300000-0000-4000-8000-000000000001';
const response=()=>({code:200,status(code){this.code=code;return this},set(){return this},json(body){this.body=body;return this}});
test('Lesson APIs bind an owner-held server quote to its booking and reject client prices, outcomes and owners',async()=>{
 const seen=[],supabase={rpc(name,args){seen.push([name,args]);return{abortSignal:async()=>({data:{ownerId:id,status:'succeeded'}})}}};
 for(const overrides of [{source:'checkout'},{amountCents:1},{success:true},{ownerId:id},{provider:'paypal'},{environment:'live'}]){
  const res=response();await checkoutLesson({params:{id},body:{quoteId:id,requestId:id,...overrides},supabase},res,assert.ifError);assert.equal(res.code,400);
 }
 await lessonQuote({params:{id},body:{source:'checkout'},supabase},response(),assert.ifError);
 await checkoutLesson({params:{id},body:{quoteId:id,requestId:id},supabase},response(),assert.ifError);
 assert.deepEqual(seen,[['quote_my_lesson_checkout',{_booking:id,_source:'checkout'}],['confirm_lesson_checkout',{_booking:id,_quote:id,_request:id}]]);
});
