import {sendEntitlementError} from '../utils/entitlementErrors.js';
const uuid=value=>typeof value==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value);
const date=value=>typeof value==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(value)&&Number.isFinite(Date.parse(value+'T00:00:00Z'))&&new Date(value+'T00:00:00Z').toISOString().slice(0,10)===value;
export async function learningAnalytics(req,res,next){
 const {plans,from,to,mode='subject',previousFrom,previousTo}=req.query,ids=typeof plans==='string'?plans.split(','):[];
 if(Object.keys(req.query).some(key=>!['plans','from','to','mode','previousFrom','previousTo'].includes(key))||!ids.length||ids.length>10||ids.some(id=>!uuid(id))||!date(from)||!date(to)||!['subject','periods','subjects','cohort'].includes(mode)||(previousFrom!==undefined&&!date(previousFrom))||(previousTo!==undefined&&!date(previousTo)))return res.status(400).json({message:'Choose valid subject plans, dates and an analysis view.'});
 try{
  const {data,error}=await req.supabase.rpc('my_learning_analytics',{_plans:ids,_from:from,_to:to,_mode:mode,_previous_from:previousFrom||null,_previous_to:previousTo||null}).abortSignal(AbortSignal.timeout(20000));
  if(error){if(sendEntitlementError(error,res))return;const status={'42501':403,'22023':400,PT409:409,PT503:503}[error.code];return status?res.status(status).json({message:error.message}):next(error)}
  res.set('Cache-Control','private, no-store');return res.json(data);
 }catch(error){return next(error)}
}
