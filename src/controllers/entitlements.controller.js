import { sendEntitlementError } from '../utils/entitlementErrors.js';

const uuid = value => typeof value === 'string' && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value);
async function invoke(req,res,next,name,args) {
  try {
    const {data,error}=await req.supabase.rpc(name,args).abortSignal(AbortSignal.timeout(10000));
    if(error) {
      if(sendEntitlementError(error,res))return;
      const status={'42501':403,'22023':400,PGRST202:503,'42883':503,'42P01':503}[error.code];
      return status ? res.status(status).set('Cache-Control','private, no-store').json({code:status===503?'ENTITLEMENTS_UNAVAILABLE':'ACCESS_DENIED',
        message:status===503?'Feature access could not be verified. Please try again.':error.message}) : next(error);
    }
    res.set('Cache-Control','private, no-store'); res.vary?.('Authorization');
    return res.json(data);
  } catch(error) { return next(error); }
}
export function myEntitlements(req,res,next) {
  if(Object.keys(req.query||{}).length)return res.status(400).json({message:'This endpoint uses your signed-in account.'});
  return invoke(req,res,next,'my_feature_entitlements',{});
}
export function checkEntitlement(req,res,next) {
  const {feature,plan}=req.query||{};
  if(typeof feature!=='string'||!/^[a-z][a-zA-Z.]{2,79}$/.test(feature)||(plan!==undefined&&!uuid(plan))
    ||Object.keys(req.query).some(key=>!['feature','plan'].includes(key)))return res.status(400).json({message:'Choose a valid feature and optional learning plan.'});
  return invoke(req,res,next,'check_my_feature_access',{_feature:feature,_plan:plan||null});
}
