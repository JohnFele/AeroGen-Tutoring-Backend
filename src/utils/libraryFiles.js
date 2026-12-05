export const libraryItemId=value=>typeof value==='string'&&/^[a-z0-9][a-z0-9-]{2,79}$/.test(value);
export const libraryAssetId=value=>typeof value==='string'&&/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value);
export function validateLibraryUpload(body){
 const filename=body?.filename,base64=body?.contentBase64;
 if(!body||Object.keys(body).some(key=>!['filename','contentBase64','mimeType'].includes(key))||typeof filename!=='string'||! /^[a-zA-Z0-9][a-zA-Z0-9._ -]{0,115}\.(pdf|txt|md)$/.test(filename)
  ||typeof base64!=='string'||base64.length>6990508||!base64.length||base64.length%4||!/^[A-Za-z0-9+/]*={0,2}$/.test(base64))throw Error('Use a PDF, TXT or Markdown filename and a valid file up to 5 MB.');
 const bytes=Buffer.from(base64,'base64'),mimeType=filename.endsWith('.pdf')?'application/pdf':filename.endsWith('.md')?'text/markdown':'text/plain';
 if(!bytes.length||bytes.length>5242880||bytes.toString('base64')!==base64||body.mimeType&&body.mimeType!==mimeType)throw Error('The file size or type does not match its filename.');
 if(mimeType==='application/pdf'){
  if(!bytes.subarray(0,5).equals(Buffer.from('%PDF-'))||/\/(JavaScript|JS|Launch|EmbeddedFile|OpenAction|RichMedia)\b/i.test(bytes.toString('latin1')))throw Error('Use a standard PDF without scripts, launch actions or embedded files.');
 }else{
  try{const text=new TextDecoder('utf-8',{fatal:true}).decode(bytes);if(text.includes('\0'))throw Error();}catch{throw Error('Text and Markdown attachments must contain valid UTF-8 text.');}
 }
 return{filename,mimeType,bytes};
}
export function libraryMarkdown(item){
 if(item?.kind!=='resource'||!libraryItemId(item.id)||!Array.isArray(item.sections))throw Error('Choose an available resource to download.');
 const reference=item.sourceUrl?`\n\nPublic external reference (publisher terms apply): ${item.sourceUrl}`:'';
 return `# AeroGen Tutoring\n## ${item.title}\n\n${item.description}\n\n${item.sections.map(section=>`### ${section.heading}\n\n${section.body}`).join('\n\n')}${reference}\n\n---\nAeroGen tutor resource library · Editable teaching resource · Revision ${item.version}\n`;
}
