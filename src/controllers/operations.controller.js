import {operationalCounters,recordOperationalEvent} from '../services/observability.js';
export async function operations(req,res,next){
 try{
  const {data,error}=await req.supabase.rpc('admin_operational_snapshot').abortSignal(AbortSignal.timeout(15000));
  if(error)throw error;
  return res.set('Cache-Control','private, no-store').json({...data,http:{scope:'this API process since restart',counters:operationalCounters()}});
 }catch(error){return next(error)}
}
export async function accessReconciled(req,res){
 if(!req.body||Object.keys(req.body).length!==1||!['expired','reduced','version_changed'].includes(req.body.reason))return res.status(400).json({message:'Choose a recognised access reconciliation reason.'});
 recordOperationalEvent('access_reconciled',{route:'entitlements',status:200});
 return res.status(204).end();
}
export async function releaseControls(req,res,next){
 if(req.method==='GET'){
  if(Object.keys(req.query||{}).length)return res.status(400).json({message:'This endpoint has no filters.'});
 }else if(!req.body||!['advanced_tools','report_automation'].includes(req.body.feature)||!['paused','pilot','public'].includes(req.body.stage)||!Number.isSafeInteger(req.body.version)||req.body.version<1||typeof req.body.reason!=='string'||req.body.reason.trim().length<20||req.body.reason.length>500||!Array.isArray(req.body.pilots)||req.body.pilots.length>100||req.body.pilots.some(id=>typeof id!=='string'||!/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(id))||Object.keys(req.body).some(key=>!['feature','stage','version','reason','pilots'].includes(key)))return res.status(400).json({message:'Check the release stage, version, pilot account IDs and reason (20–500 characters).'});
 try{
  const {data,error}=await req.supabase.rpc(req.method==='GET'?'admin_release_controls':'change_release_control',req.method==='GET'?{}:{_feature:req.body.feature,_stage:req.body.stage,_version:req.body.version,_reason:req.body.reason.trim(),_pilots:req.body.pilots}).abortSignal(AbortSignal.timeout(15000));
  if(error){if(['42501','22023','PT409'].includes(error.code))return res.status(error.code==='42501'?403:error.code==='PT409'?409:400).json({message:error.message});throw error;}
  return res.set('Cache-Control','private, no-store').json(data);
 }catch(error){return next(error)}
}
export async function releasePilots(req,res,next){
 const fields=req.method==='GET'?null:req.body;
 const choices={scenario:['trial','learning','sharing','quota_downgrade','featured','accessibility'],audience:['student','tutor'],tier:['free','premium'],device:['mobile','desktop'],theme:['light','dark'],outcome:['passed','blocked','needs_help'],teachback:['accurate','needs_help','not_tested']};
 if(fields&&(!Object.keys(choices).every(key=>choices[key].includes(fields[key]))||!/^P-[A-Z0-9]{4,12}$/.test(fields.participant_ref||'')||!/^[a-zA-Z0-9._-]{5,80}$/.test(fields.build_ref||'')||!/^[a-zA-Z0-9._-]{0,80}$/.test(fields.issue_ref||'')||Object.keys(fields).some(key=>![...Object.keys(choices),'participant_ref','build_ref','issue_ref'].includes(key))||fields.outcome==='passed'&&fields.teachback!=='accurate'))return res.status(400).json({message:'Use an anonymous participant code, build reference and actual observed outcome. A pass requires accurate teach-back.'});
 try{const {data,error}=await req.supabase.rpc('admin_release_pilots',{_result:fields}).abortSignal(AbortSignal.timeout(15000));if(error)throw error;return res.set('Cache-Control','private, no-store').json(data)}catch(error){return next(error)}
}
