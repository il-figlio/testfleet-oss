import {randomUUID} from 'node:crypto'
import {isDeepStrictEqual as same} from 'node:util'

const numeric=x=>typeof x==='string'&&/^\d{1,12}(?:\.\d{1,12}){0,2}$/.test(x)
function tuple(x){const [a=0,b=0,c=0]=x.split('.').map(Number);return [a,b,c]}
function compare(a,b){
 for(const key of ['version','number']){
  const x=tuple(a[key]),y=tuple(b[key])
  for(let i=0;i<x.length;i++)if(x[i]!==y[i])return x[i]-y[i]
 }
 return 0
}
const fresh=(m,at)=>m.online===true&&Number.isFinite(m.at)&&at-m.at<30*60000&&at-m.at>=-60000
function newest(rows){return rows.filter(r=>numeric(r.version)&&numeric(r.number)).sort((a,b)=>compare(b,a))[0]}
function identity(b){return b?{number:b.number,version:b.version,platform:b.platform||'IOS'}:null}
const day=86400000

// A project setting and a compiled product describe different things. A
// simulator, an offline cache or a Git edit alone is never an upload candidate.
export function updates(apps,index,machines=[],now=Date.now()){
 const entries=index?.entries||[]
 return apps.map(a=>{
  const apple=(a.builds||[]).filter(b=>b.platform==='IOS')
  const latest=newest(apple)
  const live=newest(apple.filter(b=>!b.expired&&b.state==='VALID'&&[b.internalState,b.externalState].includes('IN_BETA_TESTING')))
  const due=live?.expires?Date.parse(live.expires):NaN
  const entriesForApp=entries.filter(e=>e.apple===a.id&&e.bundle===a.bundle)
  const sources=[]
  function record(m,projects,artifacts){
   const xcode=newest(projects.map(p=>p.release).filter(p=>p?.platform==='IOS'))
   const products=artifacts.filter(b=>(!b.platform||b.platform==='IOS')&&['archive','ipa','device'].includes(b.kind?.toLowerCase()))
   const local=newest(products.filter(b=>!b.purpose))
   const rehearsal=newest(products.filter(b=>b.purpose==='dry-run'))
   if(!local&&!xcode&&!rehearsal)return
   const checkouts=projects.filter(p=>p.release?.platform==='IOS'&&numeric(p.release.version)&&numeric(p.release.number))
    .map(p=>({branch:p.branch,project:identity(p.release),head:p.head?.slice(0,12)}))
    .sort((a,b)=>compare(b.project,a.project))
   sources.push({host:m.host||m.label,online:fresh(m,now),at:m.at,local:identity(local),kind:local?.kind,project:identity(xcode),
    rehearsal:identity(rehearsal),checkouts,
    edited:projects.some(p=>p.dirty>0),behind:projects.some(p=>p.behind>0),ahead:projects.some(p=>p.ahead>0)})
  }
  for(const e of entriesForApp)for(const c of e.copies)record(c,c.projects||[],c.builds||[])
  const ambiguous=entries.some(e=>e.bundle===a.bundle&&!e.apple)
  if(!ambiguous)for(const m of machines){
   const items=(m.items||[]).filter(b=>b.appId?b.appId===a.id:b.bundle===a.bundle)
   if(!items.length)continue
   const old=sources.find(s=>s.host===m.host)
   const archive=newest(items.filter(b=>!b.purpose&&b.kind==='Archive'&&(!b.platform||b.platform==='IOS')))
   if(old&&archive&&fresh(m,now)&&old.online){
    if(!old.local||compare(archive,old.local)>0){old.local=identity(archive);old.kind=archive.kind}
   }else if(!old)record(m,(m.projects||[]).filter(p=>p.id===a.id),items)
  }
  const available=sources.filter(c=>c.online)
  const best=newest(available.flatMap(c=>[c.local,c.project]).filter(Boolean))
  const unknown=a.error===true||a.checkedAt!=null&&(!Number.isFinite(a.checkedAt)||now-a.checkedAt>1800000||a.checkedAt>now+60000)||apple.some(b=>!numeric(b.number)||!numeric(b.version))||a.builds?.some(b=>b.platform==='?')
  const track=latest&&best?Math.sign(compare(best,latest)):null
  const conflict=best&&available.some(c=>c.project&&compare(c.project,best)!==0)
  const outside=latest?.externalState
  const inside=latest?.internalState
  const needsCompliance=[inside,outside].includes('MISSING_EXPORT_COMPLIANCE')
  const pendingExternal=latest?.audienceLabels?.some(label=>['Public link','External'].includes(label))&&
    ['BETA_APPROVED','READY_FOR_BETA_TESTING'].includes(outside)&&latest.autoNotify===false
  const newer=latest&&live&&compare(latest,live)>0&&!latest.expired
  const expiring=Number.isFinite(due)&&due-now<=7*day&&due>now
  let state='unknown'
  if(!unknown){
   if(!latest&&best)state='first'
   else if(latest&&!latest.expired&&needsCompliance)state='compliance'
   else if(latest&&!latest.expired&&outside==='BETA_REJECTED')state='rejected'
   else if(latest&&!latest.expired&&pendingExternal)state='notify'
   else if(latest&&latest.state==='PROCESSING')state='processing'
   else if(latest&&['INVALID','FAILED'].includes(latest.state))state='failed'
   else if(track>0)state='localAhead'
   else if(latest&&!latest.expired&&['WAITING_FOR_BETA_REVIEW','IN_BETA_REVIEW'].includes(outside))state='review'
   else if(newer||latest&&!live&&latest.state==='VALID'&&!latest.expired)state='unreleased'
   else if(latest&&!live&&latest.expired)state='expired'
   else if(expiring)state='expiring'
   else if(track<0)state='appleAhead'
   else if(conflict)state='different'
   else if(track===0)state='same'
   else if(latest)state='appleOnly'
  }
  return {id:a.id,state,sources,latest:identity(latest),live:identity(live),best:identity(best),conflict:!!conflict,
   expires:live?.expires||null,expiring:!!expiring}
 })
}

// Same public US store lookup for every workspace. No machine, app or
// account information is sent to Apple. Fall back to local comparisons offline.
export function xcodeStore(fetcher=fetch,now=Date.now){
 let store,requested=-Infinity
 async function refresh(){
  if(now()-requested<(store?21600000:900000))return
  requested=now()
  try{
   const r=await fetcher('https://itunes.apple.com/lookup?id=497799835&country=us',{redirect:'error',signal:AbortSignal.timeout(6000)})
   if(!r.ok)return
   const items=(await r.json()).results
   if(items?.length!==1)return
   const x=items[0]
   if(x.bundleId==='com.apple.dt.Xcode'&&x.trackId===497799835&&numeric(x.version)&&numeric(x.minimumOsVersion)){
    store={version:x.version,minimum:x.minimumOsVersion,at:now()}
   }
  }catch{}
 }
 return {refresh,get:()=>store&&now()-store.at<86400000?store:null}
}

export function xcodeVersions(machines,sources=[],now=Date.now(),store=null){
 const hosts=new Map()
 for(const m of [...machines,...sources]){
  const match=/^Xcode\s+(\d+(?:\.\d+){0,2})\s*$/i.exec(m.tools?.xcodebuild||'')
  const host=m.host||m.label
  if(!host||!match||!numeric(match[1])||!fresh(m,now))continue
  const old=hosts.get(host),mac=m.tools?.macOS
  if(!old||old.at<=m.at)hosts.set(host,{host,version:match[1],at:m.at,mac:numeric(mac)?mac:old?.mac,number:'0'})
 }
 const list=[...hosts.values()],highest=newest(list)
 const diff=(a,b)=>compare({version:a,number:'0'},{version:b,number:'0'})
 return list.map(m=>{
  const update=!!store&&diff(m.version,store.version)<0
  return {host:m.host,version:m.version,latest:highest.version,behind:compare(m,highest)<0||update,
   update,store:store?.version,minimum:store?.minimum,mac:m.mac,
   compatible:store&&m.mac?diff(m.mac,store.minimum)>=0:null}
 })
}

export {releaseTargets} from "./access.mjs"

export function releaseApproval(target,{commit,version,number}){
 return [target.id,commit,version,number,...(target.internalTestingOnly===true?['internal']:[])].join('/')
}

export class UpdateError extends Error {}
function check(ok,reason='Update review changed. Review the build again.'){
 if(!ok)throw new UpdateError(reason)
}
export function updateReviews(work,runner,targets,{now=Date.now,audit=()=>{}}={}){
 const pending=new Map()
 let state=null
 const active=()=>!!state||[...targets().values()].some(t=>runner.history(t.repo)[0]?.status==='running')
 function lookup(id){
  const app=work.apps().find(a=>a.id===id),target=targets().get(id)
  check(app?.bundle&&target,'Enable release reviews for this project on the workspace Mac.')
  return {...target,bundle:app.bundle}
 }
 async function plan(d){
  check(['ship','dry-run'].includes(d.action))
  const target=lookup(d.id)
  check(!active(),'Another release is running.')
  const result=await runner.plan(target.repo)
  const {approval,commit,number,version,branch,name,bundle,group}=result
  check(name===target.name&&bundle===target.bundle&&typeof group==='string'&&group&&
   (!target.group||target.group===group)&&(!target.branch||target.branch===branch)&&
   /^[a-f0-9]{40,64}$/.test(commit)&&numeric(version)&&/^[1-9]\d*$/.test(number)&&
   approval===releaseApproval(target,result))
  check(same(target,lookup(d.id))&&!active())
  const token=randomUUID(),until=now()+90000
  const phrase=d.action==='ship'?'SHIP '+number:''
  pending.clear()
  pending.set(token,{target,approval,until,phrase,action:d.action})
  return {token,until,action:d.action,id:d.id,commit,number,version,branch,name,bundle,group,phrase}
 }
 function confirm(d){
  const review=pending.get(d.token)
  pending.delete(d.token)
  check(review&&review.until>now()&&review.action===d.action&&d.phrase===review.phrase&&review.target.id===d.id&&
   same(lookup(d.id),review.target)&&!active())
  const job={id:d.id,action:d.action}
  state=job
  let finished=false
  function record(status){audit({appId:d.id,action:d.action,at:now(),source:'Release',status})}
  function done(ok){
   if(finished)return
   finished=true
   if(state===job)state=null
   record(ok?'Completed':'Failed')
  }
  record('Started')
  try{runner.run(review.target.repo,d.action,review.approval,done)}catch(e){done(false);throw e}
  return {started:true}
 }
 function status(id){
  const t=lookup(id)
  const records=runner.history(t.repo)
  return {active:state?.id===id||records[0]?.status==='running',records}
 }
 return {active,plan,confirm,status}
}
