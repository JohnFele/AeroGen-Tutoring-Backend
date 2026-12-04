import {createClient} from '@supabase/supabase-js';
import {ENV} from '../src/config/env.config.js';
// No keys, response bodies or user records are printed. No emails are sent.
if(!ENV.SUPABASE_SECRET_KEY){console.log(JSON.stringify({configured:false,ready:false}));process.exitCode=1;}
else {
 try {
  const client=createClient(ENV.SUPABASE_URL,ENV.SUPABASE_SECRET_KEY,{auth:{autoRefreshToken:false,persistSession:false}});
  const {error}=await client.rpc('issue_guardian_link',{_id:'00000000-0000-0000-0000-000000000000',_email:'verification@example.invalid',_hash:'0'.repeat(64)}).abortSignal(AbortSignal.timeout(10000));
  const ready=!error;
  console.log(JSON.stringify({configured:true,guardianRpcAccepted:ready,errorCode:error?.code||null,brevoConfigured:Boolean(ENV.BREVO_API_KEY&&ENV.BREVO_SENDER_EMAIL),ready}));
  process.exitCode=ready?0:1;
 }catch{console.log(JSON.stringify({configured:true,networkCheckFailed:true,ready:false}));process.exitCode=1;}
}
