// Talks to App Store Connect with the key that the workflows have: ASC_KEY, ASC_KEY_ID, ASC_ISSUER_ID, APP_BUNDLE_ID.
import {sign} from 'node:crypto';

const {ASC_KEY,ASC_KEY_ID,ASC_ISSUER_ID,APP_BUNDLE_ID}=process.env;
const part=v=>Buffer.from(JSON.stringify(v)).toString('base64url'),now=Math.floor(Date.now()/1000);
const head=part({alg:'ES256',kid:ASC_KEY_ID,typ:'JWT'})+'.'+part({iss:ASC_ISSUER_ID,iat:now,exp:now+900,aud:'appstoreconnect-v1'});
const token=head+'.'+sign('sha256',Buffer.from(head),{key:ASC_KEY.replace(/\\n/g,'\n'),dsaEncoding:'ieee-p1363'}).toString('base64url');

export async function call(method,path,data){
 const r=await fetch('https://api.appstoreconnect.apple.com/v1/'+path,{method,headers:{Authorization:'Bearer '+token,...(data?{'Content-Type':'application/json'}:{})},body:data?JSON.stringify({data}):undefined});
 const v=r.status===204?{}:await r.json().catch(()=>({}));
 if(!r.ok)throw new Error(`${method} ${path.split(/[/?]/)[0]} (HTTP ${r.status}): ${v.errors?.[0]?.detail||''}`);
 return v.data;
}
export const one=(list,what)=>{if(!list?.length)throw new Error('Not found: '+what);return list[0];};

export const app=one(await call('GET','apps?filter[bundleId]='+APP_BUNDLE_ID),'the app');

/** A version that can still be changed: new, or sent back by Apple. */
export const isOpen=v=>['PREPARE_FOR_SUBMISSION','REJECTED','METADATA_REJECTED','DEVELOPER_REJECTED'].includes(v.attributes.appStoreState);
