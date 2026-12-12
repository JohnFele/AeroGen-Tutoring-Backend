import test from 'node:test';import assert from 'node:assert/strict';
import {recordOperationalEvent,operationalCounters,requestObservability} from '../src/services/observability.js';
import {accessReconciled,releaseControls} from '../src/controllers/operations.controller.js';
test('Telemetry drops bodies, identities, assessment text and arbitrary labels',()=>{
 const rows=[];recordOperationalEvent('entitlement_denied',{route:'entitlements',status:403,durationMs:12,email:'child@example.test',body:{assessment:'PRIVATE'},ownerId:'SECRET'},row=>rows.push(row));
 assert.deepEqual(JSON.parse(rows[0]),{event:'entitlement_denied',route:'entitlements',status:403,durationMs:12});
 recordOperationalEvent('unknown',{route:'SECRET'},row=>rows.push(row));assert.equal(rows.length,1);assert.ok(operationalCounters().some(row=>row.event==='entitlement_denied'));
 let finish;requestObservability({path:'/api/v1/site/tutors?email=PRIVATE'},{statusCode:200,once:(name,fn)=>{finish=fn}},()=>{});finish();assert.ok(operationalCounters().some(row=>row.route==='discovery'));
});
test('Reconciliation and release APIs reject arbitrary telemetry and malformed controls before RPC',async()=>{
 const res={status(code){this.code=code;return this},json(data){this.data=data;return this},end(){return this}};
 await accessReconciled({body:{reason:'expired',email:'PRIVATE'}},res);assert.equal(res.code,400);
 await releaseControls({method:'PUT',body:{stage:'public',version:1,reason:'A reviewed production rollout.'}},res,()=>assert.fail());assert.equal(res.code,400);
});
