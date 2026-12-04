import { isBookingSchemaUnavailable } from '../utils/bookingSchema.js';
import { sendEntitlementError } from '../utils/entitlementErrors.js';

const uuid = value => typeof value === 'string' && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value);
const actions = new Set([
  'enable','startPlan','startPersonalPlan','linkPersonalPlan','requestPersonalPlanAccess','approveAccess','declineAccess','revokeAccess','saveGoal','approveGoal','confirmGoal',
  'goalStatus','scheduleReview','assessment','verifyAssessment','correctAssessment','submitEvidence',
  'checkIn','reviewEvidence','addActivity','toggleActivity','feedback','reflection','planStatus','restoreGoals',
]);
const invalid = res => res.status(400).json({ message: 'Check the learning form and try again.' });

async function rpc(req, res, next, name, args) {
  try {
    const { data, error } = await req.supabase.rpc(name, args).abortSignal(AbortSignal.timeout(15000));
    if (error) {
      if(sendEntitlementError(error,res))return;
      if (isBookingSchemaUnavailable(error)) return res.status(503).json({ message: 'Learning progress is temporarily unavailable.' });
      const status = { '42501':403, '22023':400, PT404:404, PT409:409, PT429:429, PT503:503 }[error.code];
      return status ? res.status(status).json({ message: error.message }) : next(error);
    }
    res.set('Cache-Control','private, no-store');
    return res.json(data);
  } catch (error) { return next(error); }
}

export function learningProgress(req,res,next) {
  if (req.params.plan && !uuid(req.params.plan)) return invalid(res);
  return rpc(req,res,next,'my_learning_progress',{ _plan: req.params.plan || null });
}

export function personalLearningOptions(req,res,next){
  if(Object.keys(req.query).length)return invalid(res);
  return rpc(req,res,next,'my_personal_learning_options',{});
}
export function personalPlanLinkOptions(req,res,next){
  if(!uuid(req.params.plan)||Object.keys(req.query).length)return invalid(res);
  return rpc(req,res,next,'my_personal_plan_link_options',{_plan:req.params.plan});
}

export function markLearningTutorialSeen(req,res,next) {
  if(req.body?.event!==undefined){
    const {event,version,requestId,planId,goalId}=req.body;
    if(!['begin','pause','resume','replay','openPlan','savedGoal','chooseGoal','viewGoal','viewEvidence','savedEvidence','savedNote'].includes(event)
      ||!Number.isInteger(version)||version<0||version>2147483646||!uuid(requestId)||(planId!=null&&!uuid(planId))||(goalId!=null&&!uuid(goalId))
      ||Object.keys(req.body).some(key=>!['event','version','requestId','planId','goalId'].includes(key)))return invalid(res);
    return rpc(req,res,next,'save_my_learning_tutorial',{_event:event,_version:version,_request:requestId,_plan:planId||null,_goal:goalId||null});
  }
  return rpc(req,res,next,'mark_learning_tutorial_seen',{});
}
export function learningTutorial(req,res,next){
  if(Object.keys(req.query||{}).length)return invalid(res);
  return rpc(req,res,next,'my_learning_tutorial',{});
}

export function learnerAgeProfile(req,res,next) {
  if (req.method === 'GET') return rpc(req,res,next,'my_learner_age_profile',{});
  const birthDate = req.body?.birthDate;
  if (typeof birthDate !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(birthDate)
    || !Number.isFinite(Date.parse(birthDate)) || new Date(birthDate).toISOString().slice(0,10) !== birthDate) {
    return res.status(400).json({ message:'Enter a valid date of birth.' });
  }
  return rpc(req,res,next,'save_my_learner_age_profile',{ _birth_date:birthDate });
}

export function learningAction(req,res,next) {
  const { action,planId,version,requestId,data } = req.body || {};
  if (!actions.has(action) || !uuid(requestId) || !data || typeof data !== 'object' || Array.isArray(data)
    || (!['enable','startPlan','startPersonalPlan','requestPersonalPlanAccess'].includes(action) && (!uuid(planId) || !Number.isInteger(version) || version < 1 || version > 2147483647))) {
    return invalid(res);
  }
  return rpc(req,res,next,'apply_learning_action',{
    _action: action,_plan: planId || null,_version: version || null,_request: requestId,_data: data,
  });
}

export function learningHistory(req,res,next) {
  const page = Number(req.query.page ?? 1);
  if (!uuid(req.params.plan) || !Number.isInteger(page) || page < 1 || page > 10000) return invalid(res);
  return rpc(req,res,next,'my_learning_history',{ _plan:req.params.plan,_page:page });
}

export function learningRetention(req,res,next){
 const target=req.method==='GET'?req.query.targetPlanId:req.body?.targetPlanId;
 if(target!==undefined&&(typeof target!=='string'||target.length<1||target.length>120))return invalid(res);
 if(req.method==='GET'){
  if(Object.keys(req.query).some(key=>key!=='targetPlanId'))return invalid(res);
  return rpc(req,res,next,'my_learning_retention',{_target:target||null});
 }
 const{planIds,goalIds,version}=req.body||{};
 if(!Array.isArray(planIds)||planIds.length>15||!planIds.every(uuid)||new Set(planIds).size!==planIds.length
  ||!Array.isArray(goalIds)||goalIds.length>60||!goalIds.every(uuid)||new Set(goalIds).size!==goalIds.length
  ||!Number.isInteger(version)||version<0||Object.keys(req.body).some(key=>!['targetPlanId','planIds','goalIds','version'].includes(key)))return invalid(res);
 return rpc(req,res,next,'save_my_learning_retention',{_target:target||null,_plans:planIds,_goals:goalIds,_version:version});
}

export function learningClearance(req,res,next) {
  const action = req.method === 'GET' ? 'view' : req.body?.action;
  const reference = req.body?.reference;
  if (!uuid(req.params.id) || !['view','approve','revoke'].includes(action)
    || (action === 'approve' && (typeof reference !== 'string' || reference.trim().length < 4 || reference.length > 120))) {
    return invalid(res);
  }
  return rpc(req,res,next,'manage_learning_clearance',{ _student:req.params.id,_action:action,_reference:reference || null });
}
