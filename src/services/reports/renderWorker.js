import {Worker} from 'node:worker_threads';
let active=0;
export function renderLearningPdfAsync(snapshot){
 if(active>=2)return Promise.reject(Object.assign(Error('Reports are busy. Please retry shortly.'),{code:'PT503'}));
 active++;
 return new Promise((resolve,reject)=>{
  let worker,timer,settled=false;
  const finish=(error,bytes)=>{if(settled)return;settled=true;active--;clearTimeout(timer);void worker?.terminate();error?reject(error):resolve(bytes)};
  try{
   worker=new Worker(new URL('./learningPdf.worker.js',import.meta.url),{workerData:snapshot,resourceLimits:{maxOldGenerationSizeMb:128}});
   timer=setTimeout(()=>finish(Object.assign(Error('The report took too long. Choose a shorter period or retry.'),{code:'PT503'})),20000);
   worker.once('message',message=>message.bytes?finish(null,Buffer.from(message.bytes)):finish(Object.assign(Error(message.error==='REPORT_TOO_LARGE'?'Choose a shorter reporting period.':'The PDF could not be prepared. Please retry.'),{code:message.error==='REPORT_TOO_LARGE'?'22023':'PT503'})));
   worker.once('error',()=>finish(Object.assign(Error('The PDF could not be prepared. Please retry.'),{code:'PT503'})));
   worker.once('exit',()=>{if(!settled)finish(Object.assign(Error('The PDF could not be prepared. Please retry.'),{code:'PT503'}))});
  }catch{finish(Object.assign(Error('The PDF could not be prepared. Please retry.'),{code:'PT503'}))}
 });
}
