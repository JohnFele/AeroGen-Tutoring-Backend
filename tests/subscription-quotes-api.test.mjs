import test from 'node:test';
import assert from 'node:assert/strict';
import {subscriptionQuote,readSubscriptionQuote,confirmPlan} from '../src/controllers/billingSupport.controller.js';
const id='a9300000-0000-4000-8000-000000000001';
const response=()=>({code:200,set(){return this},status(code){this.code=code;return this},json(value){this.body=value;return this}});
test('Subscription APIs confirm only an owner-held server quote and a request key',async()=>{
 const seen=[];const supabase={rpc(name,args){seen.push([name,args]);return{abortSignal:async()=>({data:{ownerId:id}})}}};
 for(const body of [{quoteId:id,requestId:id,success:true},{quoteId:id,requestId:id,amount:1},{quoteId:id,requestId:id,ownerId:id},{quoteId:'bad',requestId:id}]){
  const res=response();await confirmPlan({body,supabase},res,assert.ifError);assert.equal(res.code,400);
 }
 await confirmPlan({body:{quoteId:id,requestId:id},supabase},response(),assert.ifError);
 await subscriptionQuote({body:{plan:'student-pro-v4'},supabase},response(),assert.ifError);
 await subscriptionQuote({body:{},supabase},response(),assert.ifError);
 await readSubscriptionQuote({params:{id},supabase},response(),assert.ifError);
 assert.deepEqual(seen,[['confirm_subscription_quote',{_quote:id,_request:id}],['quote_my_subscription_change',{_plan:'student-pro-v4'}],['quote_my_subscription_change',{_plan:null}],['my_subscription_quote',{_id:id}]]);
});
