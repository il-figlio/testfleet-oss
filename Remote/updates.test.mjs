import {test} from 'node:test'
import assert from 'node:assert/strict'
import path from 'node:path'
import fs from 'node:fs'
import os from 'node:os'
import vm from 'node:vm'
import {updates,xcodeStore,xcodeVersions,updateReviews,UpdateError} from './updates.mjs'
import {releaseAccess,releaseTargets} from './access.mjs'

const now=1798569178000,day=86400000
const id='10',name='Sample',bundle='com.example.app',repo='/trusted/sample',branch='main',group='Owner'
const commit='a'.repeat(40)
test('Ship to me includes approved apps even when there is no version difference',()=>{
 const db={apps:[{id,name,canRelease:true},{id:'22',name:'Other',canRelease:false}],
  updates:[{id,state:'same',live:{number:'8',version:'1.0'}}]}
 const calls=[]
 const context=vm.createContext({db,countLabel:(n,s)=>n+' '+s,
  row:(name,detail,action,choose)=>({name,detail,action,choose}),
  show:(...args)=>calls.push(args)})
 vm.runInContext(fs.readFileSync(new URL('./suite-updates.js',import.meta.url),'utf8'),context)
 const [entry]=context.shippingEntry()
 assert.equal(entry.name,'Ship to me')
 entry.choose()
 assert.equal(calls[0].length,2)
 assert.equal(calls[0][1].name,name)
 assert.equal(calls[0][1].detail,'Live · 1.0 (8)')
 context.updatePanel=app=>calls.push(app.id)
 calls[0][1].choose()
 assert.equal(calls[1],id)
 db.inventoryOnly=true
 assert.equal(context.shippingEntry().length,0)
 db.inventoryOnly=false
 db.apps[0].canRelease=false
 assert.equal(context.shippingEntry().length,0)
})
const live=(number='2',version='1.9',overrides={})=>({number,version,platform:'IOS',state:'VALID',
 expired:false,internalState:'IN_BETA_TESTING',expires:new Date(now+80*day).toISOString(),...overrides})
const copy=(number='2',version='1.9',overrides={})=>({host:'desktop',online:true,at:now,
 projects:[{release:{version,number,platform:'IOS'}}],...overrides})
function result(copies,builds=[live()],other={},machines=[]){
 return updates([{id,bundle,name,builds,...other}],{entries:[{apple:id,bundle,copies}]},machines,now)[0]
}
test('Release numbers are numeric, project settings and compiled archives remain separate',()=>{
 assert.equal(result([copy('1','1.10')]).state,'localAhead')
 assert.equal(result([copy('2','1.9.0')]).state,'same')
 assert.equal(result([copy('2.1')]).state,'localAhead')
 assert.equal(result([copy('1')]).state,'appleAhead')
 const snapshot=result([copy('2','1.9',{builds:[{kind:'archive',...live('11')},{kind:'simulator',...live('21')} ]})])
 assert.equal(snapshot.best.number,'11')
 assert.equal(snapshot.sources[0].project.number,'2')
 assert.equal(snapshot.sources[0].local.number,'11')
 assert.equal(snapshot.conflict,true)
 assert.equal(result([copy(),copy('1','1.9',{host:'laptop'})]).state,'different')
})
test('Rehearsals and working archives stay visible without proposing duplicate uploads',()=>{
 const builds=[{kind:'ipa',...live('12'),purpose:'dry-run'},{kind:'archive',...live('12'),purpose:'staging'}]
 const legacy={host:'desktop',online:true,at:now,items:[{...live('12'),kind:'Archive',bundle,purpose:'staging'}]}
 const u=result([copy('11','1.9',{builds})],[live('11')],{},[legacy])
 assert.equal(u.state,'same')
 assert.equal(u.best.number,'11')
 assert.equal(u.sources[0].rehearsal.number,'12')
 assert.equal(u.sources[0].local,null)
 assert.equal(result([copy('11','1.9',{builds,projects:[]})],[live('11')]).state,'appleOnly')
 assert.equal(result([copy('11','1.9',{builds:[...builds,{kind:'archive',...live('12')}]})],[live('11')]).state,'localAhead')
})
test('Keep each checkout visible when a release branch matches Apple and an older main is present',()=>{
 const projects=[{branch:'main',release:live('4')},{branch:'camera',release:live('7')}]
 const u=result([copy('4','1.9',{projects})],[live('7')])
 assert.equal(u.state,'same')
 assert.deepEqual(u.sources[0].checkouts.map(c=>[c.branch,c.project.number]),[['camera','7'],['main','4']])
})
test('Offline, stale, future, unmatched, other platform and simulator copies cannot suggest updates',()=>{
 for(const c of [copy('9','1.9',{online:false}),copy('9','1.9',{at:now-1800001}),copy('8','1.9',{at:now+60001}),
  copy('9','1.9',{projects:[{release:live('10','2',{platform:'MAC_OS'})}],builds:[{kind:'simulator',...live('9')}]})]){
  assert.equal(result([c]).state,'appleOnly')
 }
 assert.equal(result([copy('12')],[live()],{id:'99'}).state,'appleOnly')
 assert.equal(result([copy('12')],[live()],{bundle:'com.other'}).state,'appleOnly')
 for(const other of [{error:true},{checkedAt:now-1900000},{checkedAt:now+60001}]){
  assert.equal(result([copy('12')],[live()],other).state,'unknown')
 }
 assert.equal(result([copy('12')],[live('1','?')]).state,'unknown')
 assert.equal(result([copy('12')],[live('1','1.0',{platform:'?'})]).state,'unknown')
 const legacy={host:'mac2',online:true,at:now,items:[{...live('9'),bundle,kind:'Archive'}]}
 assert.equal(result([],undefined,{},[legacy]).state,'localAhead')
 assert.equal(result([],undefined,{},[{...legacy,online:false}]).state,'appleOnly')
})
test('Distinguish expiring, unavailable, failed, processing and unpublished builds from a live update',()=>{
 const underTest=(overrides,other=[])=>result([copy()],[live('2','1.9',overrides),...other])
 const x=underTest({expires:new Date(now+7*day).toISOString()})
 assert.equal(x.state,'expiring')
 assert.equal(underTest({expired:true}).state,'expired')
 assert.equal(underTest({state:'FAILED'}).state,'failed')
 assert.equal(underTest({state:'PROCESSING'}).state,'processing')
 assert.equal(underTest({internalState:'MISSING_EXPORT_COMPLIANCE'}).state,'compliance')
 assert.equal(underTest({externalState:'BETA_REJECTED'}).state,'rejected')
 assert.equal(underTest({externalState:'IN_BETA_REVIEW'}).state,'review')
 assert.equal(underTest({externalState:'BETA_APPROVED',autoNotify:false,audienceLabels:['External']}).state,'notify')
 assert.equal(underTest({externalState:'BETA_APPROVED',autoNotify:true,audienceLabels:['External']}).state,'same')
 const review=underTest({internalState:'READY_FOR_BETA_TESTING'},[live('1')])
 assert.equal(review.state,'unreleased')
 assert.equal(review.live.number,'1')
 assert.equal(review.latest.number,'2')
 assert.equal(result([copy()],[]).state,'first')
 assert.equal(result([],[]).state,'unknown')
 assert.equal(result([],[live('1','1.9',{internalState:'',externalState:'IN_BETA_TESTING'})]).live.number,'1')
})
test('Version check separates team drift from a newer store release with an OS requirement',async()=>{
 let at=now,count=0,broken=false
 const store=xcodeStore(async(url,opts)=>{
  count++
  assert.equal(url,'https://itunes.apple.com/lookup?id=497799835&country=us')
  assert.equal(opts.redirect,'error')
  if(broken)throw Error('Offline')
  return {ok:true,json:async()=>({results:[{version:'27.10',minimumOsVersion:'26.6',bundleId:'com.apple.dt.Xcode',trackId:497799835}]})}
 },()=>at)
 await store.refresh();await store.refresh()
 assert.equal(count,1)
 const machines=[copy('2','1',{tools:{xcodebuild:'Xcode 27.2',macOS:'27.0'}}),
  copy('2','1',{host:'mini',tools:{xcodebuild:'Xcode 27.9',macOS:'26.5'}}),
  copy('2','1',{host:'offline',online:false,tools:{xcodebuild:'Xcode 30.0'}})]
 const [slow,other]=xcodeVersions(machines,[],now,store.get())
 assert.equal(slow.latest,'27.9')
 assert.ok(slow.update&&slow.compatible&&other.update)
 assert.equal(other.compatible,false)
 at+=day;broken=true;await store.refresh()
 assert.equal(store.get(),null)
 assert.deepEqual(xcodeVersions(machines,[],now,null).map(x=>[x.behind,x.update]),[[true,false],[false,false]])
})
test('Only registered projects on the same team can be approved locally, and approvals can be revoked',t=>{
 const home=fs.mkdtempSync(path.join(os.tmpdir(),'release-access-'))
 t.after(()=>fs.rmSync(home,{recursive:true,force:true}))
 const conf=path.join(home,'.config/testfleet')
 const primary=path.join(home,'first'),second=path.join(home,'second'),third=path.join(home,'third')
 for(const folder of [conf,primary,second,third])fs.mkdirSync(folder,{recursive:true})
 const save=(where,file,data)=>fs.writeFileSync(path.join(where,file),JSON.stringify(data))
 const manifest=(appId,issuerId='issuer')=>({name,repoPath:'.',branch,asc:{appId,issuerId,betaGroup:group}})
 const config={repo:primary,appId:id,name}
 save(conf,'remote.json',config)
 save(primary,'release.json',manifest(id))
 save(second,'release.json',manifest('22'))
 save(third,'release.json',manifest('33','other'))
 save(conf,'apps.json',{repos:[primary,second,third]})
 const [item,...extra]=releaseAccess(home).rows
 assert.deepEqual(extra,[])
 assert.equal(item.id,'22')
 assert.throws(()=>releaseAccess(home,{...item,repo:third}))
 assert.deepEqual([...releaseTargets(config,home).keys()],[id])
 const allowed=releaseAccess(home,item).rows[0]
 assert.equal(allowed.enabled,true)
 assert.deepEqual([...releaseTargets(config,home).keys()],[id,'22'])
 assert.equal(fs.statSync(path.join(conf,'release-access.json')).mode&0o777,0o600)
 assert.equal(releaseTargets({...config,inventoryOnly:true},home).size,0)
 save(second,'release.json',{...manifest('22'),branch:'different'})
 assert.equal(releaseTargets(config,home).has('22'),false)
 assert.throws(()=>releaseAccess(home,allowed))
 const stale=releaseAccess(home).rows.find(x=>x.stale)
 assert.ok(stale.enabled)
 releaseAccess(home,stale)
 assert.equal(releaseAccess(home).rows.length,1)
 save(conf,'apps.json',{repos:[primary,third]})
 assert.equal(releaseAccess(home).rows.length,0)
})
test('local profiles have the same release review controls as checked-in projects',t=>{
 const home=fs.mkdtempSync(path.join(os.tmpdir(),'release-profiles-'))
 t.after(()=>fs.rmSync(home,{recursive:true,force:true}))
 const conf=path.join(home,'.config/testfleet')
 const primary=path.join(home,'primary'),repo=path.join(home,'Local Profile')
 const save=(dir,name,v)=>fs.writeFileSync(path.join(dir,name+'.json'),JSON.stringify(v))
 for(const dir of [conf,primary,repo])fs.mkdirSync(dir,{recursive:true})
 const manifest=(appId,repoPath)=>({name,repoPath,branch,asc:{appId,issuerId:'team',betaGroup:group}})
 const config={appId:id,name,repo:primary}
 save(conf,'remote',config)
 save(primary,'release',manifest(id,'.'))
 const profile=manifest('44','~/Local Profile')
 const profiles=(...items)=>save(conf,'apps',{repos:[primary],inlineApps:items})
 const targets=()=>releaseTargets(config,home)
 profiles(profile,manifest('20','relative'),manifest('21','~/Missing'),manifest('22',primary))
 const [row,...extra]=releaseAccess(home).rows
 assert.equal(row.repo,repo)
 assert.deepEqual(extra,[])
 assert.equal(row.enabled,false)
 assert.equal(targets().has('44'),false)
 releaseAccess(home,row)
 assert.equal(targets().get('44').repo,repo)
 profiles({...profile,internalTestingOnly:true})
 assert.equal(targets().has('44'),false)
 profiles({...profile,internalTestingOnly:'yes'})
 assert.equal(targets().has('44'),false)
 profiles({...profile,branch:'other'})
 assert.equal(targets().has('44'),false)
 assert.ok(releaseAccess(home).rows.find(r=>r.stale))
 profiles({...profile,asc:{...profile.asc,issuerId:'another-team'}})
 assert.equal(targets().has('44'),false)
 profiles(profile,manifest('55',repo))
 assert.equal(targets().has('44'),false)
 profiles(profile)
 save(repo,'release',manifest('55','.'))
 assert.equal(targets().has('44'),false)
 assert.equal(targets().has('55'),false)
 fs.writeFileSync(path.join(repo,'release.json'),'{')
 assert.equal(targets().has('44'),false)
 fs.unlinkSync(path.join(repo,'release.json'))
 assert.ok(targets().has('44'))
 releaseAccess(home,releaseAccess(home).rows[0])
 assert.equal(targets().has('44'),false)
})
function release(){
 let time=0
 const runs=[],events=[]
 const targets=new Map([[id,{id,repo,name,group,branch}]])
 const approval=[id,commit,'1.10','12'].join('/')
 const plan={name,branch,bundle,commit,number:'12',version:'1.10',approval,group}
 const runner={plan:async p=>{assert.equal(p,repo);return plan},run:(...args)=>runs.push(args),history:()=>[]}
 const service=updateReviews({apps:()=>[{id,bundle,name}]},runner,()=>targets,{now:()=>time,audit:r=>events.push(r)})
 return {service,targets,events,runs,plan,runner,advance:()=>time+=90000}
}
const ship={id,action:'ship'}
test('An internal-only profile pins the export restriction through release confirmation',async()=>{
 const f=release()
 f.targets.set(id,{...f.targets.get(id),internalTestingOnly:true})
 await assert.rejects(f.service.plan(ship),UpdateError)
 f.plan.approval+='/internal'
 const ticket=await f.service.plan(ship)
 f.targets.set(id,{id,repo,name,group,branch})
 assert.throws(()=>f.service.confirm(ticket),UpdateError)
 assert.equal(f.runs.length,0)
 f.targets.set(id,{...f.targets.get(id),internalTestingOnly:true})
 const current=await f.service.plan(ship)
 assert.equal(f.service.confirm(current).started,true)
 assert.equal(f.runs[0][2],f.plan.approval)
})
test('Remote shipping requires a pinned app, correct confirmation, immutable plan and a fresh, one-use ticket',async()=>{
 const f=release()
 await assert.rejects(f.service.plan({...ship,id:'22'}),UpdateError)
 let t=await f.service.plan({...ship,repo:'/untrusted'})
 assert.equal(t.phrase,'SHIP 12')
 assert.throws(()=>f.service.confirm({...t,phrase:''}),UpdateError)
 assert.throws(()=>f.service.confirm(t),UpdateError)
 t=await f.service.plan(ship);f.advance()
 assert.throws(()=>f.service.confirm(t),UpdateError)
 t=await f.service.plan(ship)
 f.targets.delete(id)
 assert.throws(()=>f.service.confirm(t),UpdateError)
 assert.equal(f.runs.length,0)
 for(const override of [{bundle:'other'},{branch:'old'},{group:'Public'},{approval:'wrong'},{commit:'0'.repeat(40)}]){
  const broken=release()
  Object.assign(broken.plan,override)
  await assert.rejects(broken.service.plan(ship),UpdateError)
 }
})
test('Reviews run only their saved operation and do not allow simultaneous releases',async()=>{
 for(const action of ['dry-run','ship']){
  const f=release()
  const t=await f.service.plan({id,action})
  assert.equal(f.service.confirm({...t,repo:'/untrusted',number:'25'}).started,true)
  assert.equal(f.service.status(id).active,true)
  assert.deepEqual(f.runs[0].slice(0,3),[repo,action,f.plan.approval])
  await assert.rejects(f.service.plan(ship),UpdateError)
  f.runs[0][3](true);f.runs[0][3](false)
  assert.equal(f.service.active(),false)
  assert.deepEqual(f.events.map(e=>e.status),['Started','Completed'])
  assert.throws(()=>f.service.confirm(t),UpdateError)
 }
})
