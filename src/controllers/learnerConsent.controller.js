import { createHash, randomBytes } from 'node:crypto';
import { createClient } from '@supabase/supabase-js';
import { ENV } from '../config/env.config.js';
import { normalizeOrigins } from '../config/cors.config.js';
import { deliverSupportEmail } from './support.controller.js';

const uuid = value => typeof value==='string' && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value);
const email = value => typeof value==='string' && value.length<=254 && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value);
const hash = token => createHash('sha256').update(token).digest('hex');
const serverClient = () => {
 if (!ENV.SUPABASE_SECRET_KEY) throw Object.assign(Error('Guardian email links are not configured. Your request remains saved.'),{code:'PT503'});
 return createClient(ENV.SUPABASE_URL,ENV.SUPABASE_SECRET_KEY,{auth:{autoRefreshToken:false,persistSession:false}});
};
export function createGuardianControllers({service=serverClient,send=deliverSupportEmail,config=ENV}={}) {
 const run = async(client,name,args) => {
  const {data,error}=await client.rpc(name,args).abortSignal(AbortSignal.timeout(15000));
  if(error)throw error;
  return data;
 };
 const endpoint = fn => async(req,res,next) => {
  res.set('Cache-Control','private, no-store');
  try{return res.json(await fn(req));}catch(error){
   const status={'22023':400,'22007':400,'22008':400,'22P02':400,'42501':403,PT404:404,PT409:409,PT410:410,PT429:429,PT503:503}[error.code];
   if(status)return res.status(status).json({message:error.message});
   return next(error);
  }
 };
 const invalid=()=>{throw Object.assign(Error('Check the guardian form and try again.'),{code:'22023'});};
 const deliver=async(id,address)=>{
  const client=service();
  const token=randomBytes(32).toString('base64url');const digest=hash(token);
  const record=await run(client,'issue_guardian_link',{_id:id,_email:address,_hash:digest});
  if(!record)return;
  const origins=normalizeOrigins(config.NODE_ENV==='production'?config.FRONTEND_ORIGINS_PROD:config.FRONTEND_ORIGINS_DEV,{production:config.NODE_ENV==='production'});
  if(!origins.length)throw Object.assign(Error('Guardian email links are not configured.'),{code:'PT503'});
  // Fragments are not sent in HTTP requests, referrers or server access logs.
  const link=`${origins[0]}/auth/guardian#token=${token}&request=${id}`;
  const result=await send({name:'AeroGen Tutoring',email:config.BREVO_SENDER_EMAIL,topic:'Account access',
   message:`A learner has named you as their parent or guardian. If you recognise this request, review the scope and submit your decision using this private link. Staff will independently check your identity and authority before granting access.\n\n${link}\n\nThe link expires in 24 hours and can be used for one decision. No academic records are included. To resume or withdraw permission later, request a fresh link at ${origins[0]}/auth/guardian using reference ${id} and this email address. If you did not expect this request, you may ignore it. Do not forward the link.`,
  },{recipient:record.email,recipientName:'Parent or guardian',title:'Parent or guardian permission',siteSubject:'AeroGen Tutoring — review learner permission'});
  await run(client,'record_guardian_delivery',{_id:id,_hash:digest,_sent:result.status===202});
  if(result.status!==202)throw Object.assign(Error('The request is saved, but the email could not be sent. Please retry shortly.'),{code:'PT503'});
 };
 return {
  mine:endpoint(req=>run(req.supabase,'my_guardian_authorisation',{})),
  request:endpoint(async req=>{
   if(!email(req.body?.email)||!uuid(req.body?.requestId)||Object.keys(req.body).some(k=>!['email','requestId'].includes(k)))invalid();
   const state=await run(req.supabase,'request_my_guardian',{_email:req.body.email,_request:req.body.requestId});
   await deliver(state.request.id,state.request.email);
   return run(req.supabase,'my_guardian_authorisation',{});
  }),
  cancel:endpoint(req=>{if(!uuid(req.params.id))invalid();return run(req.supabase,'cancel_my_guardian',{_id:req.params.id});}),
  resend:endpoint(async req=>{
   if(!uuid(req.body?.requestId)||!email(req.body?.email)||Object.keys(req.body).some(k=>!['email','requestId'].includes(k)))invalid();
   await deliver(req.body.requestId,req.body.email);
   return {message:'If these details match an available request, a fresh private link has been sent. Please allow two minutes between requests.'};
  }),
  action:endpoint(req=>{
   const {token,action,data={}}=req.body||{};
   if(typeof token!=='string'||!/^[A-Za-z0-9_-]{43}$/.test(token)||!['view','consent','decline','withdraw'].includes(action)
    ||!data||typeof data!=='object'||Array.isArray(data)||JSON.stringify(data).length>3000
    ||Object.keys(req.body).some(k=>!['token','action','data'].includes(k)))invalid();
   return run(service(),'guardian_link_action',{_action:action,_hash:hash(token),_data:data});
  }),
  list:endpoint(req=>{
   const page=Number(req.query.page||1),status=req.query.status||'submitted';
   if(!Number.isInteger(page)||page<1||page>10000||!['all','invited','submitted','approved','declined','revoked','cancelled','expired'].includes(status))invalid();
   return run(req.supabase,'admin_guardian_requests',{_status:status,_page:page});
  }),
  review:endpoint(req=>{
   const b=req.body||{};
   if(!uuid(req.params.id)||!['approve','decline','revoke'].includes(b.decision)||!Number.isInteger(b.version)||b.version<1
    ||typeof b.method!=='string'||b.method.length>300||typeof b.reference!=='string'||b.reference.length>500
    ||typeof b.identityChecked!=='boolean'||typeof b.authorityChecked!=='boolean')invalid();
   return run(req.supabase,'review_guardian_request',{_id:req.params.id,_decision:b.decision,_version:b.version,
    _method:b.method,_reference:b.reference,_identity_checked:b.identityChecked,_authority_checked:b.authorityChecked});
  }),
  policy:endpoint(req=>{
   if(req.method==='GET')return run(req.supabase,'admin_guardian_policy',{});
   const b=req.body||{};
   if(typeof b.enabled!=='boolean'||typeof b.procedure!=='string'||b.procedure.length>2000||typeof b.retention!=='string'||b.retention.length>2000
    ||![b.validityDays,b.retentionDays,b.version].every(Number.isInteger))invalid();
   return run(req.supabase,'save_guardian_policy',{_enabled:b.enabled,_procedure:b.procedure,_retention:b.retention,
    _validity_days:b.validityDays,_retention_days:b.retentionDays,_version:b.version});
  }),
 };
}
export const guardianControllers=createGuardianControllers();
