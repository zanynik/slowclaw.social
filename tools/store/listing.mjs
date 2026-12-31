// Gets the App Store version that is being prepared ready: the version number of the app, the description, what is new, the
// notes for the reviewer, and the newest build with that number. When the last version is live, it starts the next one; while
// one is in review, it changes nothing. Then says how things stand. It never submits anything.
// Run by `.github/workflows/store-listing.yml`; with the argument "look" it only says how things stand.
import {readFileSync} from 'node:fs';
import {app,call,isOpen,one} from './apple.mjs';

const read=path=>readFileSync(new URL(path,import.meta.url),'utf8'),LOCALE='en-US',look=process.argv[2]==='look';
const number=read('../../ios-app/project.yml').match(/MARKETING_VERSION: "([\d.]+)"/)[1];

const builds=await call('GET',`builds?filter[app]=${app.id}&filter[expired]=false&sort=-uploadedDate&limit=6`);
const known=[];
for(const b of builds){
 const [version,beta]=await Promise.all([call('GET',`builds/${b.id}/preReleaseVersion`),call('GET',`builds/${b.id}/buildBetaDetail`)]);
 known.push({id:b.id,number:version.attributes.version,ready:b.attributes.processingState==='VALID'});
 console.log(`Build ${b.attributes.version} (${version.attributes.version}): ${b.attributes.processingState}, outside testers: ${beta.attributes.externalBuildState}`);
}
// What was sent to Apple's TestFlight check may be older than these.
for(const group of await call('GET',`betaGroups?filter[app]=${app.id}&limit=50`)){
 if(group.attributes.isInternalGroup)continue;
 for(const b of await call('GET',`betaGroups/${group.id}/builds?limit=5`))
  console.log(`Group "${group.attributes.name}", build ${b.attributes.version}: ${(await call('GET',`builds/${b.id}/buildBetaDetail`)).attributes.externalBuildState}`);
}

const versions=await call('GET',`apps/${app.id}/appStoreVersions?filter[platform]=IOS&limit=5`);
for(const v of versions)console.log(`App Store ${v.attributes.versionString}: ${v.attributes.appStoreState}`);
const live=versions.some(v=>['READY_FOR_SALE','REPLACED_WITH_NEW_VERSION'].includes(v.attributes.appStoreState));
const busy=versions.find(v=>!isOpen(v)&&!['READY_FOR_SALE','REPLACED_WITH_NEW_VERSION'].includes(v.attributes.appStoreState));
if(!look&&busy)throw new Error(`Version ${busy.attributes.versionString} is ${busy.attributes.appStoreState}: nothing was changed.`);
let version=versions.find(isOpen);
if(!look&&!version&&live)version=await call('POST','appStoreVersions',{type:'appStoreVersions',attributes:{platform:'IOS',versionString:number},relationships:{app:{data:{type:'apps',id:app.id}}}});
if(!look){
 const v=one(version?[version]:[],'a version that is being prepared');
 const text=one((await call('GET',`appStoreVersions/${v.id}/appStoreVersionLocalizations`)).filter(x=>x.attributes.locale===LOCALE),LOCALE);
 await call('PATCH','appStoreVersionLocalizations/'+text.id,{type:'appStoreVersionLocalizations',id:text.id,attributes:{description:read('description.txt').trim(),
  // A first version has no news.
  ...(live?{whatsNew:read('whats-new.txt').trim()}:{})}});
 const review=await call('GET',`appStoreVersions/${v.id}/appStoreReviewDetail`);
 if(!review)throw new Error('The version has no contact for the reviewer yet.');
 await call('PATCH','appStoreReviewDetails/'+review.id,{type:'appStoreReviewDetails',id:review.id,attributes:{notes:read('review-notes.txt').trim()}});
 // It goes live by itself once Apple has approved it.
 await call('PATCH','appStoreVersions/'+v.id,{type:'appStoreVersions',id:v.id,attributes:{versionString:number,releaseType:'AFTER_APPROVAL'}});
 const build=one(known.filter(b=>b.ready&&b.number===number),`a build of ${number} that is ready`);
 await call('PATCH',`appStoreVersions/${v.id}/relationships/build`,{type:'builds',id:build.id});
 console.log(`Set: version ${number}, its newest build, the description, the reviewer's notes${live?', what is new':''}, release after approval.`);
}
if(version){
 const build=await call('GET',`appStoreVersions/${version.id}/build`).catch(()=>null);
 console.log('Chosen build:',build?.attributes?.version||'none');
}
// Apple's questions change now and then; one without an answer holds up the next version.
for(const info of await call('GET',`apps/${app.id}/appInfos`)){
 const age=(await call('GET',`appInfos/${info.id}/ageRatingDeclaration`))?.attributes||{};
 const names=Object.keys(age),open=names.filter(k=>age[k]===null);
 console.log(`Age rating (${info.attributes.appStoreState||info.attributes.state}): ${names.length} questions, no answer: ${open.join(', ')||'none'}`);
 for(const k of names)if(/locat|dating|relation/i.test(k))console.log(`Age rating, ${k}: ${age[k]}`);
}
console.log('Content rights:',app.attributes.contentRightsDeclaration||'not answered');
