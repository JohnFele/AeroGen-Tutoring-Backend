const uuid=value=>typeof value==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);
const actions=new Set(['nominate','approve','decline','suspend','revoke','restrict','clear_restriction','renew']);
const states=new Set(['all','nominated','active','expiring','expired','suspended','revoked','declined','unselected']);
export function validateFeaturedAction(body){
 if(!body||typeof body!=='object'||Array.isArray(body)||Object.keys(body).some(key=>!['action','data','selectionId','version'].includes(key))||!actions.has(body.action))throw Error('Choose a valid Featured review action.');
 if(!body.data||typeof body.data!=='object'||Array.isArray(body.data)||Object.keys(body.data).some(key=>!['notes','reason','evidence','endsAt','conflictFree','decisionReference','feedbackCode'].includes(key)))throw Error('Provide the review details.');
 if(body.data.feedbackCode!==undefined&&!['selected','profile_evidence','training_updates','availability','selection_capacity','eligibility_review','contact_support','period_ended'].includes(body.data.feedbackCode))throw Error('Choose a safe tutor feedback option.');
 const {notes}=body.data;
 if(typeof notes!=='string'||notes.trim().length<20||notes.length>2000)throw Error('Provide a review rationale of 20–2000 characters.');
 if(['approve','decline','suspend','revoke','renew'].includes(body.action)&&(!uuid(body.selectionId)||!Number.isSafeInteger(body.version)||body.version<1))throw Error('Reload the selection before deciding.');
 if(['approve','renew'].includes(body.action)&&(body.data.conflictFree!==true||!body.data.evidence||typeof body.data.evidence.reference!=='string'||body.data.evidence.reference.trim().length<5||body.data.evidence.reference.length>500||typeof body.data.endsAt!=='string'||!Number.isFinite(Date.parse(body.data.endsAt))))throw Error('Provide a conflict-free declaration, evidence reference and valid end time.');
 return {_action:body.action,_data:body.data,_selection:body.selectionId??null,_version:body.version??null};
}
export async function featuredSelection(req,res,next){
 if(!uuid(req.params.id))return res.status(400).json({message:'Invalid tutor ID.'});
 let args={_before:req.query?.before??null};
 try{if(req.method!=='GET')args=validateFeaturedAction(req.body);else if(args._before!==null&&(typeof args._before!=='string'||!/^\d{1,19}$/.test(args._before)||BigInt(args._before)<1n||BigInt(args._before)>9223372036854775807n))throw Error('Choose a valid history cursor.')}catch(error){return res.status(400).json({message:error.message})}
 return invoke(req,res,next,req.method==='GET'?'admin_featured_review':'admin_featured_decision',{_tutor:req.params.id,...args});
}
async function invoke(req,res,next,name,args){
 try{
  const {data,error}=await req.supabase.rpc(name,args).abortSignal(AbortSignal.timeout(15000));
  if(error){const status={'42501':403,'22023':400,'23514':400,'23505':409,PT404:404,PT409:409}[error.code];if(status)return res.status(status).json({message:error.code==='23505'?'This tutor already has an open Featured review.':error.message});throw error}
  res.set('Cache-Control','no-store');return res.json(data);
 }catch(error){return next(error)}
}
export function featuredReviewQueue(req,res,next){
 const {state='nominated',q='',page='1'}=req.query||{};
 if(!states.has(state)||typeof q!=='string'||q.length>120||typeof page!=='string'||!/^\d{1,5}$/.test(page)||Number(page)<1||Number(page)>10000)return res.status(400).json({message:'Choose a valid review queue, search and page.'});
 return invoke(req,res,next,'admin_featured_queue',{_state:state,_query:q.trim(),_page:Number(page)});
}
