import {ENV} from '../config/env.config.js';
import {createPublicSupabaseClient} from '../config/supabase.js';
import {createEnvironmentReader,deploymentSettings} from '../config/deploymentEnvironment.js';
let read;
export function verifyConfiguredEnvironment(){
 if(!read)read=createEnvironmentReader({config:deploymentSettings(ENV),load:async()=>{
  const{data,error}=await createPublicSupabaseClient().rpc('deployment_environment').abortSignal(AbortSignal.timeout(10000));
  if(error)throw Error('Database environment could not be verified. Apply the environment-isolation migration.');
  return data;
 }});
 return read();
}
export const environmentController=(verify=verifyConfiguredEnvironment)=>async(_req,res)=>{
 res.set('Cache-Control','no-store');
 try{return res.json(await verify())}
 catch{return res.status(503).json({code:'ENVIRONMENT_UNAVAILABLE',message:'This deployment is not configured for its database environment. Please try again later.'})}
};
export const publicDeploymentEnvironment=environmentController();
