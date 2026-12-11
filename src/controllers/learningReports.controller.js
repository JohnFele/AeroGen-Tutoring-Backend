import {renderLearningPdfAsync} from '../services/reports/renderWorker.js';
import {sendEntitlementError} from '../utils/entitlementErrors.js';
import {sendPrivatePdf} from '../services/reports/sendPdf.js';
const uuid=value=>typeof value==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value);
const date=value=>typeof value==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(value)&&Number.isFinite(Date.parse(value+'T00:00:00Z'))&&new Date(value+'T00:00:00Z').toISOString().slice(0,10)===value;
export const createLearningReport=(render=renderLearningPdfAsync)=>async(req,res,next)=>{
 const {from,to,mode='monthly'}=req.body||{};
 if(!uuid(req.params.plan)||!date(from)||!date(to)||!['monthly','custom'].includes(mode)||!req.body||Object.keys(req.query||{}).length||Object.keys(req.body).some(key=>!['from','to','mode'].includes(key)))return res.status(400).json({message:'Choose a valid report period.'});
 const args={_plan:req.params.plan,_from:from,_to:to,_mode:mode};
 const rpc=async name=>{const {data,error}=await req.supabase.rpc(name,args).abortSignal(AbortSignal.timeout(20000));if(error)throw error;return data};
 try{
  const snapshot=await rpc('my_learning_report'),pdf=await render(snapshot),permission=await rpc('check_learning_report_access');
  if(permission.ownerId!==snapshot.recipientId||permission.planVersion!==snapshot.plan.version)return res.status(409).json({message:'The plan or signed-in account changed. Generate a new report.'});
  return sendPrivatePdf(res,snapshot.reportId,pdf);
 }catch(error){if(sendEntitlementError(error,res))return;const status={'42501':403,'22023':400,PT404:404,PT409:409,PT503:503}[error.code];return status?res.status(status).json({message:error.message}):next(error)}
};
export const downloadLearningReport=createLearningReport();
