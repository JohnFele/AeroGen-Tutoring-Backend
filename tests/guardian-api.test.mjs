import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { createGuardianControllers } from '../src/controllers/learnerConsent.controller.js';
const response=()=>({statusCode:200,headers:{},set(k,v){this.headers[k]=v;return this;},status(s){this.statusCode=s;return this;},json(v){this.body=v;return this;}});
const client=fn=>({rpc(name,args){return{abortSignal:async()=>({data:await fn(name,args)})};}});
test('Guardian links use server entropy, hashed storage and fragment delivery, never response tokens',async()=>{
 let digest,delivered;
 const id='a9300000-0000-4000-8000-000000000090';
 const controllers=createGuardianControllers({service:()=>client((name,args)=>{
  if(name==='issue_guardian_link'){digest=args._hash;assert.match(digest,/^[a-f0-9]{64}$/);return{id,email:'guardian@example.test'};}
  assert.equal(name,'record_guardian_delivery');assert.equal(args._sent,true);return null;
 }),send:async(body)=>{delivered=body.message;return{status:202};},config:{NODE_ENV:'test',FRONTEND_ORIGINS_DEV:'http://localhost:5173',BREVO_SENDER_EMAIL:'sender@example.test'}});
 const res=response();
 await controllers.request({body:{email:'guardian@example.test',requestId:id},supabase:client(()=>({request:{id,email:'guardian@example.test'}}))},res,assert.ifError);
 const token=delivered.match(/#token=([\w-]{43})/)[1];
 assert.equal(createHash('sha256').update(token).digest('hex'),digest);
 assert.equal(JSON.stringify(res.body).includes(token),false);
 assert.equal(res.headers['Cache-Control'],'private, no-store');
});
test('Public guardian actions validate token shape and reject arbitrary action/owner fields',async()=>{
 const controllers=createGuardianControllers({service:()=>assert.fail('invalid request reached service')});
 for(const body of [{token:'short',action:'view'},{token:'a'.repeat(43),action:'approve'},{token:'a'.repeat(43),action:'view',studentId:'forged'}]){
  const res=response();await controllers.action({body},res,assert.ifError);assert.equal(res.statusCode,400);
 }
});
test('Public guardian resume has a generic response for non-matching contacts',async()=>{
 const controllers=createGuardianControllers({service:()=>client(()=>null)});
 const res=response();await controllers.resend({body:{requestId:'a9300000-0000-4000-8000-000000000090',email:'unknown@example.test'}},res,assert.ifError);
 assert.equal(res.statusCode,200);assert.match(res.body.message,/If these details match/);
});
