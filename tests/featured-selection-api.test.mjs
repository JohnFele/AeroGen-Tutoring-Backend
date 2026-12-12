import test from 'node:test';
import assert from 'node:assert/strict';
import {featuredSelection,featuredReviewQueue,validateFeaturedAction} from '../src/controllers/featuredSelection.controller.js';
import {listAdminTutors} from '../src/controllers/tutorAdmin.controller.js';
const id='a9300000-0000-4000-8000-000000000003';
const notes='Reviewed the subject profile demonstration.';
const response=()=>({status(code){this.statusCode=code;return this},json(body){this.body=body;return this},set(){return this}});
test('Featured API validates IDs and review payload before database execution',async()=>{
 for(const body of [{action:'approve',data:{notes}}, {action:'nominate',data:{notes:'Short'}},{action:'revoke',data:{notes},selectionId:id,version:0},{action:'nominate',data:{notes},bypass:true}])assert.throws(()=>validateFeaturedAction(body));
 const res=response();await featuredSelection({params:{id:'bad'},method:'GET'},res,error=>{throw error});assert.equal(res.statusCode,400);
});
test('Featured API forwards guarded reads and decisions without a privileged client',async()=>{
 const calls=[];const req={params:{id},method:'POST',body:{action:'nominate',data:{notes,reason:'curriculum_support'}},supabase:{rpc(name,args){calls.push([name,args]);return{abortSignal:async()=>({data:{selections:[]}})}}}};
 const res=response();await featuredSelection(req,res,error=>{throw error});assert.equal(calls[0][0],'admin_featured_decision');assert.equal(calls[0][1]._tutor,id);assert.equal(calls[0][1]._action,'nominate');assert.deepEqual(res.body,{selections:[]});
 req.method='GET';await featuredSelection(req,response(),error=>{throw error});assert.equal(calls[1][0],'admin_featured_review');assert.equal(calls[1][1]._before,null);
});
test('Featured queue validates bounded paging and history cursors',async()=>{
 for(const query of [{state:'unknown'},{page:'0'},{page:'10001'},{q:'x'.repeat(121)}]){const res=response();await featuredReviewQueue({query},res,error=>{throw error});assert.equal(res.statusCode,400)}
 const calls=[];const supabase={rpc:(name,args)=>{calls.push([name,args]);return{abortSignal:async()=>({data:{items:[]}})}}};
 await featuredReviewQueue({query:{state:'expiring',q:' Tutor ',page:'2'},supabase},response(),error=>{throw error});assert.deepEqual(calls[0],['admin_featured_queue',{_state:'expiring',_query:'Tutor',_page:2}]);
 for(const before of ['0','-1','1.5','9223372036854775808']){const res=response();await featuredSelection({method:'GET',params:{id},query:{before}},res,error=>{throw error});assert.equal(res.statusCode,400)}
});
test('Featured API reports permission, validation and conflict failures honestly',async()=>{
 for(const [code,status] of [['42501',403],['22023',400],['PT404',404],['PT409',409],['23505',409]]){
  const res=response();await featuredSelection({params:{id},method:'GET',supabase:{rpc:()=>({abortSignal:async()=>({error:{code,message:'Review failed'}})})}},res,error=>{throw error});assert.equal(res.statusCode,status);
 }
});
test('Admin tutor lists use the canonical directory status rather than legacy flags',async()=>{
 const res=response();const tables={tutor_profiles:[{user_id:id,is_featured:true},{user_id:'other',is_featured:false}],tutor_directory:[{id:'other',is_featured:true}]};
 await listAdminTutors({supabase:{from(table){return{select(){return this},is(){return this},order(){return this},range(){return this},abortSignal:async()=>({data:tables[table]})}}}},res,error=>{throw error});
 assert.equal(res.body.tutors[0].is_featured,false);assert.equal(res.body.tutors[1].is_featured,true);
});
