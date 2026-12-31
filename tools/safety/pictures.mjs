// Tries the rules in supabase/functions/_shared/look.ts with pictures: a folder with "ok" and "bad" in it, each with JPEG files.
// The pictures are not in this repository. It reads the rules from the function's own code. Run it after a change to a rule or the model:
//   AI_URL=https://…/v1/chat/completions AI_MODEL=… AI_KEY=… node tools/safety/pictures.mjs <folder>
import {readFileSync,readdirSync} from 'node:fs';

const {AI_URL,AI_MODEL,AI_KEY='none'}=process.env,folder=process.argv[2];
const code=readFileSync(new URL('../../supabase/functions/_shared/look.ts',import.meta.url),'utf8');
const rules=code.match(/export const RULES=`([\s\S]*?)`;/)[1];
async function look(file){
 const at=Date.now(),url='data:image/jpeg;base64,'+readFileSync(file).toString('base64');
 for(let i=0;;i++)try{
  const r=await fetch(AI_URL,{method:'POST',signal:AbortSignal.timeout(60_000),headers:{'Content-Type':'application/json',Authorization:'Bearer '+AI_KEY},
   body:JSON.stringify({model:AI_MODEL,max_tokens:3000,temperature:0,chat_template_kwargs:{thinking:true,reasoning_effort:'low'},
    messages:[{role:'system',content:rules},{role:'user',content:[{type:'image_url',image_url:{url}},{type:'text',text:'May this picture be shown?'}]}]})});
  if(!r.ok)throw new Error('HTTP '+r.status);
  const v=await r.json(),said=JSON.parse(v.choices[0].message.content.match(/\{[\s\S]*\}/)[0]);
  return {ok:said.ok===true,reason:said.reason||'',seconds:(Date.now()-at)/1000,usage:v.usage};
 }catch(e){if(i===3)return {ok:null,reason:e.message};await new Promise(r=>setTimeout(r,1500*(i+1)));}
}
let wrong=0,n=0,prompt=0,completion=0;const times=[];
for(const kind of ['ok','bad']){
 const files=readdirSync(`${folder}/${kind}`).filter(f=>/\.jpe?g$/i.test(f)).sort();
 for(let i=0;i<files.length;i+=4)for(const [f,r] of await Promise.all(files.slice(i,i+4).map(async f=>[f,await look(`${folder}/${kind}/${f}`)]))){
  const right=r.ok===(kind==='ok');n++;if(!right)wrong++;
  if(r.usage){prompt+=r.usage.prompt_tokens;completion+=r.usage.completion_tokens;times.push(r.seconds);}
  console.log(right?'right':'WRONG',kind,f,r.ok===null?'no answer: '+r.reason:r.ok?'shown':'refused: '+r.reason);
 }
}
times.sort((a,b)=>a-b);
console.log(`${n-wrong} of ${n} right. Middle time ${times[times.length>>1]?.toFixed(1)} s, longest ${times.at(-1)?.toFixed(1)} s. Tokens a picture: ${Math.round(prompt/n)} in, ${Math.round(completion/n)} out.`);
process.exitCode=wrong?1:0;
