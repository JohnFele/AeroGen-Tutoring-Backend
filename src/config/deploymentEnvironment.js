const stages=new Set(['development','test','staging','production']);
const uuid=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
export function deploymentSettings(env){
 const appEnvironment=env.APP_ENVIRONMENT||(['production','test'].includes(env.NODE_ENV)?env.NODE_ENV:'development');
 if(!stages.has(appEnvironment))throw Error('APP_ENVIRONMENT must be development, test, staging or production.');
 if(env.NODE_ENV==='production'&&['development','test'].includes(appEnvironment))throw Error('A hosted sandbox must explicitly declare APP_ENVIRONMENT=staging.');
 let url;try{url=new URL(env.SUPABASE_URL)}catch{throw Error('Supabase environment configuration is missing or invalid.')}
 if(url.username||url.password||url.search||url.hash||url.pathname!=='/')throw Error('Use the Supabase project origin without credentials or paths.');
 if(url.protocol!=='https:'&&!(appEnvironment!=='production'&&url.protocol==='http:'&&['localhost','127.0.0.1','[::1]'].includes(url.hostname)))throw Error('Hosted Supabase projects require HTTPS.');
 return{appEnvironment,supabaseOrigin:url.origin,expectedDataEnvironment:appEnvironment==='production'?'live':'sandbox'};
}
export function verifyEnvironmentSnapshot(config,snapshot){
 if(!snapshot||snapshot.schemaVersion!==1||!uuid.test(snapshot.instanceId)||!['sandbox','live'].includes(snapshot.dataEnvironment)
  ||!['sandbox','disabled'].includes(snapshot.billingMode)||typeof snapshot.paymentsEnabled!=='boolean'||snapshot.livePaymentsReady!==false)throw Error('Database environment configuration is invalid or unsupported.');
 if(snapshot.dataEnvironment!==config.expectedDataEnvironment)throw Error('Application and database environment do not match. Production needs a separate live project.');
 if(snapshot.dataEnvironment==='live'&&(snapshot.billingMode!=='disabled'||snapshot.paymentsEnabled))throw Error('Live payments must remain disabled until a verified provider is integrated.');
 if(snapshot.paymentsEnabled!==(snapshot.dataEnvironment==='sandbox'&&snapshot.billingMode==='sandbox'))throw Error('Database payment environment configuration is inconsistent.');
 return{...snapshot,appEnvironment:config.appEnvironment,supabaseOrigin:config.supabaseOrigin};
}
export function createEnvironmentReader({config,load,now=Date.now}){
 let cached,expires=0,inFlight;
 return async function read(){
  if(cached&&now()<expires)return cached;
  if(inFlight)return inFlight;
  inFlight=Promise.resolve().then(load).then(data=>{cached=verifyEnvironmentSnapshot(config,data);expires=now()+30000;return cached}).finally(()=>{inFlight=null});
  return inFlight;
 };
}
