import test from 'node:test';import assert from 'node:assert/strict';
import {reportSchedules,changeReportSchedule,createScheduledReportDownload} from '../src/controllers/reportSchedules.controller.js';
const id='b2900000-0000-4000-8000-000000000001';
const response=()=>({headers:{},set(v){Object.assign(this.headers,v);return this},vary(){return this},attachment(v){this.filename=v;return this},type(v){this.mime=v;return this},status(v){this.statusCode=v;return this},json(v){this.body=v;return this},send(v){this.bytes=v;return this}});
test('Schedule endpoints reject unknown recipients, invalid versions and paging',async()=>{
 for(const body of [{planId:id,action:'save',version:0,data:{}},{planId:id,action:'save',data:{},ownerId:id}]){const res=response();await changeReportSchedule({body,query:{}},res,e=>{throw e});assert.equal(res.statusCode,400)}
 const res=response();await reportSchedules({query:{page:'0'}},res,e=>{throw e});assert.equal(res.statusCode,400);
});
test('Saved report download uses its stored snapshot and rechecks current access after rendering',async()=>{
 let phase=0;const snapshot={reportId:id,recipientId:id,plan:{id,version:1}};
 const request={params:{report:id},query:{},body:{},supabase:{rpc:()=>({abortSignal:async()=>({data:++phase%2?{snapshot,ownerId:id,planVersion:7}:{ownerId:id,planVersion:7}})})}};
 const handler=createScheduledReportDownload(async report=>{assert.equal(report,snapshot);return Buffer.from('%PDF-1.7')});const res=response();await handler(request,res,e=>{throw e});assert.equal(res.mime,'application/pdf');assert.equal(res.bytes.toString(),'%PDF-1.7');assert.equal(res.headers['Cache-Control'],'private, no-store');
 phase=0;request.supabase.rpc=()=>({abortSignal:async()=>++phase===1?{data:{snapshot,ownerId:id,planVersion:7}}:{error:{code:'42501',message:'Access withdrawn'}}});const revoked=response();await handler(request,revoked,e=>{throw e});assert.equal(revoked.statusCode,403);assert.equal(revoked.bytes,undefined);
});
