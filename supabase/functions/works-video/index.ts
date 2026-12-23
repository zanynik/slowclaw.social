// Stores one clip for one block. The works agent sends the mp4 as the request body with a one-time
// ticket from works_video_ticket (supabase/migrations/20261223130000_works_videos.sql).
import {admin,optional,Problem,serve} from '../_shared/http.ts';
const MAX=50*1024*1024;
Deno.serve(req=>serve(req,async req=>{
 const ticket=req.headers.get('x-upload-ticket')||'';
 if(!/^[a-f0-9]{64}$/.test(ticket))throw new Problem('TICKET_INVALID',401);
 if(Number(req.headers.get('content-length')||0)>MAX)throw new Problem('REQUEST_TOO_LARGE',413);
 const hash=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(ticket))),x=>x.toString(16).padStart(2,'0')).join('');
 const db=admin();
 // Check the ticket before reading the body, so strangers cannot make the function buffer files.
 const path=optional(await db.rpc('works_video_claim',{p_hash:hash})) as string|null;
 if(!path)throw new Problem('TICKET_INVALID',401);
 if(!req.body)throw new Problem('EMPTY_REQUEST');
 const reader=req.body.getReader(),chunks:Uint8Array[]=[];let size=0;
 for(;;){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>MAX){await reader.cancel();throw new Problem('REQUEST_TOO_LARGE',413);}chunks.push(value);}
 const file=new Blob(chunks as BlobPart[],{type:'video/mp4'});
 const head=new Uint8Array(await file.slice(0,12).arrayBuffer());
 if(new TextDecoder().decode(head.slice(4,8))!=='ftyp')throw new Problem('NOT_AN_MP4');
 // upsert: a retry with the same ticket replaces a half-finished attempt.
 const {error}=await db.storage.from('slowclaw-works').upload(path,file,{contentType:'video/mp4',upsert:true});
 if(error)throw new Problem('STORAGE_FAILED',503);
 if(!optional(await db.rpc('works_video_done',{p_hash:hash})))throw new Problem('TICKET_INVALID',401);
 return {ok:true,bytes:size};
}));
