// Passes a request from the iPhone app on to an open model at an ordinary host, through OpenRouter.
// Unlike sealed-ai, this function, OpenRouter and the host can read the text while they work on it. So it keeps
// nothing: never log or store a request, an answer or an error's text here. Only counts and cost are kept.
// The app sends words and says how hard to think; the model, the hosts and the limits are set here.
import {admin,body,optional,Problem,string,user} from '../_shared/http.ts';

// The version is named on purpose: the plain name stays on the first one, from September 2026, which costs more.
const API='https://openrouter.ai/api/v1',MODEL='deepseek/deepseek-v4.1-flash-1214';
const MAX_OUTPUT=20_000,EFFORTS=['low','medium','high'];
/** Dollars per million tokens. Hosts that ask more are left out, which also caps what a request can cost. */
const MAX_PRICE={prompt:0.3,completion:1.2};
/** Only hosts that keep nothing and do not train on it, and of those only established companies, the cheapest first.
 *  Without one, the request fails: never loosen this. The privacy page names them. */
const HOSTS=['deepinfra','coreweave','digitalocean','fireworks','together','baseten','modal'];
const provider={zdr:true,data_collection:'deny',only:HOSTS,sort:'price',max_price:MAX_PRICE};

type Item=Record<string,any>;
const list=(v:unknown):Item[]=>Array.isArray(v)?v.filter(x=>x&&typeof x==='object'):[];

export function question(rules:string,material:string,effort:string){
 return {model:MODEL,provider,reasoning:{effort},max_tokens:MAX_OUTPUT,
  messages:[{role:'system',content:rules},{role:'user',content:material}]};
}
/** The search company is not covered by the hosts' promise to keep nothing, so the app sends only general subjects here. */
export function lookup(rules:string,material:string,effort:string){
 return {model:MODEL,provider,reasoning:{effort},max_output_tokens:MAX_OUTPUT,store:false,instructions:rules,input:material,
  max_tool_calls:8,tools:[{type:'openrouter:web_search',parameters:{engine:'exa',max_results:5,max_total_results:30}}]};
}
/** The words, and what a search sent out and found. */
export function answer(v:Item){
 const text:string[]=[],queries:string[]=[],sources=new Map<string,{url:string}>();
 const add=(url:unknown)=>{if(typeof url==='string'&&url)sources.set(url,{url});};
 for(const c of list(v.choices).slice(0,1))if(typeof c.message?.content==='string')text.push(c.message.content);
 for(const item of list(v.output)){
  if(typeof item.type==='string'&&item.type.includes('web_search')){
   const a=item.action||{};
   if(typeof a.query==='string'&&a.query)queries.push(a.query);
   for(const s of list(a.sources))add(s.url);
   add(a.url);
  }else if(item.type==='message')for(const c of list(item.content)){
   if(typeof c.text==='string')text.push(c.text);
   for(const n of list(c.annotations))add(n.url);
  }
 }
 return {text:text.join(''),queries,sources:[...sources.values()]};
}
export function spent(v:Item){
 const u=v.usage||{},n=(x:unknown)=>typeof x==='number'&&Number.isFinite(x)&&x>0?x:0;
 const prompt=n(u.prompt_tokens??u.input_tokens),completion=n(u.completion_tokens??u.output_tokens);
 return {prompt,completion,cost:n(u.cost)||(prompt*MAX_PRICE.prompt+completion*MAX_PRICE.completion)/1e6};
}

const json=(value:unknown,status=200)=>new Response(JSON.stringify(value),{status,headers:{'Content-Type':'application/json','Cache-Control':'no-store'}});

async function handle(req:Request):Promise<Response>{
 const path=new URL(req.url).pathname.replace(/^.*?\/open-model(?=\/|$)/,'');
 const key=Deno.env.get('OPENROUTER_API_KEY')?.trim();
 // Whether the key is there, for setting up. Says nothing about it.
 if(req.method==='GET'&&path==='/health')return json({ready:!!key});
 if(req.method!=='POST'||(path!=='/ask'&&path!=='/search'))throw new Problem('NOT_FOUND',404);
 const db=admin(),uid=await user(req,db);
 if(!key)throw new Problem('KEY_MISSING',503);
 const input=await body(req,600_000),search=path==='/search';
 const rules=string(input.rules,20_000),material=string(input.material,400_000),effort=string(input.effort,10);
 if(!EFFORTS.includes(effort))throw new Problem('INVALID_INPUT');
 if(!optional(await db.rpc('sealed_ai_take',{p_user:uid,p_search:search})))throw new Problem(optional(await db.rpc('sealed_ai_why',{p_user:uid})) as string||'LIMIT_REACHED',429);
 const r=await fetch(API+(search?'/responses':'/chat/completions'),{method:'POST',redirect:'error',signal:AbortSignal.timeout(140_000),
  headers:{'Content-Type':'application/json','Authorization':'Bearer '+key},
  body:JSON.stringify(search?lookup(rules,material,effort):question(rules,material,effort))});
 if(r.status===401||r.status===403)throw new Problem('KEY_REFUSED',503);
 if(r.status===402)throw new Problem('OUT_OF_CREDIT',503);
 if(!r.ok)throw new Problem('MODEL_FAILED',502);
 const v=await r.json() as Item,s=spent(v);
 await db.rpc('sealed_ai_record',{p_user:uid,p_prompt:s.prompt,p_completion:s.completion,p_cost:s.cost,p_search:false});
 if(v.error)throw new Problem('MODEL_FAILED',502);
 return json(answer(v));
}

Deno.serve(async req=>{
 try{return await handle(req);}
 catch(e){return e instanceof Problem?json({error:e.code},e.status):json({error:'OPERATION_FAILED'},503);}
});
