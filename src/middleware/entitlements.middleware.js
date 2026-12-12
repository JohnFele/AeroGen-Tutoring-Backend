import { sendEntitlementError } from '../utils/entitlementErrors.js';

/** Early API feedback. Database guards remain mandatory for direct RPC calls. */
export const requireFeature = feature => async(req,res,next) => {
  const key=typeof feature==='function'?feature(req):feature;
  if(!key)return next();
  try {
    const {data,error}=await req.supabase.rpc('check_my_feature_access',{_feature:key,_plan:null}).abortSignal(AbortSignal.timeout(10000));
    if(error) {
      if(sendEntitlementError(error,res))return;
      return res.status(503).json({code:'ENTITLEMENTS_UNAVAILABLE',message:'Feature access could not be verified. Please try again.'});
    }
    if(typeof data?.allowed!=='boolean')return res.status(503).json({code:'ENTITLEMENTS_UNAVAILABLE',message:'Feature access could not be verified. Please try again.'});
    if(data.allowed!==true)return res.status(403).set('Cache-Control','private, no-store').json({
      ...data,message:data.releaseStage==='paused'?'This optional feature is temporarily paused for release checks.':data.releaseStage==='pilot'?'This feature is currently limited to pilot accounts.':data?.code==='FEATURE_TIER_REQUIRED'?`${data.requiredTier==='premium'?'Premium':'Pro'} is required for this feature.`
        :data?.code==='TUTOR_APPROVAL_REQUIRED'?'Tutor approval is required to use this feature.':'Complete the required account setup before using this feature.'});
    return next();
  }catch(error){return next(error);}
};
