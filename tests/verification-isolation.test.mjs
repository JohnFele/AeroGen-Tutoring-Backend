import test from 'node:test';import assert from 'node:assert/strict';import {spawnSync} from 'node:child_process';
test('Release verifier blocks external fetch, HTTP and sockets while allowing loopback fixtures',()=>{
 const guard=new URL('./helpers/offline-verification.mjs',import.meta.url).href;
 const code=`import assert from 'node:assert/strict';import http from 'node:http';import https from 'node:https';import net from 'node:net';
 assert.equal(process.env.SUPABASE_SECRET_KEY,'');assert.equal(process.env.SMTP_PASSWORD,'');
 await assert.rejects(fetch('https://example.invalid/'),/blocked external fetch/);
 assert.throws(()=>https.request('https://example.invalid/'),/blocked an external/);
 const socket=new net.Socket();assert.throws(()=>socket.connect(443,'example.invalid'),/blocked an external/);socket.destroy();
 const server=http.createServer((req,res)=>res.end('fixture'));await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
 try{assert.equal(await (await fetch('http://127.0.0.1:'+server.address().port)).text(),'fixture')}finally{await new Promise(resolve=>server.close(resolve))}`;
 const result=spawnSync(process.execPath,['--import',guard,'--input-type=module','-e',code],{windowsHide:true,encoding:'utf8',timeout:10000,env:{...process.env,SUPABASE_SECRET_KEY:'fixture-only',SMTP_PASSWORD:'fixture-only'}});
 assert.equal(result.status,0,result.stderr);assert.ifError(result.error);
});
