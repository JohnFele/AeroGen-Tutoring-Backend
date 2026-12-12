import test from 'node:test';
import assert from 'node:assert/strict';
import {tutorEconomics} from '../src/controllers/billingSupport.controller.js';
test('Economics API delegates ownership to the caller token and accepts no account or financial inputs',async()=>{
 let calls=0;const res={set(){return this},json(body){this.body=body;return this},status(code){this.code=code;return this}};
 await tutorEconomics({body:{commission:0},query:{owner:'other'},params:{},supabase:{rpc(name,args){calls++;assert.equal(name,'my_tutor_commission_economics');assert.deepEqual(args,{});return{abortSignal:async()=>({data:{ownerId:'actual-caller'}})}}}},res,assert.ifError);assert.equal(calls,1);assert.equal(res.body.ownerId,'actual-caller');
});
test('Economics API preserves a role denial instead of elevating the request',async()=>{
 const res={set(){return this},json(body){this.body=body;return this},status(code){this.code=code;return this}};
 await tutorEconomics({body:{},query:{},params:{},supabase:{rpc(){return{abortSignal:async()=>({error:{code:'42501',message:'Use your own tutor account.'}})}}}},res,assert.ifError);assert.equal(res.code,403);
});
