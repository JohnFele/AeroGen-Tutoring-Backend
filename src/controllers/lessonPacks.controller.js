const uuid=value=>typeof value==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value);
const fields=(body,allowed)=>Object.keys(body||{}).every(key=>allowed.includes(key));
const terms=body=>['online','in-person'].includes(body.mode)&&[30,60,90,120].includes(body.duration)&&[4,8].includes(body.quantity);
function route(name,validate){return async(req,res,next)=>{
 const args=validate(req.body||{},req.params||{});if(args===null)return res.status(400).json({message:'Check the tutor, pack terms and confirmation details.'});
 try{const {data,error}=await req.supabase.rpc(name,args).abortSignal(AbortSignal.timeout(15000));
  if(error){const status={'42501':403,'22023':400,PT404:404,PT409:409,PT429:429,PT503:503}[error.code];return status?res.status(status).json({message:error.message}):next(error)}
  return res.set('Cache-Control','private, no-store').json(data);
 }catch(error){return next(error)}
}}
export const myPacks=route('my_lesson_packs',()=>({}));
export const applyPack=route('apply_tutor_lesson_pack',(body,params)=>fields(body,['packId'])&&uuid(params.id)&&uuid(body.packId)?{_booking:params.id,_pack:body.packId}:null);
export const packRules=route('my_tutor_pack_rules',()=>({}));
export const savePackRule=route('save_tutor_pack_rule',body=>fields(body,['mode','duration','quantity','discountBps','enabled'])&&terms(body)&&Number.isInteger(body.discountBps)&&body.discountBps>=0&&body.discountBps<=3000&&typeof body.enabled==='boolean'?{_mode:body.mode,_duration:body.duration,_quantity:body.quantity,_discount:body.discountBps,_enabled:body.enabled}:null);
export const quotePack=route('quote_tutor_lesson_pack',body=>fields(body,['tutorId','mode','duration','quantity'])&&uuid(body.tutorId)&&terms(body)?{_tutor:body.tutorId,_mode:body.mode,_duration:body.duration,_quantity:body.quantity}:null);
export const confirmPack=route('confirm_tutor_lesson_pack',body=>fields(body,['quoteId','requestId'])&&uuid(body.quoteId)&&uuid(body.requestId)?{_quote:body.quoteId,_request:body.requestId}:null);
export const refundPack=route('refund_tutor_lesson_pack',(body,params)=>fields(body,['requestId','expectedUnits'])&&uuid(params.id)&&uuid(body.requestId)&&Number.isInteger(body.expectedUnits)&&body.expectedUnits>=1&&body.expectedUnits<=8?{_pack:params.id,_request:body.requestId,_expected_units:body.expectedUnits}:null);
