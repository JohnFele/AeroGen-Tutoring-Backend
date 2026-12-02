// Anonymous, read-only deployment verification. Never prints keys or user data.
import assert from 'node:assert/strict';
import {ENV} from '../src/config/env.config.js';
import {createPublicSupabaseClient} from '../src/config/supabase.js';
import {deploymentSettings,verifyEnvironmentSnapshot} from '../src/config/deploymentEnvironment.js';
const {data,error}=await createPublicSupabaseClient().rpc('deployment_environment').abortSignal(AbortSignal.timeout(10000));
if(error)throw Error('The deployment environment could not be read anonymously. Apply the migration and verify configuration.');
const config=deploymentSettings(ENV),snapshot=verifyEnvironmentSnapshot(config,data);
assert.throws(()=>verifyEnvironmentSnapshot({...config,expectedDataEnvironment:snapshot.dataEnvironment==='sandbox'?'live':'sandbox'},data));
console.log(JSON.stringify({appEnvironment:snapshot.appEnvironment,dataEnvironment:snapshot.dataEnvironment,instanceId:snapshot.instanceId,paymentsEnabled:snapshot.paymentsEnabled,oppositeEnvironmentRejected:true}));
