// Gives the newest build to the TestFlight group behind the public link, and asks Apple to check it for testers outside
// the team. The group has no testers of its own, so nobody gets an email. Prints no link, because the logs are public:
// it is on the group's page in App Store Connect. Run by `.github/workflows/store-friends.yml`.
import {app,call,one} from './apple.mjs';

const GROUP='Public link',PEOPLE=50,LOCALE='en-US';
const WHAT_TO_TEST='Talk for a minute, then turn on your Feed and keep the app open while it reads. Tell me what felt slow, wrong or surprising.';
const link=(type,id)=>({data:{type,id}});

const build=one(await call('GET',`builds?filter[app]=${app.id}&filter[processingState]=VALID&filter[expired]=false&sort=-uploadedDate&limit=1`),'a build that is ready');
console.log('Build',build.attributes.version);

const texts=await call('GET',`builds/${build.id}/betaBuildLocalizations`),text=texts.find(x=>x.attributes.locale===LOCALE);
if(text)await call('PATCH','betaBuildLocalizations/'+text.id,{type:'betaBuildLocalizations',id:text.id,attributes:{whatsNew:WHAT_TO_TEST}});
else await call('POST','betaBuildLocalizations',{type:'betaBuildLocalizations',attributes:{locale:LOCALE,whatsNew:WHAT_TO_TEST},relationships:{build:link('builds',build.id)}});

const groups=await call('GET',`betaGroups?filter[app]=${app.id}&limit=50`);
const group=groups.find(x=>x.attributes.name===GROUP&&!x.attributes.isInternalGroup)||await call('POST','betaGroups',{type:'betaGroups',
 attributes:{name:GROUP,publicLinkEnabled:true,publicLinkLimitEnabled:true,publicLinkLimit:PEOPLE,feedbackEnabled:true},relationships:{app:link('apps',app.id)}});
await call('POST',`betaGroups/${group.id}/relationships/builds`,[{type:'builds',id:build.id}]);
console.log('Group ready, public link',group.attributes.publicLinkEnabled?'on':'off');

const state=async()=>(await call('GET',`builds/${build.id}/buildBetaDetail`)).attributes.externalBuildState;
if(await state()==='READY_FOR_BETA_SUBMISSION')await call('POST','betaAppReviewSubmissions',{type:'betaAppReviewSubmissions',relationships:{build:link('builds',build.id)}});
console.log('State:',await state());
