import test from 'node:test';
import assert from 'node:assert/strict';
import { myEntitlements,checkEntitlement } from '../src/controllers/entitlements.controller.js';
import { requireFeature } from '../src/middleware/entitlements.middleware.js';
import { entitlementError } from '../src/utils/entitlementErrors.js';
import { requestBooking } from '../src/controllers/booking.controller.js';
const res=()=>({statusCode:200,headers:{},status(code){this.statusCode=code;return this;},set(key,value){this.headers[key]=value;return this;},json(body){this.body=body;return this;},vary(){return this;}});
const client=(run)=>({rpc(name,args){return{abortSignal:async()=>run(name,args)}}});
test('snapshot endpoint has no caller-supplied owner and sends private non-cacheable responses',async()=>{
 const response=res();let calls=0;
 await myEntitlements({query:{},supabase:client((name,args)=>{calls++;assert.equal(name,'my_feature_entitlements');assert.deepEqual(args,{});return{data:{ownerId:'own-account',version:'1:abc'}};})},response,assert.ifError);
 assert.equal(calls,1);assert.equal(response.body.ownerId,'own-account');assert.equal(response.headers['Cache-Control'],'private, no-store');
 const forged=res();await myEntitlements({query:{ownerId:'another-account'},supabase:client(()=>assert.fail('forged owner reached RPC'))},forged,assert.ifError);assert.equal(forged.statusCode,400);
});
test('feature check validates its contract and sends only the feature and scoped plan',async()=>{
 const plan='a9200000-0000-4000-8000-000000000020';const response=res();
 await checkEntitlement({query:{feature:'learning.core',plan},supabase:client((name,args)=>{assert.equal(name,'check_my_feature_access');assert.deepEqual(args,{_feature:'learning.core',_plan:plan});return{data:{allowed:false,code:'LEARNING_READINESS_REQUIRED'}};})},response,assert.ifError);
 assert.equal(response.body.allowed,false);
 for(const query of [{feature:'learning.core',owner:'other'},{feature:['learning.core']},{feature:'learning.core',plan:'bad'},{feature:"x');drop"}]){
  const invalid=res();await checkEntitlement({query,supabase:client(()=>assert.fail('bad query reached RPC'))},invalid,assert.ifError);assert.equal(invalid.statusCode,400);
 }
});
test('API guards deny tier/readiness failures and malformed results before calling a writer',async()=>{
 for(const data of [{allowed:false,code:'FEATURE_TIER_REQUIRED',requiredTier:'pro'},null,{allowed:'true'}]){
  const response=res();await requireFeature('booking.recurring.weekly')({supabase:client(()=>({data}))},response,()=>assert.fail('denial reached writer'));
  assert.equal(response.statusCode,data?.allowed===false?403:503);
 }
 let next=0;await requireFeature('booking.recurring.weekly')({supabase:client(()=>({data:{allowed:true}}))},res(),()=>next++);assert.equal(next,1);
 await requireFeature(()=>null)({supabase:client(()=>assert.fail('single booking should not request paid permission'))},res(),()=>next++);assert.equal(next,2);
});
test('database limit/tier/readiness details survive API errors without leaking arbitrary error fields',()=>{
 const error={code:'42501',message:'Pro is required.',details:JSON.stringify({kind:'entitlement',code:'FEATURE_TIER_REQUIRED',feature:'booking.recurring.weekly',requiredTier:'pro',currentTier:'free',privateEvidence:'secret'})};
 const result=entitlementError(error);assert.equal(result.status,403);assert.equal(result.body.requiredTier,'pro');assert.equal(Object.hasOwn(result.body,'privateEvidence'),false);
 assert.equal(entitlementError({code:'42501',details:'not json'}),null);
 assert.equal(entitlementError({code:'42501',details:JSON.stringify({kind:'other',code:'FEATURE_TIER_REQUIRED'})}),null);
});
test('a direct RPC denial returns an actionable error through the existing booking controller',async()=>{
 const response=res();const error={code:'42501',message:'Pro is required.',details:JSON.stringify({kind:'entitlement',code:'FEATURE_TIER_REQUIRED',requiredTier:'pro',currentTier:'free'})};
 await requestBooking({userId:'a9200000-0000-4000-8000-000000000001',body:{tutorId:'a9200000-0000-4000-8000-000000000005',subjectId:1,startsAt:'2027-01-01T08:00:00Z',duration:60,mode:'online',type:'individual'},supabase:client(()=>({error}))},response,assert.ifError);
 assert.equal(response.statusCode,403);assert.equal(response.body.code,'FEATURE_TIER_REQUIRED');
});
