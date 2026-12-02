import test from 'node:test';
import assert from 'node:assert/strict';
import {startFeatureTrial} from '../src/controllers/trial.controller.js';
import {learningRetention} from '../src/controllers/learning.controller.js';
const id='a9300000-0000-4000-8000-000000000001';
const res=()=>({statusCode:200,headers:{},set(k,v){this.headers[k]=v;return this},status(value){this.statusCode=value;return this},json(value){this.body=value;return this}});
const client=callback=>({rpc(name,args){return{abortSignal:async()=>callback(name,args)}}});
test('Trial API accepts only an idempotency key and cannot choose a different owner or duration',async()=>{
 let calls=0;const supabase=client((name,args)=>{calls++;assert.equal(name,'start_my_feature_trial');assert.deepEqual(args,{_request:id});return{data:{ownerId:id}}});
 for(const body of [{},{requestId:id,ownerId:id},{requestId:id,days:60}]){const response=res();await startFeatureTrial({body,supabase},response,assert.ifError);assert.equal(response.statusCode,400)}
 const response=res();await startFeatureTrial({body:{requestId:id},supabase},response,assert.ifError);assert.equal(calls,1);assert.equal(response.headers['Cache-Control'],'private, no-store');
});
test('Trial eligibility errors are structured and retain no arbitrary database details',async()=>{
 const error={code:'42501',message:'Trial already used.',details:JSON.stringify({kind:'entitlement',code:'TRIAL_ALREADY_USED',claim_key:'secret'})};
 const response=res();await startFeatureTrial({body:{requestId:id},supabase:client(()=>({error}))},response,assert.ifError);
 assert.equal(response.statusCode,403);assert.equal(response.body.code,'TRIAL_ALREADY_USED');assert.equal(Object.hasOwn(response.body,'claim_key'),false);
});
test('Retention API validates record sets and forwards an owner-free server contract',async()=>{
 const supabase=client((name,args)=>{assert.equal(name,'save_my_learning_retention');assert.deepEqual(args,{_target:'student-free',_plans:[id],_goals:[],_version:0});return{data:{version:1}}});
 for(const body of [{planIds:[id,id],goalIds:[],version:0},{planIds:[id],goalIds:[],version:0,ownerId:id}]){
  const response=res();await learningRetention({method:'PUT',body,supabase},response,assert.ifError);assert.equal(response.statusCode,400);
 }
 const response=res();await learningRetention({method:'PUT',body:{targetPlanId:'student-free',planIds:[id],goalIds:[],version:0},supabase},response,assert.ifError);assert.equal(response.body.version,1);
});
