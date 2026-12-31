// Passes a request from the iPhone app on to an open model at an ordinary host, through OpenRouter.
// Unlike sealed-ai, this function, OpenRouter and the host can read the text while they work on it. So it keeps
// nothing: never log or store a request, an answer or an error's text here. Only counts and cost are kept.
// The app sends words and says how hard to think; the models, the hosts and the limits are set here.
// /ask and /search answer with words, /picture paints one picture and looks at it before it gives it out, /speak reads up to eight lines aloud.
import {admin,body,optional,Problem,string,user} from '../_shared/http.ts';
import {base64,mayShow} from '../_shared/look.ts';

// The version is named on purpose: the plain name stays on the first one, from September 2026, which costs more.
const API='https://openrouter.ai/api/v1',MODEL='deepseek/deepseek-v4.1-flash-1214';
const MAX_OUTPUT=20_000,EFFORTS=['low','medium','high'];
/** Dollars per million tokens. Hosts that ask more are left out, which also caps what a request can cost. */
const MAX_PRICE={prompt:0.3,completion:1.2};
/** Only hosts that keep nothing and do not train on it, and of those only established companies, the cheapest first.
 *  Without one, the request fails: never loosen this. The privacy page names them. */
const HOSTS=['deepinfra','coreweave','digitalocean','fireworks','together','baseten','modal'];
const provider={zdr:true,data_collection:'deny',only:HOSTS,sort:'price',max_price:MAX_PRICE};

/** Pictures and voices have one model and one host each, under the same promise. Where that host cannot take it, the request fails. */
const PICTURES='microsoft/mai-image-2.7-flash',VOICES='hexgrad/kokoro-82m';
const only=(host:string)=>({zdr:true,data_collection:'deny',only:[host]});
/** The most that is asked for them, in dollars: for a picture without a price in its answer, and for a letter that is spoken. */
const PICTURE_COST=0.013,LETTER_COST=0.000001;
/** One per language that the voices can speak. */
const SPEAKERS=['af_heart','bm_george','ef_dora','ff_siwis','hf_alpha','if_sara','pf_dora'];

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
/** `like` is a picture of the same series, so that all of it looks alike: a JPEG as base64. */
export function painting(prompt:string,like:string){
 if(like&&!/^\/9j\/[A-Za-z0-9+\/]+={0,2}$/.test(like))throw new Problem('INVALID_INPUT');
 return {model:PICTURES,provider:only('azure'),prompt,aspect_ratio:'3:4',n:1,
  ...(like?{input_references:[{type:'image_url',image_url:{url:'data:image/jpeg;base64,'+like}}]}:{})};
}
export function speech(line:string,voice:string){
 return {model:VOICES,provider:only('together'),input:line,voice,speed:0.95,response_format:'mp3'};
}
export function lines(v:unknown):string[]{
 if(!Array.isArray(v)||v.length<1||v.length>8)throw new Problem('INVALID_INPUT');
 return v.map(x=>string(x,400));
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

const PATHS=['/ask','/search','/picture','/speak'];
/** Asks OpenRouter. `refusable`: the model itself may say no to what is asked, and another try with the same words would not help. */
async function send(key:string,path:string,value:Item,refusable=false):Promise<Response>{
 const r=await fetch(API+path,{method:'POST',redirect:'error',signal:AbortSignal.timeout(140_000),
  headers:{'Content-Type':'application/json','Authorization':'Bearer '+key},body:JSON.stringify(value)});
 if(r.ok)return r;
 await r.body?.cancel();
 if(refusable&&(r.status===400||r.status===403||r.status===422))throw new Problem('REFUSED',422);
 if(r.status===401||r.status===403)throw new Problem('KEY_REFUSED',503);
 if(r.status===402)throw new Problem('OUT_OF_CREDIT',503);
 throw new Problem('MODEL_FAILED',502);
}

async function handle(req:Request):Promise<Response>{
 const path=new URL(req.url).pathname.replace(/^.*?\/open-model(?=\/|$)/,'');
 const key=Deno.env.get('OPENROUTER_API_KEY')?.trim();
 // Whether the key is there, for setting up. Says nothing about it.
 if(req.method==='GET'&&path==='/health')return json({ready:!!key});
 if(req.method!=='POST'||!PATHS.includes(path))throw new Problem('NOT_FOUND',404);
 const db=admin(),uid=await user(req,db);
 if(!key)throw new Problem('KEY_MISSING',503);
 const input=await body(req,path==='/picture'?1_500_000:600_000),search=path==='/search';
 // Everything is checked before it counts.
 const ask=path==='/picture'?{value:painting(string(input.prompt,4000),string(input.like??'',1_400_000,true))}
  :path==='/speak'?{lines:lines(input.lines),voice:string(input.voice,20)}
  :{rules:string(input.rules,20_000),material:string(input.material,400_000),effort:string(input.effort,10)};
 if('effort' in ask&&!EFFORTS.includes(ask.effort!))throw new Problem('INVALID_INPUT');
 if('voice' in ask&&!SPEAKERS.includes(ask.voice!))throw new Problem('INVALID_INPUT');
 if(!optional(await db.rpc('sealed_ai_take',{p_user:uid,p_search:search})))throw new Problem(optional(await db.rpc('sealed_ai_why',{p_user:uid})) as string||'LIMIT_REACHED',429);
 const record=(prompt:number,completion:number,cost:number)=>db.rpc('sealed_ai_record',{p_user:uid,p_prompt:prompt,p_completion:completion,p_cost:cost,p_search:false});
 if('value' in ask){
  const v=await (await send(key,'/images',ask.value!,true)).json() as Item,u=v.usage||{},image=v.data?.[0]?.b64_json;
  await record(u.prompt_tokens||0,u.completion_tokens||0,typeof u.cost==='number'&&u.cost>0?u.cost:PICTURE_COST);
  if(typeof image!=='string'||!image)throw new Problem('MODEL_FAILED',502);
  // The app treats this like a refusal of the painter: it draws the picture instead, or leaves it out.
  if(!await mayShow(key,image,record))throw new Problem('REFUSED',422);
  return json({image});
 }
 if('voice' in ask){
  const said=await Promise.allSettled(ask.lines!.map(async line=>base64(new Uint8Array(await (await send(key,'/audio/speech',speech(line,ask.voice!))).arrayBuffer()))));
  const letters=ask.lines!.reduce((n,l,i)=>n+(said[i].status==='fulfilled'?l.length:0),0);
  await record(letters,0,letters*LETTER_COST);
  // All or none: a voice that leaves out a line makes no sense.
  const failed=said.find(x=>x.status==='rejected') as PromiseRejectedResult|undefined;
  if(failed)throw failed.reason;
  return json({sounds:said.map(x=>(x as PromiseFulfilledResult<string>).value)});
 }
 const {rules,material,effort}=ask as {rules:string;material:string;effort:string};
 const v=await (await send(key,search?'/responses':'/chat/completions',search?lookup(rules,material,effort):question(rules,material,effort))).json() as Item,s=spent(v);
 await record(s.prompt,s.completion,s.cost);
 if(v.error)throw new Problem('MODEL_FAILED',502);
 return json(answer(v));
}

Deno.serve(async req=>{
 try{return await handle(req);}
 catch(e){return e instanceof Problem?json({error:e.code},e.status):json({error:'OPERATION_FAILED'},503);}
});
