import test from 'node:test';
import assert from 'node:assert/strict';
import {deploymentSettings,verifyEnvironmentSnapshot,createEnvironmentReader} from '../src/config/deploymentEnvironment.js';
import {environmentController} from '../src/controllers/deploymentEnvironment.controller.js';
const snapshot={schemaVersion:1,instanceId:'a9300000-0000-4000-8000-000000000001',dataEnvironment:'sandbox',billingMode:'sandbox',paymentsEnabled:true,livePaymentsReady:false};
test('Production and sandbox deployments cannot connect to each other',()=>{
 const prod=deploymentSettings({NODE_ENV:'production',SUPABASE_URL:'https://live.supabase.co'});
 const dev=deploymentSettings({NODE_ENV:'development',SUPABASE_URL:'https://test.supabase.co'});
 assert.throws(()=>verifyEnvironmentSnapshot(prod,snapshot),/environment/);
 const live={...snapshot,dataEnvironment:'live',billingMode:'disabled',paymentsEnabled:false};
 assert.throws(()=>verifyEnvironmentSnapshot(dev,live),/environment/);
 assert.equal(verifyEnvironmentSnapshot(prod,live).dataEnvironment,'live');
 assert.throws(()=>verifyEnvironmentSnapshot(prod,{...live,paymentsEnabled:true}),/disabled/);
});
test('Hosted previews require an explicit staging declaration, and malformed configuration fails closed',()=>{
 assert.equal(deploymentSettings({NODE_ENV:'production',APP_ENVIRONMENT:'staging',SUPABASE_URL:'https://test.supabase.co'}).expectedDataEnvironment,'sandbox');
 assert.throws(()=>deploymentSettings({NODE_ENV:'production',APP_ENVIRONMENT:'development',SUPABASE_URL:'https://test.supabase.co'}),/staging/);
 assert.throws(()=>deploymentSettings({APP_ENVIRONMENT:'prodution'}),/APP_ENVIRONMENT/);
 assert.throws(()=>deploymentSettings({NODE_ENV:'production',SUPABASE_URL:'http://live.supabase.co'}),/HTTPS/);
 assert.throws(()=>verifyEnvironmentSnapshot({},{}),/configuration/);
});
test('Environment reads deduplicate and a failed database check cannot become a permissive fallback',async()=>{
 let calls=0,now=0;const config=deploymentSettings({NODE_ENV:'development',SUPABASE_URL:'https://test.supabase.co'});
 const reader=createEnvironmentReader({config,now:()=>now,load:async()=>{calls++;return snapshot}});
 const [a,b]=await Promise.all([reader(),reader()]);assert.equal(a,b);assert.equal(calls,1);
 now=31000;await reader();assert.equal(calls,2);
 await assert.rejects(createEnvironmentReader({config,load:async()=>{throw Error('Database unavailable')}})(),/unavailable/);
});
test('The runtime endpoint exposes only verified server configuration, and fails without internal details',async()=>{
 const response=()=>({code:200,headers:{},set(key,value){this.headers[key]=value;return this},status(code){this.code=code;return this},json(data){this.body=data;return this}});
 const result=response();await environmentController(async()=>snapshot)({query:{environment:'live'}},result);assert.equal(result.body.dataEnvironment,'sandbox');assert.equal(result.headers['Cache-Control'],'no-store');
 const failed=response();await environmentController(async()=>{throw Error('internal-secret')})({},failed);assert.equal(failed.code,503);assert.equal(JSON.stringify(failed.body).includes('internal-secret'),false);
});
