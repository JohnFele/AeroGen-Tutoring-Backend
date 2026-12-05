import { isBookingSchemaUnavailable } from '../utils/bookingSchema.js';
import { sendEntitlementError } from '../utils/entitlementErrors.js';

const uuid = value => typeof value === 'string' && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value);
const actions = new Set([
  'enable','startPlan','startPersonalPlan','linkPersonalPlan','requestPersonalPlanAccess','approveAccess','declineAccess','revokeAccess','saveGoal','approveGoal','confirmGoal',
  'goalStatus','scheduleReview','assessment','verifyAssessment','correctAssessment','submitEvidence',
  'checkIn','reviewEvidence','addActivity','toggleActivity','feedback','reflection','planStatus','restoreGoals',
]);
const invalid = res => res.status(400).json({ message: 'Check the learning form and try again.' });

async function rpc(req, res, next, name, args, timeout=15000) {
  try {
    const { data, error } = await req.supabase.rpc(name, args).abortSignal(AbortSignal.timeout(timeout));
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

export function studyChecklist(req,res,next){
  if(req.method==='GET'){
    const page=Number(req.query.page??1),status=req.query.status??'open';
    if(!Number.isInteger(page)||page<1||page>10000||!['open','completed','archived','all'].includes(status)||Object.keys(req.query).some(key=>!['page','status'].includes(key)))return invalid(res);
    return rpc(req,res,next,'my_study_checklist',{_status:status,_page:page});
  }
  const {action,itemId=null,version=null,requestId,data={}}=req.body||{};
  if(!['create','edit','complete','reopen','archive','restore'].includes(action)||!uuid(requestId)
    ||(action==='create'?(itemId!==null||version!==null):(!uuid(itemId)||!Number.isInteger(version)||version<1||version>=2147483647))
    ||!data||typeof data!=='object'||Array.isArray(data)||Object.keys(req.body).some(key=>!['action','itemId','version','requestId','data'].includes(key)))return invalid(res);
  return rpc(req,res,next,'change_my_study_checklist',{_action:action,_item:itemId,_version:version,_request:requestId,_data:data});
}

export function examPlanner(req,res,next){
  if(req.method==='GET'){
    const page=Number(req.query.page??1),status=req.query.status??(req.params?.exam?'all':'active');
    if(!Number.isInteger(page)||page<1||page>10000||!['active','archived','all'].includes(status)||(req.params?.exam&&!uuid(req.params.exam))||Object.keys(req.query).some(key=>!['page','status'].includes(key)))return invalid(res);
    return rpc(req,res,next,'my_exam_planner',{_status:status,_page:page,_exam:req.params?.exam||null});
  }
  const {action,examId=null,version=null,requestId,data={}}=req.body||{};
  if(!['create','edit','archive','restore'].includes(action)||!uuid(requestId)
    ||(action==='create'?(examId!==null||version!==null):(!uuid(examId)||!Number.isInteger(version)||version<1||version>=2147483647))
    ||!data||typeof data!=='object'||Array.isArray(data)||Object.keys(req.body).some(key=>!['action','examId','version','requestId','data'].includes(key)))return invalid(res);
  return rpc(req,res,next,'change_my_exam_planner',{_action:action,_exam:examId,_version:version,_request:requestId,_data:data});
}
export function previewExamSchedule(req,res,next){
  const {examId=null,data,suggest=true}=req.body||{};
  if((examId!==null&&!uuid(examId))||typeof suggest!=='boolean'||!data||typeof data!=='object'||Array.isArray(data)||Object.keys(req.body).some(key=>!['examId','data','suggest'].includes(key)))return invalid(res);
  return rpc(req,res,next,'preview_my_exam_schedule',{_exam:examId,_data:data,_suggest:suggest});
}

export function tutorTemplates(req,res,next){
  if(req.method==='GET'){
    const page=Number(req.query.page??1),status=req.query.status??'all';
    if(!Number.isInteger(page)||page<1||page>10000||!['all','active','excess'].includes(status)||Object.keys(req.query).some(key=>!['page','status'].includes(key)))return invalid(res);
    return rpc(req,res,next,'my_tutor_templates',{_status:status,_page:page});
  }
  const {action,templateId=null,version=null,requestId,data={}}=req.body||{};
  if(!['create','edit','duplicate','prioritize','delete'].includes(action)||!uuid(requestId)
    ||(action==='create'?(templateId!==null||version!==null):(!uuid(templateId)||!Number.isInteger(version)||version<1||version>=2147483647))
    ||!data||typeof data!=='object'||Array.isArray(data)||Object.keys(req.body).some(key=>!['action','templateId','version','requestId','data'].includes(key)))return invalid(res);
  return rpc(req,res,next,'change_my_tutor_template',{_action:action,_id:templateId,_version:version,_request:requestId,_data:data});
}
export function previewTutorTemplate(req,res,next){
  const {templateId,planId}=req.body||{};
  if(!uuid(templateId)||!uuid(planId)||Object.keys(req.body).some(key=>!['templateId','planId'].includes(key)))return invalid(res);
  return rpc(req,res,next,'preview_my_tutor_template',{_id:templateId,_plan:planId});
}
export function applyTutorTemplate(req,res,next){
  const {templateId,templateVersion,planId,planVersion,requestId,data}=req.body||{};
  if(!uuid(templateId)||!uuid(planId)||!uuid(requestId)||![templateVersion,planVersion].every(n=>Number.isInteger(n)&&n>0&&n<2147483647)
    ||!data||typeof data!=='object'||Array.isArray(data)||Object.keys(req.body).some(key=>!['templateId','templateVersion','planId','planVersion','requestId','data'].includes(key)))return invalid(res);
  return rpc(req,res,next,'apply_my_tutor_template',{_id:templateId,_template_version:templateVersion,_plan:planId,_plan_version:planVersion,_request:requestId,_data:data});
}

const validBulkList=items=>Array.isArray(items)&&items.length>0&&items.length<=20;
const validVersion=value=>Number.isInteger(value)&&value>0&&value<2147483647;
export function previewBulkTemplates(req,res,next){
  const {templateId,planIds}=req.body||{};
  if(!uuid(templateId)||!validBulkList(planIds)||!planIds.every(uuid)||new Set(planIds).size!==planIds.length||Object.keys(req.body).some(key=>!['templateId','planIds'].includes(key)))return invalid(res);
  return rpc(req,res,next,'preview_my_bulk_templates',{_id:templateId,_plans:planIds},55000);
}
export function applyBulkTemplates(req,res,next){
  const {templateId,templateVersion,items}=req.body||{};
  if(!uuid(templateId)||!validVersion(templateVersion)||!validBulkList(items)||Object.keys(req.body).some(key=>!['templateId','templateVersion','items'].includes(key))
    ||items.some(item=>!item||!uuid(item.planId)||!uuid(item.requestId)||!validVersion(item.planVersion)||!item.data||typeof item.data!=='object'||Array.isArray(item.data)||Object.keys(item).some(key=>!['planId','planVersion','requestId','data'].includes(key)))
    ||new Set(items.map(item=>item.planId)).size!==items.length||new Set(items.map(item=>item.requestId)).size!==items.length)return invalid(res);
  return rpc(req,res,next,'apply_my_bulk_templates',{_id:templateId,_template_version:templateVersion,_items:items},55000);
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
