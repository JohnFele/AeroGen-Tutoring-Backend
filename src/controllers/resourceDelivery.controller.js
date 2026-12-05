import {sendEntitlementError} from '../utils/entitlementErrors.js';
import {libraryItemId,libraryAssetId,validateLibraryUpload,libraryMarkdown} from '../utils/libraryFiles.js';
import {createLibraryStorageClient} from '../config/libraryStorage.js';
const invalid=(res,message='Choose a valid library item and attachment.')=>res.status(400).json({message});
const fail=(error,res,next)=>{
 if(sendEntitlementError(error,res))return;
 const status={'42501':403,'22023':400,PT404:404,PT409:409,PT503:503}[error.code];return status?res.status(status).json({message:error.message}):next(error);
};
async function rpc(req,name,args){const {data,error}=await req.supabase.rpc(name,args).abortSignal(AbortSignal.timeout(15000));if(error)throw error;return data;}
async function markRemoved(req,id){try{return await rpc(req,'admin_finish_library_asset',{_asset:id,_remove:true});}catch(error){if(error.code!=='PT404')throw error;}}
function headers(res,filename,mime){res.set({'Cache-Control':'private, no-store','X-Content-Type-Options':'nosniff','Content-Security-Policy':"sandbox; default-src 'none'",'Cross-Origin-Resource-Policy':'same-origin'});res.vary('Authorization');res.attachment(filename);res.type(mime);}
export async function downloadLibraryResource(req,res,next){
 const version=req.query.version==null?null:Number(req.query.version);
 if(!libraryItemId(req.params.id)||version!==null&&(!Number.isSafeInteger(version)||version<1)||Object.keys(req.query).some(key=>key!=='version'))return invalid(res);
 try{const result=await rpc(req,'read_tutor_library_item',{_id:req.params.id,_version:version});if(result.item?.kind!=='resource')return invalid(res,'Choose a resource to download.');headers(res,`aerogen-${req.params.id}.md`,'text/markdown; charset=utf-8');return res.send(libraryMarkdown(result.item));}catch(error){return fail(error,res,next);}
}
export const downloadLibraryAsset=(admin=false,storageFactory=createLibraryStorageClient)=>async(req,res,next)=>{
 if(!libraryItemId(req.params.id)||!libraryAssetId(req.params.asset)||Object.keys(req.query).length)return invalid(res);
 try{
  const asset=await rpc(req,'read_tutor_library_asset',{_item:req.params.id,_asset:req.params.asset,_admin:admin});
  const {data,error}=await storageFactory().storage.from(asset.bucket).download(asset.path);if(error)return res.status(503).json({message:'This attachment could not be retrieved. Retry or contact support.'});
  if(data.size!==asset.bytes||data.size>5242880)return res.status(409).json({message:'The attachment changed. Ask support to review this file.'});
  const current=await rpc(req,'read_tutor_library_asset',{_item:req.params.id,_asset:req.params.asset,_admin:admin});
  if(current.path!==asset.path||current.bytes!==asset.bytes||current.mimeType!==asset.mimeType)return res.status(409).json({message:'The attachment changed. Refresh the library before downloading.'});
  headers(res,asset.filename,asset.mimeType);return res.send(Buffer.from(await data.arrayBuffer()));
 }catch(error){return fail(error,res,next);}
};
export const makeUploadLibraryAsset=(storageFactory=createLibraryStorageClient)=>async(req,res,next)=>{
 if(!libraryItemId(req.params.id))return invalid(res);
 let file,asset,storage;
 try{file=validateLibraryUpload(req.body);}catch(error){return invalid(res,error.message);}
 try{
  asset=await rpc(req,'admin_prepare_library_asset',{_item:req.params.id,_filename:file.filename,_mime:file.mimeType,_bytes:file.bytes.length});
  storage=storageFactory().storage;
  const {error}=await storage.from(asset.bucket).upload(asset.path,file.bytes,{contentType:file.mimeType,cacheControl:'0',upsert:false});if(error)throw Object.assign(Error('The attachment could not be uploaded. Please retry.'),{code:'PT409'});
  const saved=await rpc(req,'admin_finish_library_asset',{_asset:asset.id,_remove:false});res.set('Cache-Control','no-store');return res.status(201).json({asset:{id:saved.id,filename:saved.filename,mimeType:saved.mimeType,bytes:saved.bytes}});
 }catch(error){
  if(asset){try{await markRemoved(req,asset.id);if(storage)await storage.from(asset.bucket).remove([asset.path]);await markRemoved(req,asset.id);}catch{console.warn(JSON.stringify({event:'library_asset_cleanup_pending',assetId:asset.id,itemId:req.params.id}));}}
  return fail(error,res,next);
 }
};
export const uploadLibraryAsset=makeUploadLibraryAsset();
export const makeDeleteLibraryAsset=(storageFactory=createLibraryStorageClient)=>async(req,res,next)=>{
 if(!libraryItemId(req.params.id)||!libraryAssetId(req.params.asset))return invalid(res);
 try{
  const asset=await rpc(req,'read_tutor_library_asset',{_item:req.params.id,_asset:req.params.asset,_admin:true});
  await markRemoved(req,req.params.asset);
  const {error}=await storageFactory().storage.from(asset.bucket).remove([asset.path]);if(error)return res.status(502).json({message:'The attachment is hidden, but file cleanup failed. Retry removal.'});
  await markRemoved(req,req.params.asset);return res.json({deletedId:req.params.asset});
 }catch(error){return fail(error,res,next);}
};
export const deleteLibraryAsset=makeDeleteLibraryAsset();
