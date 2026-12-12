// Imported before tests. Default release verification must never contact a live service.
import http from 'node:http';import https from 'node:https';import net from 'node:net';import {syncBuiltinESMExports} from 'node:module';
const local=hostname=>['localhost','127.0.0.1','::1','[::1]'].includes(hostname);
const denied=()=>{throw Error('Release verification blocked an external network request. Use an isolated fixture.');};
const fetch=globalThis.fetch;
globalThis.fetch=(input,options)=>{const url=new URL(input instanceof Request?input.url:input);if(!local(url.hostname))return Promise.reject(Error('Release verification blocked external fetch.'));return fetch(input,options)};
for(const module of [http,https])for(const method of ['request','get']){const original=module[method];module[method]=function(input,...args){const host=typeof input==='string'||input instanceof URL?new URL(input).hostname:input?.hostname||input?.host||'localhost';if(!local(host))return denied();return original.call(this,input,...args)}}
const connect=net.Socket.prototype.connect;
net.Socket.prototype.connect=function(...args){const options=Array.isArray(args[0])?args[0][0]:args[0];const host=typeof options==='object'?options?.host:typeof args[1]==='string'?args[1]:'localhost';if(host&&!local(host))return denied();return connect.apply(this,args)};
// dotenv does not overwrite existing values by default. Keep real worker/mail credentials out.
for(const name of ['SUPABASE_SECRET_KEY','SUPABASE_SERVICE_ROLE_KEY','BREVO_API_KEY','SMTP_PASS','SMTP_PASSWORD','EMAIL_PASSWORD'])process.env[name]='';
syncBuiltinESMExports();
