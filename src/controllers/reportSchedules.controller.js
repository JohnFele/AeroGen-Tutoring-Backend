import {sendEntitlementError} from '../utils/entitlementErrors.js';
import {renderLearningPdfAsync} from '../services/reports/renderWorker.js';
import {sendPrivatePdf} from '../services/reports/sendPdf.js';
const uuid=value=>typeof value==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value);
const object=value=>value&&typeof value==='object'&&!Array.isArray(value);
const rpc=async(req,name,args)=>{const {data,error}=await req.supabase.rpc(name,args).abortSignal(AbortSignal.timeout(20000));if(error)throw error;return data};
function failure(error,res,next){
 if(sendEntitlementError(error,res))return;
 const status={'42501':403,'22023':400,PT404:404,PT409:409,PT503:503}[error.code];return status?res.status(status).json({message:error.message}):next(error);
}
export async function reportSchedules(req,res,next){
 const {plan,page='1',report}=req.query;
 if(Object.keys(req.query).some(key=>!['plan','page','report'].includes(key))||(plan!==undefined&&!uuid(plan))||(report!==undefined&&!uuid(report))||!/^\d{1,5}$/.test(page)||Number(page)<1||Number(page)>10000)return res.status(400).json({message:'Choose a valid report page.'});
 try{const data=await rpc(req,'my_report_schedules',{_plan:plan||null,_page:Number(page),_report:report||null});res.set('Cache-Control','private, no-store');return res.json(data)}catch(error){return failure(error,res,next)}
}
export async function changeReportSchedule(req,res,next){
 const {planId,action,version=null,data={}}=req.body||{};
 if(!object(req.body)||Object.keys(req.body).some(key=>!['planId','action','version','data'].includes(key))||Object.keys(req.query||{}).length||!uuid(planId)||!['save','pause','resume','retry'].includes(action)||version!==null&&(!Number.isInteger(version)||version<1||version>=2147483647)||!object(data))return res.status(400).json({message:'Check the report schedule fields.'});
 try{const saved=await rpc(req,'change_my_report_schedule',{_plan:planId,_action:action,_version:version,_data:data});res.set('Cache-Control','private, no-store');return res.json(saved)}catch(error){return failure(error,res,next)}
}
export const createScheduledReportDownload=(render=renderLearningPdfAsync)=>async(req,res,next)=>{
 if(!uuid(req.params.report)||Object.keys(req.query||{}).length||req.body&&Object.keys(req.body).length)return res.status(400).json({message:'Choose a valid saved report.'});
 try{
  const args={_report:req.params.report},saved=await rpc(req,'read_my_scheduled_report',args),pdf=await render(saved.snapshot),permission=await rpc(req,'check_scheduled_report_access',args);
  if(permission.ownerId!==saved.ownerId||permission.planVersion!==saved.planVersion)return res.status(409).json({message:'Access or the current plan changed. Reopen this report and retry.'});
  return sendPrivatePdf(res,saved.snapshot.reportId,pdf);
 }catch(error){return failure(error,res,next)}
};
export const downloadScheduledReport=createScheduledReportDownload();
