import {sendEntitlementError} from '../utils/entitlementErrors.js';
const uuid=value=>typeof value==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value);
export async function startFeatureTrial(req,res,next){
 const body=req.body||{};
 if(!uuid(body.requestId)||Object.keys(body).some(key=>key!=='requestId'))return res.status(400).json({message:'Use a valid trial request for your signed-in account.'});
 try{
  const{data,error}=await req.supabase.rpc('start_my_feature_trial',{_request:body.requestId}).abortSignal(AbortSignal.timeout(15000));
  if(error){
   if(sendEntitlementError(error,res))return;
   const status={'42501':403,'22023':400,PT409:409,PT503:503,PGRST202:503}[error.code];
   return status?res.status(status).json({message:status===503?'Trial access is temporarily unavailable. Please try again.':error.message}):next(error);
  }
  res.set('Cache-Control','private, no-store');return res.json(data);
 }catch(error){return next(error)}
}
