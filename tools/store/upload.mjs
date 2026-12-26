// Puts the pictures of tools/store/pictures/ into the App Store listing, in the order of their names, in place of the ones
// that are there. It only changes the version that is still being prepared, and never submits anything.
// Run by `.github/workflows/store-pictures.yml`, which has the key: ASC_KEY, ASC_KEY_ID, ASC_ISSUER_ID, APP_BUNDLE_ID.
import {createHash,sign} from 'node:crypto';
import {readFileSync,readdirSync} from 'node:fs';

const {ASC_KEY,ASC_KEY_ID,ASC_ISSUER_ID,APP_BUNDLE_ID}=process.env,LOCALE='en-US';
const SIZE='APP_IPHONE_67'; // Apple's name for the largest iPhones, 1320 × 2868 included.
const folder=new URL('./pictures/',import.meta.url);

const part=v=>Buffer.from(JSON.stringify(v)).toString('base64url'),now=Math.floor(Date.now()/1000);
const head=part({alg:'ES256',kid:ASC_KEY_ID,typ:'JWT'})+'.'+part({iss:ASC_ISSUER_ID,iat:now,exp:now+900,aud:'appstoreconnect-v1'});
const token=head+'.'+sign('sha256',Buffer.from(head),{key:ASC_KEY.replace(/\\n/g,'\n'),dsaEncoding:'ieee-p1363'}).toString('base64url');

async function call(method,path,data){
 const r=await fetch('https://api.appstoreconnect.apple.com/v1/'+path,{method,headers:{Authorization:'Bearer '+token,...(data?{'Content-Type':'application/json'}:{})},body:data?JSON.stringify({data}):undefined});
 const v=r.status===204?{}:await r.json().catch(()=>({}));
 if(!r.ok)throw new Error(`${method} ${path.split(/[/?]/)[0]} (HTTP ${r.status}): ${v.errors?.[0]?.detail||''}`);
 return v.data;
}
const one=(list,what)=>{if(!list?.length)throw new Error('Not found: '+what);return list[0];};

const app=one(await call('GET','apps?filter[bundleId]='+APP_BUNDLE_ID),'the app');
const version=one(await call('GET',`apps/${app.id}/appStoreVersions?filter[platform]=IOS&filter[appStoreState]=PREPARE_FOR_SUBMISSION`),'a version that is being prepared');
const text=one((await call('GET',`appStoreVersions/${version.id}/appStoreVersionLocalizations`)).filter(x=>x.attributes.locale===LOCALE),LOCALE);
const sets=await call('GET',`appStoreVersionLocalizations/${text.id}/appScreenshotSets`);
const set=sets.find(x=>x.attributes.screenshotDisplayType===SIZE)||await call('POST','appScreenshotSets',{type:'appScreenshotSets',attributes:{screenshotDisplayType:SIZE},
 relationships:{appStoreVersionLocalization:{data:{type:'appStoreVersionLocalizations',id:text.id}}}});
for(const old of await call('GET',`appScreenshotSets/${set.id}/appScreenshots`))await call('DELETE','appScreenshots/'+old.id);

const added=[];
for(const fileName of readdirSync(folder).filter(f=>f.endsWith('.jpg')).sort()){
 const bytes=readFileSync(new URL(fileName,folder));
 const shot=await call('POST','appScreenshots',{type:'appScreenshots',attributes:{fileName,fileSize:bytes.length},relationships:{appScreenshotSet:{data:{type:'appScreenshotSets',id:set.id}}}});
 for(const o of shot.attributes.uploadOperations){
  const r=await fetch(o.url,{method:o.method,headers:Object.fromEntries(o.requestHeaders.map(h=>[h.name,h.value])),body:bytes.subarray(o.offset,o.offset+o.length)});
  if(!r.ok)throw new Error(`Sending ${fileName} failed (HTTP ${r.status})`);
 }
 await call('PATCH','appScreenshots/'+shot.id,{type:'appScreenshots',id:shot.id,attributes:{uploaded:true,sourceFileChecksum:createHash('md5').update(bytes).digest('hex')}});
 added.push([fileName,shot.id]);
}
// Apple looks at each picture after it has arrived.
for(const [fileName,id] of added){
 let state;
 for(let i=0;i<30;i++){
  state=(await call('GET','appScreenshots/'+id)).attributes.assetDeliveryState;
  if(state.state==='COMPLETE'||state.state==='FAILED')break;
  await new Promise(r=>setTimeout(r,4000));
 }
 console.log(fileName,state.state,(state.errors||[]).map(e=>e.description||e.code).join(' '));
 if(state.state!=='COMPLETE')process.exitCode=1;
}
