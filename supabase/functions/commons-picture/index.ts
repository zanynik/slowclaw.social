// The painted pictures of published picture stories. A drawing is text and stands in the piece itself; a painted one is a
// JPEG, and the piece only names it by its SHA-256 (<image href="picture:…">, 20261231030000_painted_pictures.sql).
//   POST /commons-picture                        the owner's app sends one, just before it publishes the story
//   GET  /commons-picture/<piece id>/<hash>.jpg  sends anyone on to it, while that piece is live and shows it
// The files lie in the owner's folder of the private bucket, so they go when the account is deleted.
import {admin,optional,Problem,rpc,user} from '../_shared/http.ts';
import {base64,mayShow} from '../_shared/look.ts';
const BUCKET='slowclaw-works',MAX=1_500_000;
const json=(value:unknown,status=200)=>new Response(JSON.stringify(value),{status,headers:{'Content-Type':'application/json','Cache-Control':'no-store'}});

export async function read(req:Request,max:number){
 if(Number(req.headers.get('content-length')||0)>max)throw new Problem('REQUEST_TOO_LARGE',413);
 if(!req.body)throw new Problem('EMPTY_REQUEST');
 const reader=req.body.getReader(),chunks:Uint8Array[]=[];let size=0;
 for(;;){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>max){await reader.cancel();throw new Problem('REQUEST_TOO_LARGE',413);}chunks.push(value);}
 const bytes=new Uint8Array(size);let at=0;for(const c of chunks){bytes.set(c,at);at+=c.length;}
 return bytes;
}
export const isJpeg=(b:Uint8Array)=>b.length>100&&b[0]===0xff&&b[1]===0xd8&&b[2]===0xff&&b[b.length-2]===0xff&&b[b.length-1]===0xd9;

async function store(req:Request){
 const db=admin(),uid=await user(req,db);
 // Before the body is read, so that nobody can make the function take in files for nothing.
 if(!await rpc<boolean>(db,'commons_picture_take',{p_user:uid}))throw new Problem('TOO_MANY',429);
 const bytes=await read(req,MAX);
 if(!isJpeg(bytes))throw new Problem('NOT_A_JPEG');
 const hash=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)),x=>x.toString(16).padStart(2,'0')).join('');
 const path=`${uid}/pictures/${hash}.jpg`;
 // Whatever lies there was looked at when it came in, so it is there only when it may be public. Sending it again costs nothing.
 const {data:there}=await db.storage.from(BUCKET).exists(path);
 if(there)return json({hash});
 const key=Deno.env.get('OPENROUTER_API_KEY')?.trim();
 if(!key)throw new Problem('CHECK_FAILED',503);
 // At most 30 checks a day, words included, so that nobody can have pictures looked at for nothing.
 const may=await rpc<string>(db,'commons_check_take',{p_user:uid});
 if(may!=='OK')throw new Problem(may,may==='TOO_MANY'?429:403);
 const spent=(prompt:number,completion:number,cost:number)=>db.rpc('sealed_ai_record',{p_user:uid,p_prompt:prompt,p_completion:completion,p_cost:cost,p_search:false});
 if(!await mayShow(key,base64(bytes),spent))throw new Problem('PICTURE_REFUSED',422);
 const {error}=await db.storage.from(BUCKET).upload(path,new Blob([bytes],{type:'image/jpeg'}),{contentType:'image/jpeg',upsert:true});
 if(error)throw new Problem('STORAGE_FAILED',503);
 return json({hash});
}
async function show(req:Request){
 const m=new URL(req.url).pathname.match(/\/([a-z0-9]+(?:-[a-z0-9]+)*)\/([0-9a-f]{64})\.jpg$/);
 if(!m||m[1].length>100)throw new Problem('NOT_FOUND',404);
 const db=admin(),path=optional(await db.rpc('commons_picture',{p_piece:m[1],p_hash:m[2]})) as string|null;
 if(!path)throw new Problem('NOT_FOUND',404);
 const {data,error}=await db.storage.from(BUCKET).createSignedUrl(path,3600);
 if(error||!data)throw new Problem('STORAGE_FAILED',503);
 return new Response(null,{status:302,headers:{Location:data.signedUrl,'Cache-Control':'no-store'}});
}
Deno.serve(async req=>{
 try{
  if(req.method==='GET'||req.method==='HEAD')return await show(req);
  if(req.method==='POST')return await store(req);
  throw new Problem('METHOD_NOT_ALLOWED',405);
 }catch(e){return e instanceof Problem?json({error:e.code},e.status):json({error:'OPERATION_FAILED'},503);}
});
