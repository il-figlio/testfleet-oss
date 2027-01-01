import fs from 'node:fs'
import {randomUUID,createHash} from 'node:crypto'
import {isDeepStrictEqual as same} from 'node:util'
import {ProductionError,ensure,releaseChecks} from './release-checks.mjs'
import {productionSource,planSource,applySource,StoreSourceError} from './store-source.mjs'

export {ProductionError,StoreSourceError}
const verbs={prepare:'Prepare draft',submit:'Submit for review',release:'Release on App Store',evidence:'Save testing',link:'Link commit',tag:'Tag production',hotfix:'Create hotfix'}
const operations={prepare:'storePrepare',submit:'storeSubmit',release:'storeRelease'}
const isID=s=>typeof s==='string'&&/^[a-zA-Z0-9_-]{1,128}$/.test(s)
const number=s=>typeof s==='string'&&/^\d{1,12}(?:\.\d{1,12}){0,2}$/.test(s)
const digest=data=>createHash('sha256').update(JSON.stringify(data,(_key,value)=>
 value&&typeof value==='object'&&!Array.isArray(value)?Object.fromEntries(Object.keys(value).sort().map(k=>[k,value[k]])):value)).digest('hex')
const matches=(b,s)=>['number','version','date','platform'].every(k=>b[k]===s[k])
const manual=x=>x?.releaseType==='MANUAL'
const scheduled=x=>x?.releaseType==='SCHEDULED'
const liveBuild=x=>x?.state==='READY_FOR_DISTRIBUTION'&&isID(x.build)&&number(x.number)&&number(x.version)
 ?{platform:'IOS',appleID:x.build,number:x.number,version:x.version}:null

function validate(app,s,selected){
 ensure(s?.id===app.id&&s.bundle===app.bundle&&s.name&&isID(s.revision)&&Array.isArray(s.builds)&&
    Array.isArray(s.checks)&&Array.isArray(s.reviews),'Unable to verify the Apple app. Refresh and try again.')
 const ids=new Set()
 for(const b of s.builds){
  ensure(isID(b.appleID)&&!ids.has(b.appleID)&&typeof b.expired==='boolean'&&b.date)
  ids.add(b.appleID)
 }
 if(selected)ensure(s.candidate?.appleID===selected,'That upload is no longer available. Choose a build again.')
 if(s.candidate)ensure(same(s.builds.find(b=>b.appleID===s.candidate.appleID),s.candidate)&&s.candidate.platform==='IOS')
 return s
}
function releaseTime(at,now){
 if(at==null)return null
 ensure(typeof at==='string'&&/^\d{4}-\d\d-\d\dT\d\d:\d\d:00\.000Z$/.test(at)&&Date.parse(at)>now&&
  new Date(at).toISOString()===at,'Choose a future time with a time zone.')
 return at
}
function appleAction(s,b,qa,input,now){
 const {action}=input,d=s.draft
 const tested=b?.eligible===true&&b.expired===false&&Date.parse(b.expires)>now&&
  [b.internalState,b.externalState].includes('IN_BETA_TESTING')
 ensure((action==='release'||tested)&&b?.state==='VALID'&&b.storeValid!==false&&b.audience==='APP_STORE_ELIGIBLE'&&
  b.platform==='IOS'&&number(b.version)&&number(b.number),'Select an eligible build in TestFlight testing.')
 const call={op:operations[action],app:s.id,bundle:s.bundle,build:b.appleID,expectedNumber:b.number,
  expectedVersion:b.version,expectedDate:b.date,expectedPlatform:'IOS',expectedRevision:s.revision}
 if(d){
  ensure(isID(d.id)&&d.version===b.version)
  call.versionID=d.id
 }
 if(action==='prepare'){
  ensure(s.canPrepare===true&&s.reviews.length===0&&s.canCreate===!d&&(input.createVersion===true)===!d)
  if(!d)call.createVersion=true
  const at=releaseTime(input.releaseAt,now)
  if(at)call.releaseAt=at
  ensure(d?.build!==b.appleID||(at?!scheduled(d)||Date.parse(d.earliestReleaseDate)!==Date.parse(at):!manual(d)),
   'This build and release timing are already saved.')
 }else{
  ensure(d?.build===b.appleID&&d.number===b.number&&!input.createVersion&&input.releaseAt==null)
  ensure(qa.ready,'Complete the testing checklist for this upload.')
  if(action==='submit'){
   ensure(s.canSubmit===true&&s.checks.length>0&&s.checks.every(c=>c.state==='pass')&&
    (manual(d)||scheduled(d)&&Date.parse(d.earliestReleaseDate)>now),'Resolve App Store checks and confirm release timing.')
  }else{
   ensure(action==='release'&&s.canRelease===true&&manual(d)&&d.state==='PENDING_DEVELOPER_RELEASE'&&!s.reviews.length,
    'Apple must approve this exact build for manual release first.')
  }
 }
 return call
}
// Apple may take time to process a release. Never infer live status from a
// successful POST, a TestFlight assignment, or a newer upload.
function verify(s,p,result){
 const {action,build:b,call}=p
 if(!result?.ok||!result.versionID||call.versionID&&result.versionID!==call.versionID)return false
 const exact=x=>x?.id===result.versionID&&x.build===b.appleID&&x.version===b.version&&x.number===b.number
 if(action==='release')return exact(s.production)&&!!liveBuild(s.production)||
  exact(s.draft)&&['PROCESSING_FOR_DISTRIBUTION','PROCESSING_FOR_APP_STORE'].includes(s.draft.state)
 if(!exact(s.draft))return false
 if(action==='prepare')return call.releaseAt?scheduled(s.draft)&&Date.parse(s.draft.earliestReleaseDate)===Date.parse(call.releaseAt):manual(s.draft)
 return s.reviews.some(x=>x.id===result.reviewID&&x.versionID===result.versionID&&['WAITING_FOR_REVIEW','IN_REVIEW','COMPLETING'].includes(x.state))||
  ['WAITING_FOR_REVIEW','IN_REVIEW','PENDING_DEVELOPER_RELEASE','PENDING_APPLE_RELEASE'].includes(s.draft.state)
}

export function production(work,apple,targets,{now=Date.now,audit=()=>{},...options}={}){
 const pending=new Map(),checks=releaseChecks(work,options)
 let writing=false
 const ledger=work.file('production-history.json')
 function history(){
  const list=fs.existsSync(ledger)?JSON.parse(fs.readFileSync(ledger,'utf8')):[]
  ensure(Array.isArray(list),'Check the release history on your Mac.')
  return list
 }
 function record(row){
  const data=[row,...history().filter(h=>h.key!==row.key)].slice(0,500)
  const tmp=ledger+'.'+randomUUID()
  try{
   fs.writeFileSync(tmp,JSON.stringify(data),{mode:0o600,flag:'wx'})
   fs.renameSync(tmp,ledger)
  }finally{fs.rmSync(tmp,{force:true})}
 }
 function lookup(id){
  const apps=work.apps().filter(a=>a.id===id)
  ensure(apps.length===1&&isID(id)&&apps[0].bundle,'Choose an indexed Apple app.')
  return apps[0]
 }
 function gitTargets(){
  // A linked code workspace can have a local release tag without signing
  // access. Never add projects from discovery to the upload allowlist.
  const out=new Map(targets())
  if(work.productionProject)for(const a of work.apps()){
   const repo=work.productionProject(a.id)
   if(repo&&!out.has(a.id))out.set(a.id,{repo,id:a.id,bundle:a.bundle})
  }
  return out
 }
 const git=(s,b)=>({work,targets:gitTargets,id:s.id,bundle:s.bundle,build:b})
 async function source(s,b){
  if(!b)return null
  try{return await productionSource(git(s,b))}
  catch(e){return {available:false,reason:e instanceof StoreSourceError?e.message:'Unable to verify the local repository.'}}
 }
 async function read(id,build,selection){
  const app=lookup(id)
  ensure(build==null||isID(build))
  if(selection!=null){
   ensure(selection.platform==='IOS'&&number(selection.version)&&number(selection.number)&&
    Number.isFinite(Date.parse(selection.date)),'Reopen this exact iOS upload from the app.')
   const rows=app.builds?.filter(b=>matches(b,selection))||[]
   if(!build&&rows.length===1)build=rows[0].appleID
  }
  const s=validate(app,await apple({op:'store',app:id,bundle:app.bundle,...(build?{build}:{})}),build)
  ensure(lookup(id).bundle===app.bundle)
  if(selection!=null){
   const matchesHere=s.builds.filter(b=>matches(b,selection))
   ensure(matchesHere.length===1&&(!build||build===matchesHere[0].appleID),'Select an exact upload in TestFlight.')
   if(!build&&s.candidate?.appleID!==matchesHere[0].appleID)return read(id,matchesHere[0].appleID,selection)
  }
  return s
 }
 function qaFor(s){
  if(!s.candidate)return null
  const qa=checks.state(s,s.candidate)
  return {...qa,key:digest(qa)}
 }
 const historyFor=s=>history().filter(h=>h.id===s.id&&h.bundle===s.bundle)
 const receipt=s=>historyFor(s).find(h=>h.action==='release'&&h.versionID===s.draft?.id&&h.build===s.draft?.build)
 const retryable=(s,h)=>!!h&&!h.accepted&&['Check Apple','Check status'].includes(h.status)&&s.canRelease===true&&
  h.build===s.candidate?.appleID&&manual(s.draft)&&s.draft.state==='PENDING_DEVELOPER_RELEASE'
 async function load(d){
  const s=await read(d.id,d.build,d.selection),b=s.candidate,live=liveBuild(s.production)
  const [candidate,publicSource,evidence]=await Promise.all([source(s,b),source(s,live),b?checks.evidence(s,b):null])
  const prior=receipt(s)
  return {...s,qa:qaFor(s),evidence,source:candidate,liveSource:publicSource,releaseRequested:!!prior,
   retryReceipt:retryable(s,prior)?prior.key:null,
   history:historyFor(s).slice(0,12).map(({at,action,version,number,status,commit,ref})=>({at,action:verbs[action],version,number,status,commit,ref}))}
 }
 async function plan(input){
  const {id,action,build,revision,scope='candidate'}=input
  ensure(Object.hasOwn(verbs,action)&&isID(build)&&isID(revision))
  const live=scope==='production'
  ensure(live?['tag','hotfix','link'].includes(action):scope==='candidate'&&!['tag','hotfix'].includes(action))
  const s=await read(id,live?input.candidate:build)
  ensure(s.revision===revision)
  const b=live?liveBuild(s.production):s.candidate
  ensure(b?.appleID===build)
  const qa=live?null:qaFor(s)
  if(!live)ensure(qa&&qa.key===input.qaKey,'Testing, crashes or flags changed. Refresh this build.')
  const p={id,bundle:s.bundle,name:s.name,revision,action,scope,build:b,qa,draft:s.draft,production:s.production}
  if(action==='evidence'){
   p.value=checks.plan(s,b,input.value)
  }else if(Object.hasOwn(operations,action)){
   p.call=appleAction(s,b,qa,input,now())
   if(action==='release'){
    const h=receipt(s)
    if(h){
     ensure(retryable(s,h)&&input.retryReceipt===h.key,'A release has already been requested. Check App Store Connect before retrying.')
     p.retryReceipt=h.key
    }else ensure(input.retryReceipt==null)
   }
   const proof=await source(s,b)
   if(proof?.commit)p.source={commit:proof.commit,verified:proof.verified}
  }else{
   if(action!=='link')ensure(input.commit==null)
   p.git=await planSource({...git(s,b),action,commit:input.commit})
  }
  return p
 }
 async function review(input){
  const p=await plan(input)
  const {id,name,bundle,action,scope,build:b,call}=p
  const token=randomUUID(),until=now()+120000
  for(const [k,t] of pending)if(t.until<=now()||t.plan.id===id)pending.delete(k)
  const verb=p.retryReceipt?'RETRY RELEASE':action==='prepare'&&call.releaseAt?'SCHEDULE':action.toUpperCase()
  const phrase=action==='evidence'?'':verb+' '+b.number
  pending.set(token,{input:structuredClone(input),plan:p,until,phrase})
  return {id,name,bundle,action,scope,build:b.appleID,number:b.number,version:b.version,phrase,until,token,
   previous:p.draft,releaseAt:call?.releaseAt||null,createVersion:!!call?.createVersion,
   value:p.value,source:p.git?.summary||p.source,flags:p.qa?.settings.revision,retry:!!p.retryReceipt}
 }
 async function confirm(d){
  const t=pending.get(d.token)
  pending.delete(d.token)
  ensure(t&&!writing&&t.until>now()&&t.plan.id===d.id&&t.plan.action===d.action&&(d.scope==null||d.scope===t.plan.scope)&&
   t.plan.build.appleID===d.build&&t.phrase===d.phrase,'Approval expired or changed. Review again.')
  // Different workspace processes must not both confirm the same receipt.
  // A process crash blocks further writes until the Mac owner checks Apple.
  const lock=work.file('production-write.lock')
  try{fs.writeFileSync(lock,JSON.stringify({pid:process.pid,at:now()}),{flag:'wx',mode:0o600})}
  catch{throw new ProductionError('A release change is in progress. If interrupted, check Apple and the release lock on the Mac.')}
  writing=true
  try{
   const p=await plan(t.input)
   ensure(t.until>now()&&same(p,t.plan))
   const {build:b,action,id,bundle,call}=p
   const row={key:digest(d.token),id,bundle,action,at:now(),version:b.version,number:b.number,build:b.appleID,
    versionID:call?.versionID,commit:p.git?.summary.commit||p.source?.commit,ref:p.git?.summary.ref,status:'Check status'}
   // Persist a receipt before contacting Apple, even if a transport timeout
   // interrupts the response. A manual release cannot be requested twice.
   if(call)record(row)
   let result
   try{
    if(p.git){
     await applySource(p.git,{work,targets:gitTargets,confirmed:true})
     result={verified:true,status:action==='link'?'Commit linked':'Created locally'}
    }else if(action==='evidence'){
     const app={id,bundle,game:p.qa.settings.game,crashes:p.qa.settings.crashes}
     const {key,...qa}=p.qa
     checks.save(app,b,qa,p.value,row.at)
     result={verified:true,status:'Testing saved'}
    }else{
     const reply=await apple(call)
     if(action==='release'&&reply?.ok===true&&reply.versionID===call.versionID)row.accepted=true
     if(action==='submit'){
      if(isID(reply?.reviewID))row.reviewID=reply.reviewID
      if(isID(reply?.observedReviewID))row.observedReviewID=reply.observedReviewID
     }
     const current=await read(id,b.appleID)
     const verified=verify(current,p,reply)
     const x=current.production
     const live=verified&&action==='release'&&x?.id===call.versionID&&x.state==='READY_FOR_DISTRIBUTION'&&
      x.build===b.appleID&&x.number===b.number&&x.version===b.version
     const status=!verified?'Check Apple':action==='prepare'?'Draft verified':action==='submit'?'Submitted':live?'In production':'Processing'
     result={verified,live,status,state:live?current.production.state:current.draft?.state}
     if(verified&&call.createVersion)row.versionID=reply.versionID
    }
   }catch(e){
    if(!call)throw e
    result={verified:false,status:'Check Apple'}
   }
   row.status=result.status
   record(row)
   audit({appId:id,at:row.at,build:b.number,action:verbs[action],source:call?'App Store':'Workspace',status:row.status})
   return result
  }finally{writing=false;fs.rmSync(lock,{force:true})}
 }
 async function request(d){
  if(d.op==='load')return load(d)
  if(d.op==='review')return review(d)
  if(d.op==='confirm')return confirm(d)
  throw new ProductionError('Unknown release request.')
 }
 return {request,busy:()=>writing}
}
