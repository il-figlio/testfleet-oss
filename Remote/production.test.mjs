import {test} from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {randomUUID} from 'node:crypto'
import {execFileSync} from 'node:child_process'
import {production,ProductionError} from './production.mjs'
import {buildKey,releaseChecks} from './release-checks.mjs'

const id='1234',bundle='example.test.release',build='upload-12'
const date='2031-02-01T02:15:00+02:00',friday='2031-02-07T18:00:00.000Z'
const pick={number:'12',version:'1.4',platform:'IOS',date}
const beta={...pick,appleID:build,state:'VALID',eligible:true,expired:false,expires:'2031-05-01T00:00:00Z',
 audience:'APP_STORE_ELIGIBLE',internalState:'IN_BETA_TESTING',externalState:'READY_FOR_BETA_SUBMISSION'}
const draft={id:'version-14',build,number:'12',version:'1.4',state:'PREPARE_FOR_SUBMISSION',releaseType:'MANUAL'}
const live={id:'version-13',build:'upload-11',number:'11',version:'1.3',state:'READY_FOR_DISTRIBUTION'}
const answers={device:true,devices:[],saves:'none',game:false,minutes:0,note:'On device',offline:true,
 policy:true,disclosures:true,blockers:true,crashes:true,support:true}
const flags={...pick,id,bundle,build,revision:1,flags:{newMenu:false}}
const ok={ok:true,versionID:draft.id}
const readJSON=f=>JSON.parse(fs.readFileSync(f,'utf8'))

// Each workspace has a private ledger, clock, archive reader and Apple double.
// No helper, account, live lab, signing target or network connection is needed.
function fixture(t){
 const dir=fs.mkdtempSync(path.join(os.tmpdir(),'testfleet-release-'))
 t.after(()=>fs.rmSync(dir,{recursive:true,force:true}))
 const file=name=>path.join(dir,name)
 const f={dir,file,clock:Date.parse('2031-02-03T12:00:00Z'),reads:[],writes:[],events:[],records:[],
  apps:[{id,bundle,builds:[{...beta}]}],
  state:{id,bundle,name:'Sample',revision:'rev-1',builds:[{...beta}],candidate:{...beta},
   draft:{...draft},production:{...live},checks:[{key:'metadata',state:'pass'}],reviews:[],
   crashes:{available:true,count:0},game:false,canPrepare:true,canCreate:false,canSubmit:true,canRelease:false}}
 f.put=(name,x)=>fs.writeFileSync(file(name),JSON.stringify(x))
 f.work={file,apps:()=>structuredClone(f.apps),runRoot:file('runs'),productionProject:app=>app===id?f.repo:null}
 f.options={now:()=>f.clock,audit:event=>f.events.push(event),labRoot:file('lab'),records:async query=>{
  f.recordQuery=query
  return f.records
 }}
 async function apple(q){
  if(q.op==='store'){
   f.reads.push(q)
   const s=structuredClone(f.state)
   if(q.build)s.candidate=s.builds.find(b=>b.appleID===q.build)??null
   await f.onRead?.(s,q)
   return s
  }
  f.writes.push(structuredClone(q))
  return f.onWrite?.(q)
 }
 f.restart=()=>Object.assign(f,production(f.work,apple,()=>new Map(),f.options))
 f.restart()
 f.load=(extra={})=>f.request({op:'load',id,...extra})
 f.review=async(action,extra={},s)=>{
  s??=await f.load()
  const target=extra.scope==='production'?{build:s.production?.build,candidate:s.candidate?.appleID}:
   {build:s.candidate?.appleID,qaKey:s.qa?.key}
  return f.request({op:'review',id,action,revision:s.revision,...target,...extra})
 }
 f.confirm=preview=>f.request({...preview,op:'confirm'})
 f.save=async(value=answers)=>{
  const p=await f.review('evidence',{value})
  assert.equal(p.phrase,'')
  assert.deepEqual(await f.confirm(p),{verified:true,status:'Testing saved'})
  return (await f.load()).qa
 }
 f.approve=async()=>{
  await f.save()
  f.state.draft.state='PENDING_DEVELOPER_RELEASE'
  f.state.canRelease=true
  f.state.canSubmit=false
 }
 f.history=()=>readJSON(file('production-history.json'))
 return f
}
function expected(op){
 return {op,app:id,bundle,build,expectedNumber:beta.number,expectedVersion:beta.version,
  expectedPlatform:'IOS',expectedDate:date,expectedRevision:'rev-1',versionID:draft.id}
}

test('exact native selection survives a newer upload and resolves an uncached build by its full tuple',async t=>{
 const f=fixture(t),newer={...beta,number:'13',appleID:'upload-13'}
 f.state.builds.unshift(newer)
 f.state.candidate=newer
 assert.equal((await f.load({selection:pick})).candidate.appleID,build)
 assert.deepEqual(f.reads,[{op:'store',app:id,bundle,build}])
 f.apps[0].builds=[]
 const result=await f.load({selection:pick})
 assert.equal(result.candidate.appleID,build)
 assert.deepEqual(f.reads.slice(-2).map(r=>r.build),[undefined,build])
 assert.equal(result.production.build,live.build)
 assert.equal(result.qa.ready,false)
 assert.equal(result.source.available,false)
 assert.deepEqual(result.history,[])
 assert.equal(f.writes.length,0)
 assert.deepEqual(fs.readdirSync(f.dir),[])
})

test('unknown, stale, duplicate, non-iOS and cross-app selections fail closed',async t=>{
 const f=fixture(t)
 for(const change of [{version:'1.3'},{number:'13'},{date:'2031-02-01'},{date:'invalid'},{platform:'MAC_OS'}])
  await assert.rejects(f.load({selection:{...pick,...change}}),ProductionError)
 for(const options of [{id:'999'},{id:null},{build:'absent'},{build:[]},{build:'upload-11',selection:pick}])
  await assert.rejects(f.load(options),ProductionError)
 for(const mutate of [s=>s.id='999',s=>s.bundle='example.other',s=>s.revision='',
  s=>s.candidate.number='15',s=>s.candidate.appleID='other',s=>s.builds.push({...beta}),
  s=>s.builds.push({...beta,appleID:'same-upload'})]){
  f.onRead=s=>{s.candidate={...s.candidate};mutate(s)}
  await assert.rejects(f.load({selection:pick}),ProductionError)
 }
 f.onRead=()=>f.apps[0].bundle='example.other'
 await assert.rejects(f.load(),ProductionError)
 assert.equal(f.writes.length,0)
})

test('manual draft pins Apple identity and timing and verifies the attachment before reporting success',async t=>{
 const f=fixture(t)
 f.state.draft={...draft,build:null,number:null,releaseType:'AFTER_APPROVAL'}
 const p=await f.review('prepare')
 assert.equal(p.phrase,'PREPARE 12')
 assert.equal(p.createVersion,false)
 assert.equal(p.releaseAt,null)
 assert.equal(p.previous.build,null)
 assert.equal(f.writes.length,0)
 f.onWrite=()=>{f.state.draft={...draft};return ok}
 const result=await f.confirm(p)
 assert.equal(result.status,'Draft verified')
 assert.equal(result.verified,true)
 assert.equal(result.live,false)
 assert.deepEqual(f.writes,[expected('storePrepare')])
 await assert.rejects(f.review('prepare'),/already saved/)
 await assert.rejects(f.confirm(p),ProductionError)
 assert.equal(f.writes.length,1)
})

test('creating a new version and scheduling Friday both require explicit review of the exact future time',async t=>{
 const f=fixture(t)
 f.state.draft=null
 f.state.canCreate=true
 await assert.rejects(f.review('prepare'),ProductionError)
 const options={createVersion:true,releaseAt:friday}
 for(const releaseAt of ['2031-02-02T10:00:00.000Z','2031-02-30T18:00:00.000Z','2031-02-07T18:00','2031-02-07T18:00:01.000Z',42])
  await assert.rejects(f.review('prepare',{...options,releaseAt}),ProductionError)
 const p=await f.review('prepare',options)
 assert.equal(p.phrase,'SCHEDULE 12')
 assert.equal(p.releaseAt,friday)
 assert.equal(p.createVersion,true)
 f.onWrite=()=>{
  f.state.draft={...draft,releaseType:'SCHEDULED',earliestReleaseDate:friday}
  f.state.canCreate=false
  return ok
 }
 const result=await f.confirm(p)
 assert.equal(result.verified,true)
 const call=expected('storePrepare')
 delete call.versionID
 assert.deepEqual(f.writes,[{...call,...options}])
 await assert.rejects(f.review('prepare',{releaseAt:friday}),/already saved/)
 await assert.rejects(f.review('prepare',{createVersion:true}),ProductionError)
 await f.save()
 const submit=await f.review('submit')
 f.clock=Date.parse(friday)
 await assert.rejects(f.confirm(submit),ProductionError)
 assert.equal(f.writes.length,1)
})

test('schedule changes and submit timing are checked against the Apple readback',async t=>{
 const f=fixture(t)
 const p=await f.review('prepare',{releaseAt:friday})
 f.onWrite=()=>ok // accepted, but manual release is still selected
 assert.equal((await f.confirm(p)).verified,false)
 assert.deepEqual(f.writes,[{...expected('storePrepare'),releaseAt:friday}])
 await f.save()
 f.state.draft.releaseType='AFTER_APPROVAL'
 await assert.rejects(f.review('submit'),ProductionError)
 f.state.draft={...draft,releaseType:'SCHEDULED',earliestReleaseDate:new Date(f.clock+60000).toISOString()}
 const preview=await f.review('submit')
 f.clock+=61000
 await assert.rejects(f.confirm(preview),/timing/)
 assert.equal(f.writes.length,1)
})

test('submit requires passing Apple and owner checks for this exact version and verifies the actual review',async t=>{
 const f=fixture(t)
 await assert.rejects(f.review('submit'),/testing checklist/)
 await f.save()
 for(const extra of [{canSubmit:false},{checks:[]},{checks:[{state:'pending'}]},{draft:{...draft,build:'another'}},
  {draft:{...draft,number:'11'}},{draft:{...draft,version:'1.3'}}]){
  const before=f.state
  f.state={...before,...extra}
  await assert.rejects(f.review('submit'),ProductionError)
  f.state=before
 }
 const p=await f.review('submit')
 assert.equal(p.phrase,'SUBMIT 12')
 f.onWrite=()=>{
  f.state.reviews=[{id:'review-1',versionID:draft.id,state:'WAITING_FOR_REVIEW'}]
  return {...ok,reviewID:'review-1'}
 }
 const result=await f.confirm(p)
 assert.equal(result.status,'Submitted')
 assert.equal(result.verified,true)
 assert.equal(result.live,false)
 assert.deepEqual(f.writes,[expected('storeSubmit')])
 assert.deepEqual(f.events.at(-1),{appId:id,at:f.clock,build:'12',action:'Submit for review',source:'App Store',status:'Submitted'})
})

test('an unrelated Apple submission, different build or unaccepted write is never reported as submitted',async t=>{
 for(const change of [s=>s.reviews[0].id='different',s=>s.reviews[0].versionID='different',
  s=>s.draft.build='another',s=>s.draft.number='11',s=>s.draft.version='1.3',s=>s.draft.id='other',()=>false]){
  const f=fixture(t)
  await f.save()
  f.onWrite=()=>{
   f.state.reviews=[{id:'review-1',versionID:draft.id,state:'WAITING_FOR_REVIEW'}]
   return {...ok,ok:change(f.state)!==false,reviewID:'review-1'}
  }
  const result=await f.confirm(await f.review('submit'))
  assert.equal(result.verified,false)
  assert.equal(result.status,'Check Apple')
  assert.equal(f.events.at(-1).status,'Check Apple')
 }
})


test('release needs manual Apple approval and a valid exact build, even when the beta ended',async t=>{
 const f=fixture(t)
 await f.save()
 await assert.rejects(f.review('release'),ProductionError)
 f.state.canRelease=true
 await assert.rejects(f.review('release'),ProductionError)
 f.state.draft.state='PENDING_DEVELOPER_RELEASE'
 for(const patch of [{build:'another'},{version:'1.3'},{number:'11'},{releaseType:'SCHEDULED'},{releaseType:'AFTER_APPROVAL'}]){
  const original=f.state.draft
  f.state.draft={...original,...patch}
  await assert.rejects(f.review('release'),ProductionError)
  f.state.draft=original
 }
 for(const patch of [{state:'PROCESSING'},{audience:'INTERNAL_ONLY'},{platform:'MAC_OS'}]){
  f.onRead=s=>{Object.assign(s.builds[0],patch);s.candidate=s.builds[0]}
  await assert.rejects(f.review('release'),ProductionError)
 }
 f.onRead=s=>{Object.assign(s.builds[0],{expired:true,eligible:false,internalState:'EXPIRED'});s.candidate=s.builds[0]}
 assert.equal((await f.review('release')).build,build)
 f.onRead=null
 f.state.reviews=[{id:'open-review',state:'IN_REVIEW'}]
 await assert.rejects(f.review('release'),ProductionError)
 assert.equal(f.writes.length,0)
})

test('a release receipt survives timeout, inconclusive readback, wrong response version and restart',async t=>{
 for(const outcome of ['timeout','apple-pending','wrong-version','lost-read']){
  const f=fixture(t)
  await f.approve()
  let receipt
  f.onWrite=()=>{
   receipt=f.history()[0]
   if(outcome==='timeout')throw Error('timeout')
   if(outcome==='lost-read')f.onRead=()=>{throw Error('connection lost')}
   return outcome==='wrong-version'?{...ok,versionID:'other'}:ok
  }
  const p=await f.review('release')
  assert.equal(p.phrase,'RELEASE 12')
  const r=await f.confirm(p)
  assert.equal(receipt.status,'Check status')
  assert.equal(receipt.versionID,draft.id)
  assert.equal(receipt.build,build)
  assert.equal(r.verified,false)
  assert.ok(!r.live)
  assert.equal(r.status,'Check Apple')
  assert.equal(f.history()[0].versionID,draft.id)
  f.onRead=null
  f.restart()
  assert.equal((await f.load()).releaseRequested,true)
  await assert.rejects(f.review('release'),/already been requested/)
  await assert.rejects(f.confirm(p),ProductionError)
  assert.deepEqual(f.writes,[expected('storeRelease')])
  assert.equal(f.events.at(-1).status,'Check Apple')
 }
})

test('a damaged release ledger cannot be silently overwritten or bypassed by an existing approval',async t=>{
 const f=fixture(t)
 await f.approve()
 const p=await f.review('release')
 f.put('production-history.json',{error:'invalid'})
 await assert.rejects(f.confirm(p),/release history/)
 assert.deepEqual(f.history(),{error:'invalid'})
 assert.deepEqual(f.writes,[])
 assert.equal(f.busy(),false)
})

test('processing is distinct from an exact public release, even with a mismatched live version',async t=>{
 for(const outcome of ['PROCESSING_FOR_DISTRIBUTION','PROCESSING_FOR_APP_STORE','wrong-public-version','READY_FOR_DISTRIBUTION']){
  const f=fixture(t),published=outcome==='READY_FOR_DISTRIBUTION'
  await f.approve()
  f.onWrite=()=>{
   if(published){
    f.state.production={...draft,state:outcome}
    f.state.draft=null
   }else if(outcome==='wrong-public-version'){
    f.state.production={...live,build}
    f.state.draft.state='PROCESSING_FOR_DISTRIBUTION'
   }else f.state.draft.state=outcome
   return ok
  }
  const result=await f.confirm(await f.review('release'))
  assert.equal(result.verified,true)
  assert.equal(result.live,published)
  assert.equal(result.status,published?'In production':'Processing')
  assert.deepEqual(f.writes,[expected('storeRelease')])
  assert.equal((await f.load()).history[0].status,result.status)
 }
})

test('the production and candidate scopes cannot be interchanged',async t=>{
 const f=fixture(t)
 for(const action of ['prepare','submit','release','evidence'])
  await assert.rejects(f.review(action,{scope:'production'}),ProductionError)
 for(const action of ['tag','hotfix']){
  await assert.rejects(f.review(action),ProductionError)
  await assert.rejects(f.review(action,{scope:'production',build}),ProductionError)
  await assert.rejects(f.review(action,{scope:'production',commit:'a'.repeat(40)}),ProductionError)
 }
 await assert.rejects(f.review('evidence',{scope:'selection',value:answers}),ProductionError)
 await assert.rejects(f.review('unknown'),ProductionError)
 await assert.rejects(f.request({op:'send',id}),ProductionError)
 f.state.production.state='PROCESSING_FOR_DISTRIBUTION'
 await assert.rejects(f.review('tag',{scope:'production'}),ProductionError)
 assert.deepEqual(f.writes,[])
 assert.deepEqual(f.events,[])
})

test('single-use approval expires before or during the recheck and is bound to app, action, build and phrase',async t=>{
 const f=fixture(t)
 await f.approve()
 for(const bad of [{id:'other'},{action:'submit'},{build:'other'},{scope:'production'},{phrase:'RELEASE 11'}]){
  const p=await f.review('release')
  await assert.rejects(f.confirm({...p,...bad}),ProductionError)
  await assert.rejects(f.confirm(p),ProductionError)
 }
 const old=await f.review('release')
 const next=await f.review('release')
 await assert.rejects(f.confirm(old),ProductionError)
 f.clock=next.until
 await assert.rejects(f.confirm(next),ProductionError)
 const p=await f.review('release')
 f.onRead=()=>{f.clock=p.until+1}
 await assert.rejects(f.confirm(p),ProductionError)
 assert.equal(f.busy(),false)
 assert.deepEqual(f.writes,[])
})

test('a simultaneous confirmation never gets a second write and cannot be retried without fresh review',async t=>{
 const f=fixture(t)
 await f.approve()
 const p=await f.review('release')
 let entered,finish
 const started=new Promise(resolve=>{entered=resolve}),gate=new Promise(resolve=>{finish=resolve})
 f.onWrite=async()=>{entered();await gate;return ok}
 const first=f.confirm(p)
 let other
 try{
  await Promise.race([started,first.then(()=>assert.fail('release was not sent'))])
  assert.equal(f.busy(),true)
  await assert.rejects(f.confirm(p),ProductionError)
  other=await f.review('evidence',{value:answers})
  await assert.rejects(f.confirm(other),ProductionError)
  await assert.rejects(f.review('release'),/already been requested/)
 }finally{finish()}
 await first
 assert.equal(f.busy(),false)
 await assert.rejects(f.confirm(other),ProductionError)
 assert.equal(f.writes.length,1)
 assert.equal(f.history().filter(r=>r.action==='release').length,1)
})

test('review is invalidated by fresh Apple metadata, changed timing, flags, crash counts or saved proof',async t=>{
 for(const mutate of [
  f=>f.state.revision='rev-2',f=>f.state.draft.releaseType='SCHEDULED',
  f=>f.state.draft.number='13',f=>f.state.crashes.count++,f=>f.put('build-flags.json',[flags]),
  f=>{const saved=readJSON(f.file('production-checks.json'));saved[0].value.note='Changed';f.put('production-checks.json',saved)},
  f=>f.put('production-policy.json',{[id]:{bundle,game:false,devices:['iPhone']}})
 ]){
  const f=fixture(t)
  await f.save()
  const p=await f.review('submit')
  mutate(f)
  await assert.rejects(f.confirm(p),ProductionError)
  assert.deepEqual(f.writes,[])
  assert.equal(f.events.length,1)
 }
})

test('equivalent Apple and flag payloads in a different JSON field order preserve valid approval',async t=>{
 const f=fixture(t)
 f.put('build-flags.json',[{...flags,flags:{alpha:true,beta:false}}])
 await f.save()
 const {token,action,phrase}=await f.review('submit')
 f.state.crashes={count:0,available:true}
 f.put('build-flags.json',[{...flags,flags:{beta:false,alpha:true}}])
 f.onWrite=()=>{f.state.draft.state='IN_REVIEW';return {...ok,reviewID:'review-1'}}
 const result=await f.confirm({id,build,action,phrase,token})
 assert.equal(result.status,'Submitted')
 assert.deepEqual(f.writes,[expected('storeSubmit')])
})

test('confirmed testing and audit are scoped and private; omitted or edited payloads cannot replace reviewed answers',async t=>{
 const f=fixture(t)
 const value={...answers,note:'  Only in local evidence  '}
 const p=await f.review('evidence',{value})
 value.note='Changed after preview'
 await f.confirm({...p,value:{...answers,note:'Changed in confirmation'}})
 const s=await f.load()
 assert.equal(s.qa.value.note,'Only in local evidence')
 assert.equal(s.qa.ready,true)
 assert.equal(s.qa.revision,1)
 assert.deepEqual(f.events,[{appId:id,at:f.clock,build:'12',action:'Save testing',source:'Workspace',status:'Testing saved'}])
 for(const file of ['production-checks.json','production-history.json'])
  assert.equal(fs.statSync(f.file(file)).mode&0o777,0o600)
 const serialized=JSON.stringify([s.history,f.history(),f.events])
 for(const hidden of [p.token,'Only in local evidence','Changed after preview',f.dir])
  assert.ok(!serialized.includes(hidden))
 assert.deepEqual(f.writes,[])
 f.state.candidate=null
 assert.equal((await f.load()).qa,null)
 f.state.candidate={...beta,appleID:'build-13',number:'13'}
 f.state.builds.push(f.state.candidate)
 const fresh=await f.load()
 assert.equal(fresh.qa.revision,0)
 assert.equal(fresh.qa.ready,false)
 assert.equal(fresh.qa.value.note,'')
})


test('game policy requires both named devices, 600 minutes and a passing save upgrade',async t=>{
 const f=fixture(t)
 const devices=['iPhone 17 Pro','Duo']
 f.put('production-policy.json',{[id]:{bundle,game:true,devices}})
 const ready={...answers,game:true,minutes:600,saves:'pass',devices}
 await assert.rejects(f.review('evidence',{value:answers}),/gameplay/)
 await assert.rejects(f.review('evidence',{value:{...ready,saves:'none'}}),/save upgrades/)
 await assert.rejects(f.review('evidence',{value:{...ready,devices:['iPad']}}),ProductionError)
 const missing=await f.save({...ready,minutes:599,saves:'failed',devices:[devices[0]]})
 assert.equal(missing.ready,false)
 assert.deepEqual(missing.checks.filter(c=>c.state!=='pass').map(c=>c.key),['device/Duo','saves','play'])
 assert.equal(missing.checks.find(c=>c.key==='saves').state,'failed')
 await assert.rejects(f.review('submit'),/testing checklist/)
 const qa=await f.save({...ready,devices:['Duo','iPhone 17 Pro','Duo']})
 assert.equal(qa.ready,true)
 assert.equal(qa.revision,2)
 assert.deepEqual(qa.value.devices,devices)
 assert.equal((await f.review('submit')).number,'12')
 assert.equal(f.writes.length,0)
 f.state.game=true
 f.put('production-policy.json',{[id]:{bundle,game:false,devices:[]}})
 await assert.rejects(f.review('evidence',{value:answers}),/gameplay/)
})

test('policy and owner input validation reject malformed or cross-bundle records',t=>{
 const f=fixture(t),check=releaseChecks(f.work,f.options)
 assert.deepEqual(buildKey(f.state,beta),{id,bundle,build,...pick})
 for(const patch of [{game:1},{minutes:-1},{minutes:1},{game:true,minutes:600.5},{game:true,minutes:600001},
  {support:0},{saves:'ok'},{note:'x'.repeat(501)},{note:'bad\0data'},{devices:'phone'}])
  assert.throws(()=>check.plan(f.state,beta,{...answers,...patch}),ProductionError)
 for(const patch of [{bundle:'other'},{devices:['A','A']},{devices:[' ']},{devices:Array.from({length:13},(_,i)=>String(i))}]){
  f.put('production-policy.json',{[id]:{bundle,game:false,devices:[],...patch}})
  assert.throws(()=>check.state(f.state,beta),ProductionError)
 }
 assert.deepEqual(f.writes,[])
})

test('proof uses compare-and-save and cannot survive a new flag, crash count or device policy without recheck',async t=>{
 const f=fixture(t),check=releaseChecks(f.work,f.options)
 const initial=check.state(f.state,beta)
 const qa=await f.save()
 assert.equal(qa.ready,true)
 assert.throws(()=>check.save(f.state,beta,initial,answers,f.clock),ProductionError)
 for(const change of [
  ()=>f.put('build-flags.json',[flags]),
  ()=>f.put('build-flags.json',[{...flags,flags:{newMenu:true}}]),
  ()=>f.state.crashes.count++,
  ()=>f.put('production-policy.json',{[id]:{bundle,game:false,devices:['Duo']}})
 ]){
  change()
  const stale=(await f.load()).qa
  assert.equal(stale.stale,true)
  assert.equal(stale.ready,false)
  assert.ok(stale.checks.some(c=>c.key==='changed'&&c.state==='pending'))
  await assert.rejects(f.review('submit'),/testing checklist/)
  const refreshed=await f.save({...answers,devices:stale.settings.devices})
  assert.equal(refreshed.stale,false)
  assert.equal(refreshed.ready,true)
  assert.notEqual(refreshed.key,stale.key)
 }
 assert.equal((await f.review('submit')).flags,1)
})

test('duplicate and mismatched evidence or flags never count for this upload',async t=>{
 const f=fixture(t)
 await f.save()
 for(const record of [[flags,flags],[{...flags,id:'other'}],[{...flags,build:'different'}],
  [{...flags,date:'different'}],[{...flags,flags:{newMenu:1}}]]){
  f.put('build-flags.json',record)
  await assert.rejects(f.load(),ProductionError)
 }
 f.put('build-flags.json',[{...flags,version:'1.3'}])
 assert.equal((await f.load()).qa.ready,true)
 const [row]=readJSON(f.file('production-checks.json'))
 for(const records of [[row,row],[{...row,key:{...row.key,date:'different'}}],{}]){
  f.put('production-checks.json',records)
  await assert.rejects(f.load(),ProductionError)
 }
 assert.deepEqual(f.writes,[])
})

test('lab and archive results are filtered, limited and redacted and do not attest owner testing',async t=>{
 const f=fixture(t)
 function lab(data){
  const dir=path.join(f.options.labRoot,randomUUID())
  fs.mkdirSync(dir,{recursive:true})
  fs.writeFileSync(path.join(dir,'run.json'),JSON.stringify(data))
 }
 const r={bundle,build:12,version:'1.4',at:1,device:'Duo',previous:11,status:'done',
  assertions:[{ok:true,note:'private'},{ok:false}],documentsRetained:true,save:'private',screenshot:'private'}
 for(let at=1;at<=7;at++)lab({...r,at})
 for(const patch of [{bundle:'other'},{version:'1.3'},{build:13}])lab({...r,at:99,...patch})
 const archive={bundle,build:'12',version:'1.4',head:'a'.repeat(40),source:'embedded',machine:'Mac',mode:'ship',
  artifact:{binarySHA256:'f'.repeat(64),path:'private'},checks:[{ok:true,log:'private'}],path:'private'}
 f.records=[{...archive,mode:'dry-run',head:'private'},{...archive,bundle:'other',head:'private'},
  {...archive,version:'1.3',head:'private'},{...archive,build:'13',head:'private'},...Array(4).fill(archive)]
 const s=await f.load(),{lab:runs,archives}=s.evidence
 assert.deepEqual(f.recordQuery,{bundle})
 assert.deepEqual(runs.map(v=>v.at),[7,6,5,4,3,2])
 assert.deepEqual(runs[0],{at:7,device:'Duo',previous:11,status:'done',passed:1,total:2,documentsRetained:true})
 assert.equal(archives.length,3)
 assert.deepEqual(archives[0],{head:archive.head,source:'embedded',hash:archive.artifact.binarySHA256,passed:1,checks:1,machine:'Mac'})
 assert.ok(!JSON.stringify(s.evidence).includes('private'))
 assert.equal(s.qa.ready,false)
})

test('missing lab and archive evidence do not hide Apple state or grant release readiness',async t=>{
 const f=fixture(t)
 const dir=path.join(f.options.labRoot,randomUUID())
 fs.mkdirSync(dir,{recursive:true})
 fs.writeFileSync(path.join(dir,'run.json'),'{')
 f.options.records=async()=>{throw Error('unavailable')}
 f.restart()
 const s=await f.load()
 assert.equal(s.evidence.archivesUnavailable,true)
 assert.equal(s.evidence.labUnavailable,true)
 assert.equal(s.qa.ready,false)
 assert.equal(s.production.build,live.build)
 assert.deepEqual(f.writes,[])
})


// Local, disposable Git fixture only. It has no remotes, signing identity or
// connection to the working checkout. Its live commit deliberately trails HEAD.
function sourceFixture(f){
 f.repo=f.file('project')
 fs.mkdirSync(f.repo)
 const git=(...args)=>execFileSync('/usr/bin/git',['-c','core.hooksPath=/dev/null',...args],{
  cwd:f.repo,encoding:'utf8',env:{PATH:'/usr/bin:/bin',HOME:f.dir,GIT_CONFIG_NOSYSTEM:'1'}
 }).trim()
 git('init','-q','-b','main')
 for(const [k,v] of [['user.name','Fixture'],['user.email','fixture@example.invalid'],['tag.gpgSign','false']])
  git('config','--local',k,v)
 const commit=name=>{
  git('commit','--allow-empty','-q','-m',name)
  return git('rev-parse','HEAD')
 }
 const publicCommit=commit('Public release'),head=commit('Next beta')
 function ship(version,sha,mode='ship'){
  const dir=path.join(f.work.runRoot,version.build)
  fs.mkdirSync(dir,{recursive:true})
  fs.writeFileSync(path.join(dir,'run.json'),JSON.stringify({
   id:version.build,appId:id,appName:f.state.name,bundle,appleID:version.build,repoPath:f.repo,mode,status:'succeeded',
   buildNumber:Number(version.number),version:version.version,commit:sha.slice(0,8),
   archivedBuild:Number(version.number),archivedCommit:sha,testedCommit:sha
  }))
 }
 ship(live,publicCommit)
 return {git,publicCommit,head,ship}
}

test('a reviewed candidate commit link remains distinct from the live release and never publishes',async t=>{
 const f=fixture(t),{head,git}=sourceFixture(f)
 const p=await f.review('link',{commit:head})
 assert.equal(p.phrase,'LINK 12')
 assert.equal(p.source.commit,head)
 assert.ok(!JSON.stringify(p).includes(f.repo))
 const result=await f.confirm(p)
 assert.equal(result.status,'Commit linked')
 const s=await f.load()
 assert.equal(s.source.commit,head)
 assert.equal(s.source.verified,false)
 assert.equal(s.source.linked,true)
 assert.equal(git('tag','--list'),'')
 assert.equal(git('remote'),'')
 assert.deepEqual(f.writes,[])
 await assert.rejects(f.confirm(p),ProductionError)
})

test('only the Apple live version gets a local production tag and hotfix branch at its verified shipped commit',async t=>{
 const f=fixture(t),{git,publicCommit,head,ship}=sourceFixture(f)
 ship(draft,head)
 const before=await f.load()
 assert.equal(before.liveSource.commit,publicCommit)
 assert.equal(before.liveSource.verified,true)
 assert.equal(before.source.commit,head)
 for(const [action,prefix] of [['tag','refs/tags/'],['hotfix','refs/heads/']]){
  if(action==='hotfix')f.state.candidate=null // TestFlight access may have ended.
  const p=await f.review(action,{scope:'production'})
  assert.equal(p.phrase,action.toUpperCase()+' 11')
  assert.equal(p.build,live.build)
  assert.equal(p.source.commit,publicCommit)
  assert.ok(!JSON.stringify(p).includes(f.repo))
  const result=await f.confirm(p)
  assert.equal(result.verified,true)
  assert.equal(git('rev-parse',prefix+p.source.ref+'^{commit}'),publicCommit)
  assert.equal(f.history()[0].commit,publicCommit)
  assert.equal(f.history()[0].build,live.build)
 }
 const s=await f.load()
 assert.equal(s.liveSource.tagged,true)
 assert.equal(s.liveSource.branched,true)
 assert.equal(git('rev-parse','HEAD'),head)
 assert.equal(git('branch','--show-current'),'main')
 assert.equal(git('remote'),'')
 assert.deepEqual(f.writes,[])
})

test('changed ship evidence invalidates Apple approval even if the Apple revision stays unchanged',async t=>{
 const f=fixture(t),{head,publicCommit,ship}=sourceFixture(f)
 ship(draft,head)
 await f.save()
 const p=await f.review('submit')
 assert.equal(p.source?.commit,head)
 assert.equal(p.source.verified,true)
 ship(draft,publicCommit)
 await assert.rejects(f.confirm(p),ProductionError)
 assert.deepEqual(f.writes,[])
})


test('a manual live link can create confirmed refs but a dry run and local refs never become verified shipment proof',async t=>{
 const f=fixture(t),{git,publicCommit,head,ship}=sourceFixture(f)
 ship(live,head,'dry-run')
 const opts={scope:'production'}
 assert.equal((await f.load()).liveSource.commit,null)
 const link=await f.review('link',{...opts,commit:publicCommit})
 assert.equal(link.scope,'production')
 assert.equal(link.build,live.build)
 assert.equal(link.source.verified,false)
 await f.confirm(link)
 const stale=await f.review('tag',opts)
 f.state.production={...draft,state:live.state}
 await assert.rejects(f.confirm(stale),ProductionError)
 assert.equal(git('tag','--list'),'')
 f.state.production={...live}
 for(const action of ['tag','hotfix']){
  const p=await f.review(action,opts)
  assert.equal(p.source.verified,false)
  assert.equal(p.source.commit,publicCommit)
  await f.confirm(p)
  const {liveSource}=await f.load()
  assert.equal(liveSource.linked,true)
  assert.equal(liveSource.verified,false)
  assert.equal(liveSource[action],p.source.ref)
  assert.equal(git('rev-parse',p.source.ref+'^{commit}'),publicCommit)
 }
 assert.equal(git('rev-parse','HEAD'),head)
 assert.deepEqual(f.writes,[])
})
test('a lost release response can be reviewed again only with a specific unresolved receipt and stronger confirmation',async t=>{
 const f=fixture(t)
 await f.approve()
 f.onWrite=()=>{throw Error('connection lost')}
 const first=await f.review('release')
 await f.confirm(first)
 const unresolved=await f.load()
 assert.ok(unresolved.retryReceipt)
 await assert.rejects(f.review('release',{retryReceipt:'some-other-receipt'}))
 const retry=await f.review('release',{retryReceipt:unresolved.retryReceipt})
 assert.equal(retry.phrase,'RETRY RELEASE 12')
 await assert.rejects(f.confirm({...retry,phrase:first.phrase}))
 const retry2=await f.review('release',{retryReceipt:unresolved.retryReceipt})
 f.onWrite=()=>({...ok,state:'PENDING_DEVELOPER_RELEASE'})
 const result=await f.confirm(retry2)
 assert.equal(result.verified,false)
 assert.equal((await f.load()).retryReceipt,null)
 await assert.rejects(f.review('release',{retryReceipt:unresolved.retryReceipt}))
 assert.equal(f.writes.length,2)
})
test('workspace lock guards confirmations across processes and leaves other changes intact',async t=>{
 const f=fixture(t)
 await f.approve()
 f.put('production-write.lock',{pid:123,at:f.clock})
 await assert.rejects(f.confirm(await f.review('release')),/progress/)
 assert.equal(readJSON(f.file('production-write.lock')).pid,123)
 assert.equal(f.writes.length,0)
})
test('approved manual release still blocks an invalid or incompletely declared Apple build',async t=>{
 const f=fixture(t)
 await f.approve()
 f.onRead=s=>{s.builds[0].storeValid=false;s.candidate=s.builds[0]}
 await assert.rejects(f.review('release'),ProductionError)
 assert.equal(f.writes.length,0)
})
