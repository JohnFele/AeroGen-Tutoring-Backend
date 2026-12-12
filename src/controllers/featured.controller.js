const uuid=value=>typeof value==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);
const reasons=new Set(['subject_demonstration','curriculum_support','local_availability','underserved_support']);
export function validateFeaturedRequest(body){
 if(!body||typeof body!=='object'||Array.isArray(body)||Object.keys(body).some(key=>!['requestId','version','motivation','reason'].includes(key))||!uuid(body.requestId)||!reasons.has(body.reason)||typeof body.motivation!=='string'||body.motivation.trim().length<20||body.motivation.length>2000||(body.version!==undefined&&body.version!==null&&(!Number.isSafeInteger(body.version)||body.version<1)))throw Error('Choose a selection focus and explain your request in 20–2000 characters.');
 return{_request:body.requestId,_version:body.version??null,_data:{reason:body.reason,motivation:body.motivation.trim()}};
}
export async function myFeaturedStatus(req,res,next){return invoke(req,res,next,'my_featured_status',{})}
export async function saveFeaturedRequest(req,res,next){
 let args;try{args=validateFeaturedRequest(req.body)}catch(error){return res.status(400).json({message:error.message})}
 return invoke(req,res,next,'save_my_featured_request',args);
}
async function invoke(req,res,next,name,args){
 try{
  const{data,error}=await req.supabase.rpc(name,args).abortSignal(AbortSignal.timeout(15000));
  if(error){const status={'42501':403,'22023':400,PT409:409,PT404:404,'23505':409}[error.code];if(status)return res.status(status).json({message:error.code==='23505'?'A request already exists. Reload your current review.':error.message});if(['PGRST202','42883'].includes(error.code))return res.status(503).json({message:'Featured consideration is waiting for its database update.'});throw error}
  res.set('Cache-Control','no-store');return res.json(data);
 }catch(error){return next(error)}
}
