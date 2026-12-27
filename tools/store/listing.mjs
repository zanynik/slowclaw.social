// Gets the App Store version that is being prepared ready: the version number of the app, the description, and the newest
// build with that number. Then says how things stand. It never submits anything.
// Run by `.github/workflows/store-listing.yml`; with the argument "look" it only says how things stand.
import {readFileSync} from 'node:fs';
import {app,call,one} from './apple.mjs';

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
const version=versions.find(v=>v.attributes.appStoreState==='PREPARE_FOR_SUBMISSION');
if(!look){
 const v=one(version?[version]:[],'a version that is being prepared');
 const text=one((await call('GET',`appStoreVersions/${v.id}/appStoreVersionLocalizations`)).filter(x=>x.attributes.locale===LOCALE),LOCALE);
 await call('PATCH','appStoreVersionLocalizations/'+text.id,{type:'appStoreVersionLocalizations',id:text.id,attributes:{description:read('description.txt').trim()}});
 // It goes live by itself once Apple has approved it.
 await call('PATCH','appStoreVersions/'+v.id,{type:'appStoreVersions',id:v.id,attributes:{versionString:number,releaseType:'AFTER_APPROVAL'}});
 const build=one(known.filter(b=>b.ready&&b.number===number),`a build of ${number} that is ready`);
 await call('PATCH',`appStoreVersions/${v.id}/relationships/build`,{type:'builds',id:build.id});
 console.log(`Set: version ${number}, its newest build, the description, release after approval.`);
}
if(version){
 const build=await call('GET',`appStoreVersions/${version.id}/build`).catch(()=>null);
 console.log('Chosen build:',build?.attributes?.version||'none');
}
console.log('Content rights:',app.attributes.contentRightsDeclaration||'not answered');
