import test from 'node:test';
import assert from 'node:assert/strict';
import {libraryHistory} from '../src/controllers/resources.controller.js';
test('History rejects invalid cursors/identities and calls a bounded user-scoped RPC',async()=>{
 let calls=0;const res={code:200,status(n){this.code=n;return this},json(value){this.body=value;return this},set(){return this}};
 const req={params:{id:'assessment-pack'},query:{beforeVersion:'12'},supabase:{rpc:(name,args)=>({abortSignal:async()=>{calls++;assert.equal(name,'admin_tutor_library_history');assert.deepEqual(args,{_id:'assessment-pack',_before:12});return{data:{items:[],nextBeforeVersion:null}}}})}};
 await libraryHistory(req,res,assert.ifError);assert.equal(calls,1);assert.deepEqual(res.body.items,[]);
 for(const query of [{beforeVersion:'0'},{beforeVersion:'1.5'},{beforeVersion:'NaN'},{beforeVersion:'2147483648'},{owner:'another-user'}]){res.code=200;req.query=query;await libraryHistory(req,res,assert.ifError);assert.equal(res.code,400)}assert.equal(calls,1);
});
