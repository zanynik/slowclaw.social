// Plays the film of a piece in the commons: GET /commons-film/<piece id>.mp4 sends the player on to a
// link that works for an hour. The film stays in the private bucket, and only a piece that is live
// right now has a link, so a withdrawn or held piece stops playing by itself.
// No sign-in: these films are public (20261225030000_commons.sql).
import {admin,optional} from '../_shared/http.ts';
const say=(status:number,text:string)=>new Response(text,{status,headers:{'Content-Type':'text/plain','Cache-Control':'no-store'}});
Deno.serve(async req=>{
 if(req.method!=='GET'&&req.method!=='HEAD')return say(405,'Method not allowed');
 const id=new URL(req.url).pathname.match(/\/([a-z0-9]+(?:-[a-z0-9]+)*)\.mp4$/)?.[1];
 if(!id||id.length>100)return say(404,'Not found');
 try{
  const db=admin();
  const path=optional(await db.rpc('commons_film',{p_piece:id})) as string|null;
  if(!path)return say(404,'Not found');
  const {data,error}=await db.storage.from('slowclaw-works').createSignedUrl(path,3600);
  if(error||!data)return say(503,'Try again later');
  return new Response(null,{status:302,headers:{Location:data.signedUrl,'Cache-Control':'no-store'}});
 }catch{return say(503,'Try again later');}
});
