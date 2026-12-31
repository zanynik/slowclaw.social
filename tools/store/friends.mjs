// Gives a build (VERSION, else the newest) to the TestFlight group behind the public link, and asks Apple to check it for testers outside
// the team. The group has no testers of its own, so nobody gets an email. Prints no link, because the logs are public:
// it is on the group's page in App Store Connect. With LINK_KEY, a public RSA key, it prints the link encrypted for the
// holder of that key and changes nothing. Run by `.github/workflows/store-friends.yml`.
import {createPublicKey,publicEncrypt} from 'node:crypto';
import {app,call,one} from './apple.mjs';

const {VERSION,LINK_KEY}=process.env;
if(VERSION&&!/^\d+(\.\d+){1,2}$/.test(VERSION))throw new Error('VERSION is not a version number.');

const GROUP='Public link',PEOPLE=50,LOCALE='en-US';
const WHAT_TO_TEST='Talk for a minute, then turn on your Feed and keep the app open while it reads. Tell me what felt slow, wrong or surprising.';
const link=(type,id)=>({data:{type,id}});

const groups=await call('GET',`betaGroups?filter[app]=${app.id}&limit=50`);
if(LINK_KEY){
 const {publicLink,publicLinkEnabled,publicLinkLimit}=one(groups.filter(x=>x.attributes.name===GROUP&&!x.attributes.isInternalGroup),'the group').attributes;
 if(!publicLink)throw new Error('The group has no public link.');
 console.log('Public link',publicLinkEnabled?'on':'off','for',publicLinkLimit,'people. Sealed:',publicEncrypt(createPublicKey({key:Buffer.from(LINK_KEY,'base64'),format:'der',type:'spki'}),Buffer.from(publicLink)).toString('base64'));
 process.exit();
}

const build=one(await call('GET',`builds?filter[app]=${app.id}${VERSION?'&filter[preReleaseVersion.version]='+VERSION:''}&filter[processingState]=VALID&filter[expired]=false&sort=-uploadedDate&limit=1`),'a build that is ready');
console.log('Build',build.attributes.version);

const texts=await call('GET',`builds/${build.id}/betaBuildLocalizations`),text=texts.find(x=>x.attributes.locale===LOCALE);
if(text)await call('PATCH','betaBuildLocalizations/'+text.id,{type:'betaBuildLocalizations',id:text.id,attributes:{whatsNew:WHAT_TO_TEST}});
else await call('POST','betaBuildLocalizations',{type:'betaBuildLocalizations',attributes:{locale:LOCALE,whatsNew:WHAT_TO_TEST},relationships:{build:link('builds',build.id)}});

const group=groups.find(x=>x.attributes.name===GROUP&&!x.attributes.isInternalGroup)||await call('POST','betaGroups',{type:'betaGroups',
 attributes:{name:GROUP,publicLinkEnabled:true,publicLinkLimitEnabled:true,publicLinkLimit:PEOPLE,feedbackEnabled:true},relationships:{app:link('apps',app.id)}});
await call('POST',`betaGroups/${group.id}/relationships/builds`,[{type:'builds',id:build.id}]);
console.log('Group ready, public link',group.attributes.publicLinkEnabled?'on':'off');

const state=async()=>(await call('GET',`builds/${build.id}/buildBetaDetail`)).attributes.externalBuildState;
if(await state()==='READY_FOR_BETA_SUBMISSION')await call('POST','betaAppReviewSubmissions',{type:'betaAppReviewSubmissions',relationships:{build:link('builds',build.id)}});
console.log('State:',await state());
