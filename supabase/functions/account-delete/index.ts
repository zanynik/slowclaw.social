import {admin,body,checked,type DB,Problem,serve,user} from '../_shared/http.ts';

// Deletes the caller's account for good. Every table that holds something of a user points to auth.users with
// "on delete cascade", so published pieces, the public name, counts and synced text all go with it; files in the
// bucket do not, so they go first. What is on the phone stays there.
const BUCKETS=['slowclaw-works','slowclaw-audio'];

/** Empties a folder of the account. Folders come back from the list without an id. */
async function empty(db:DB,bucket:string,folder:string,depth=0){
 for(let round=0;;round++){
  const found=checked(await db.storage.from(bucket).list(folder,{limit:500}));
  if(!found.length)return;
  if(round>20||depth>3)throw new Problem('FILES_NOT_DELETED',503);
  const files=found.filter(f=>f.id);
  for(const f of found)if(!f.id)await empty(db,bucket,`${folder}/${f.name}`,depth+1);
  if(files.length)checked(await db.storage.from(bucket).remove(files.map(f=>`${folder}/${f.name}`)));
 }
}

Deno.serve(req=>serve(req,async req=>{
 const db=admin(),uid=await user(req,db),input=await body(req,1000);
 if(input.confirm!=='DELETE')throw new Problem('INVALID_INPUT');
 for(const bucket of BUCKETS)await empty(db,bucket,uid);
 const {error}=await db.auth.admin.deleteUser(uid);
 if(error)throw new Problem('ACCOUNT_NOT_DELETED',503);
 return {deleted:true};
}));
