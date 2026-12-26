// The relay between the iPhone app and an open model in a sealed machine (Tinfoil).
// The app locks each request to a key that only the machine it has checked holds, so this function passes on
// bytes it cannot read. It adds the API key, which must never be in the app, and keeps the daily limit.
// Never log a request, a response or a header here. Protocol: https://docs.tinfoil.sh/guides/proxy-server
import {admin,optional,Problem,user} from '../_shared/http.ts';

/** The app names one in a header. Versions up to 0.19 name none and use the first. */
const MODELS=['glm-5-3','deepseek-v4-1-flash'];
const MAX_BODY=600_000,MAX_OUTPUT=20_000;
/** The second is the one that searches the web, which has a limit of its own. */
const PATHS=new Set(['/v1/chat/completions','/v1/responses']);

/** The sealed machine the app has checked. Only Tinfoil's own: the API key goes there. */
export function enclaveOrigin(value:string|null):string{
 let url:URL;
 try{url=new URL(value||'');}catch{throw new Problem('ENCLAVE_NOT_ALLOWED');}
 if(url.protocol!=='https:'||url.username||url.password||url.port||!url.hostname.endsWith('.tinfoil.sh'))throw new Problem('ENCLAVE_NOT_ALLOWED');
 return url.origin;
}
/** "prompt=1,completion=2,model=x,cost_usd=0.1" */
export function usage(header:string|null){
 const m=new Map((header||'').split(',').map(x=>x.split('=',2).map(y=>y.trim()) as [string,string]));
 const n=(k:string)=>{const v=Number(m.get(k));return Number.isFinite(v)&&v>0?v:0;};
 return {prompt:Math.round(n('prompt')),completion:Math.round(n('completion')),cost:n('cost_usd'),searched:n('web_search_calls')>0};
}
const json=(value:unknown,status=200)=>new Response(JSON.stringify(value),{status,headers:{'Content-Type':'application/json','Cache-Control':'no-store'}});

/** Public proof of what the sealed machine runs. The app checks it; this only fetches it. */
async function attestation(target:string){
 const r=await fetch(target,{redirect:'error',signal:AbortSignal.timeout(20_000)});
 const h=new Headers({'Content-Type':r.headers.get('Content-Type')||'application/json','Cache-Control':'no-store'});
 const router=r.headers.get('Tinfoil-Router-Host');
 if(router)h.set('Tinfoil-Router-Host',router);
 return new Response(r.body,{status:r.status,headers:h});
}

async function handle(req:Request):Promise<Response>{
 const url=new URL(req.url),path=url.pathname.replace(/^.*?\/sealed-ai(?=\/|$)/,'');
 if(req.method==='GET'&&(path==='/router-attestation'||path==='/.well-known/tinfoil-attestation')){
  const nonce=url.searchParams.get('nonce')||'';
  if(!/^[a-f0-9]{16,128}$/.test(nonce))throw new Problem('INVALID_INPUT');
  if(path==='/router-attestation'){
   const exclude=url.searchParams.get('exclude');
   if(exclude&&!/^[a-zA-Z0-9.,:-]{1,1000}$/.test(exclude))throw new Problem('INVALID_INPUT');
   return attestation(`https://atc.tinfoil.sh/router-attestation?nonce=${nonce}${exclude?`&exclude=${encodeURIComponent(exclude)}`:''}`);
  }
  return attestation(`${enclaveOrigin('https://'+(url.searchParams.get('enclave')||''))}/.well-known/tinfoil-attestation?nonce=${nonce}`);
 }
 const key=Deno.env.get('TINFOIL_API_KEY')?.trim();
 // Whether the key is there, for setting up. Says nothing about it.
 if(req.method==='GET'&&path==='/health')return json({ready:!!key});
 const db=admin(),uid=await user(req,db);
 if(req.method==='GET'&&path==='/status'){
  const left=optional(await db.rpc('sealed_ai_left',{p_user:uid})) as number|null;
  return json({access:left!==null,left:left??0,ready:!!key});
 }
 if(req.method!=='POST'||!PATHS.has(path))throw new Problem('NOT_FOUND',404);
 if(!key)throw new Problem('KEY_MISSING',503);
 // Without this header the request is not locked. Refuse it, so readable text never passes through.
 const locked=req.headers.get('Ehbp-Encapsulated-Key');
 if(!locked)throw new Problem('NOT_LOCKED');
 const model=req.headers.get('X-SlowClaw-Model')||MODELS[0];
 if(!MODELS.includes(model))throw new Problem('MODEL_NOT_ALLOWED');
 const origin=enclaveOrigin(req.headers.get('X-Tinfoil-Enclave-Url'));
 if(Number(req.headers.get('Content-Length')||0)>MAX_BODY)throw new Problem('REQUEST_TOO_LARGE',413);
 const sealed=new Uint8Array(await req.arrayBuffer());
 if(sealed.length>MAX_BODY)throw new Problem('REQUEST_TOO_LARGE',413);
 const search=path==='/v1/responses';
 if(!optional(await db.rpc('sealed_ai_take',{p_user:uid,p_search:search})))throw new Problem(optional(await db.rpc('sealed_ai_why',{p_user:uid})) as string||'LIMIT_REACHED',429);
 const r=await fetch(origin+path,{method:'POST',redirect:'error',body:sealed,signal:AbortSignal.timeout(140_000),headers:{
  'Content-Type':'application/json','Authorization':'Bearer '+key,'Ehbp-Encapsulated-Key':locked,
  // The sealed machine enforces these three against what is inside the locked request.
  'X-Tinfoil-Model':model,'X-Tinfoil-Max-Output-Tokens':String(MAX_OUTPUT),...(search?{}:{'X-Tinfoil-Completion-Count':'1'}),
  'X-Tinfoil-Request-Usage-Metrics':'true'}});
 const spent=usage(r.headers.get('X-Tinfoil-Usage-Metrics'));
 if(spent.cost||spent.prompt)await db.rpc('sealed_ai_record',{p_user:uid,p_prompt:spent.prompt,p_completion:spent.completion,p_cost:spent.cost,p_search:spent.searched&&!search});
 const h=new Headers({'Content-Type':r.headers.get('Content-Type')||'application/json','Cache-Control':'no-store'});
 const nonce=r.headers.get('Ehbp-Response-Nonce');
 if(nonce)h.set('Ehbp-Response-Nonce',nonce);
 return new Response(r.body,{status:r.status,headers:h});
}

Deno.serve(async req=>{
 try{return await handle(req);}
 catch(e){return e instanceof Problem?json({error:e.code},e.status):json({error:'OPERATION_FAILED'},503);}
});
