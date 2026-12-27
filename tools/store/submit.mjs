// Sends the App Store version that is being prepared to Apple's review. Only for a version that the owner wants released.
// Run by `.github/workflows/store-listing.yml` with "submit".
import {app,call,one} from './apple.mjs';

const versions=await call('GET',`apps/${app.id}/appStoreVersions?filter[platform]=IOS&limit=5`);
const version=one(versions.filter(v=>v.attributes.appStoreState==='PREPARE_FOR_SUBMISSION'),'a version that is being prepared');
if(!await call('GET',`appStoreVersions/${version.id}/build`))throw new Error('No build is chosen.');

// An earlier try may have left an open submission behind.
const open=await call('GET',`reviewSubmissions?filter[app]=${app.id}&filter[platform]=IOS&filter[state]=READY_FOR_REVIEW`);
const submission=open[0]||await call('POST','reviewSubmissions',{type:'reviewSubmissions',attributes:{platform:'IOS'},relationships:{app:{data:{type:'apps',id:app.id}}}});
if(!(await call('GET',`reviewSubmissions/${submission.id}/items`)).length)
 await call('POST','reviewSubmissionItems',{type:'reviewSubmissionItems',relationships:{
  reviewSubmission:{data:{type:'reviewSubmissions',id:submission.id}},
  appStoreVersion:{data:{type:'appStoreVersions',id:version.id}}}});
const sent=await call('PATCH','reviewSubmissions/'+submission.id,{type:'reviewSubmissions',id:submission.id,attributes:{submitted:true}});
console.log(`Version ${version.attributes.versionString}: ${sent.attributes.state}`);
