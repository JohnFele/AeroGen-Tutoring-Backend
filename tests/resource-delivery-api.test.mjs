import test from 'node:test';
import assert from 'node:assert/strict';
import {downloadLibraryResource,downloadLibraryAsset,uploadLibraryAsset,makeUploadLibraryAsset,makeDeleteLibraryAsset} from '../src/controllers/resourceDelivery.controller.js';
import {validateLibraryUpload} from '../src/utils/libraryFiles.js';
const res=()=>({statusCode:200,headers:{},status(n){this.statusCode=n;return this},set(values){Object.assign(this.headers,values);return this},vary(){},attachment(name){this.filename=name;return this},type(mime){this.mime=mime;return this},send(body){this.body=body;return this},json(body){this.body=body;return this}});
test('Downloads require fresh user-scoped RPC permission and emit safe noncached attachments',async()=>{
 let storageCalls=0;const request={params:{id:'marketing-kit',asset:crypto.randomUUID()},query:{},supabase:{rpc:()=>({abortSignal:async()=>({error:{code:'42501',message:'Premium required'}})}),storage:{from:()=>{storageCalls++;}}}};
 let response=res();await downloadLibraryResource(request,response,assert.ifError);assert.equal(response.statusCode,403);response=res();await downloadLibraryAsset()(request,response,assert.ifError);assert.equal(response.statusCode,403);assert.equal(storageCalls,0);
 request.supabase.rpc=()=>({abortSignal:async()=>({data:{ownerId:'server',item:{id:'marketing-kit',kind:'resource',title:'Resource',description:'Reviewed text',version:3,sections:[{heading:'Scope',body:'Protected teaching content'}]}}})});
 response=res();await downloadLibraryResource(request,response,assert.ifError);assert.match(response.body,/Protected teaching content/);assert.equal(response.headers['Cache-Control'],'private, no-store');assert.equal(response.headers['X-Content-Type-Options'],'nosniff');assert.equal(response.filename,'aerogen-marketing-kit.md');
 request.query={owner:'other'};response=res();await downloadLibraryResource(request,response,assert.ifError);assert.equal(response.statusCode,400);
});
test('Attachment uploads reject executable/ambiguous files before contacting Storage',async()=>{
 const text=Buffer.from('Safe teaching worksheet').toString('base64');assert.equal(validateLibraryUpload({filename:'worksheet.md',contentBase64:text}).mimeType,'text/markdown');
 for(const body of [{filename:'evil.svg',contentBase64:text},{filename:'../worksheet.txt',contentBase64:text},{filename:'worksheet.txt',contentBase64:'bad%'},{filename:'worksheet.pdf',contentBase64:text},{filename:'script.pdf',contentBase64:Buffer.from('%PDF-1.7 /JavaScript exploit').toString('base64')},{filename:'worksheet.txt',contentBase64:text,bucket:'public'}])assert.throws(()=>validateLibraryUpload(body));
 let calls=0;const response=res();await uploadLibraryAsset({params:{id:'marketing-kit'},body:{filename:'evil.exe',contentBase64:text},supabase:{rpc:()=>{calls++;}}},response,assert.ifError);assert.equal(response.statusCode,400);assert.equal(calls,0);
});
test('Private attachment delivery rechecks permission after fetching bytes and before returning them',async()=>{
 const asset={id:crypto.randomUUID(),bucket:'tutor-library-assets',path:'server-reserved/path',filename:'guide.txt',mimeType:'text/plain',bytes:5};let reads=0,fetches=0;
 const request={params:{id:'marketing-kit',asset:asset.id},query:{},supabase:{rpc:()=>({abortSignal:async()=>++reads===1?{data:asset}:{error:{code:'42501',message:'Access changed'}}})}};
 const factory=()=>({storage:{from:bucket=>({download:async path=>{assert.equal(bucket,asset.bucket);assert.equal(path,asset.path);fetches++;return{data:new Blob(['hello'])};}})}});
 const response=res();await downloadLibraryAsset(false,factory)(request,response,assert.ifError);assert.equal(fetches,1);assert.equal(reads,2);assert.equal(response.statusCode,403);assert.equal(Buffer.isBuffer(response.body),false);
});
test('Staff upload uses only a server-reserved path, and removal tolerates already-removed metadata',async()=>{
 const asset={id:crypto.randomUUID(),bucket:'tutor-library-assets',path:'server-reserved/path',filename:'guide.txt',mimeType:'text/plain',bytes:5},events=[];
 const request={params:{id:'marketing-kit',asset:asset.id},body:{filename:'guide.txt',contentBase64:Buffer.from('hello').toString('base64')},supabase:{rpc:name=>({abortSignal:async()=>{events.push(name);return{data:asset}}})}};
 const factory=()=>({storage:{from:bucket=>({upload:async(path,bytes,options)=>{events.push('upload');assert.equal(bucket,asset.bucket);assert.equal(path,asset.path);assert.equal(bytes.toString(),'hello');assert.equal(options.upsert,false);return{data:{}}},remove:async()=>({data:[]})})}});
 let response=res();await makeUploadLibraryAsset(factory)(request,response,assert.ifError);assert.equal(response.statusCode,201);assert.deepEqual(events,['admin_prepare_library_asset','upload','admin_finish_library_asset']);assert.equal(response.body.asset.path,undefined);
 const {id:assetId,...locator}=asset;
 request.supabase.rpc=(name,args)=>({abortSignal:async()=>{if(name==='read_tutor_library_asset')return{data:locator};assert.equal(args._asset,assetId);return{error:{code:'PT404',message:'Already removed'}};}});response=res();await makeDeleteLibraryAsset(factory)(request,response,assert.ifError);assert.equal(response.body.deletedId,assetId);
});
