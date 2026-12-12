// Dry-run by default. Never prints secrets or individual financial records.
import {createClient} from '@supabase/supabase-js';
import {ENV} from '../src/config/env.config.js';
const args=process.argv.slice(2),apply=args.includes('--apply');
if(args.includes('--help')){console.log('node scripts/reconcile-legacy.mjs [--apply --expected=<dry-run fingerprint> --request=<uuid>]');process.exit(0)}
if(args.some(arg=>arg!=='--apply'&&!arg.startsWith('--expected=')&&!arg.startsWith('--request=')))throw Error('Unknown argument; use --help.');
const secret=ENV.SUPABASE_SECRET_KEY||process.env.SUPABASE_SECRET_KEY;
if(!ENV.SUPABASE_URL||!secret)throw Error('Configure server-only SUPABASE_URL and SUPABASE_SECRET_KEY.');
const client=createClient(ENV.SUPABASE_URL,secret,{auth:{persistSession:false,autoRefreshToken:false}});
const expected=args.find(arg=>arg.startsWith('--expected='))?.slice(11),request=args.find(arg=>arg.startsWith('--request='))?.slice(10);
if(apply&&(!/^[a-f0-9]{32}$/.test(expected||'')||!/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(request||'')))throw Error('Apply requires the reviewed --expected fingerprint and --request UUID.');
const {data,error}=await client.rpc(apply?'apply_legacy_transition':'legacy_transition_audit',apply?{_expected:expected,_request:request}:{}).abortSignal(AbortSignal.timeout(30000));
if(error)throw Error(error.message);
console.log(JSON.stringify(apply?data:{mode:'dry-run',environment:data.environment,fingerprint:data.fingerprint,safeToApply:data.safeToApply,issues:data.issues,legacyContracts:data.legacyContracts,creditUnits:data.creditUnits,legacyFlagCount:data.legacyFlags.length,protected:data.protected},null,2));
