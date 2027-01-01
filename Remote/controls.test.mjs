import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import {controls} from '../Tests/Remote/controls.mjs'

test('Owner routes require the workspace identity and the local web origin for changes',async t=>{
 const f=await controls();t.after(f.close)
 for(const route of ['audience','flags','update','production']){
  const d={id:f.id,op:'load',build:f.build}
  assert.equal((await f.request(route,d,{'tailscale-user-login':'other@example.test'})).status,403)
  assert.equal((await f.request(route,d,{origin:'https://other.example.test'})).status,403)
  assert.equal((await f.request(route,d,{'content-type':'text/plain'})).status,403)
 }
 assert.equal(f.writes.length+f.runs.length,0)
 for(const resource of ['suite-audiences','suite-updates','suite-flags','suite-production']){
  for(const suffix of ['.js','.css'])assert.equal((await f.request(resource+suffix)).status,200)
 }
 assert.equal((await f.request('access.mjs')).status,403)
 const apps=await (await f.request('apps')).json()
 assert.equal(apps[0].updateState,'localAhead')
})
test('Inventory-only workspaces cannot review Apple actions, change flags or publish',async t=>{
 const f=await controls(true);t.after(f.close)
 for(const path of ['audience','update','flags','review','beta','production']){
  assert.equal((await f.request(path,{op:'review',action:'ship',id:f.id})).status,409)
 }
 assert.equal(f.writes.length+f.runs.length,0)
})
test('Distribution approval checks the actual roster and creates a private activity record',async t=>{
 const f=await controls();t.after(f.close)
 const request={op:'review',id:f.id,group:f.group,action:'invite',build:f.build,emails:['someone@example.test']}
 const ticket=await (await f.request('audience',request)).json()
 assert.equal(ticket.targets[0].number,'4')
 assert.equal(f.writes.length,0)
 const confirm={op:'confirm',id:f.id,action:'invite',token:ticket.token,phrase:ticket.phrase}
 f.rosters.early.people.push({id:'more',owner:false,email:'added@example.test',state:'ACCEPTED'})
 assert.equal((await f.request('audience',confirm)).status,409)
 assert.equal(f.writes.length,0)
 const next=await (await f.request('audience',request)).json()
 const result=await (await f.request('audience',{...confirm,token:next.token,emails:['other@example.test']})).json()
 assert.deepEqual(result.verifiedEmails,request.emails)
 assert.equal(f.writes.length,1)
 const overview=await (await f.request('suite',{op:'overview'})).json()
 assert.equal(overview.catalog.events[0].status,'Verified')
 assert.equal(JSON.stringify(overview).includes('@example.test'),false)
 assert.equal(fs.statSync(f.work.file('workspace-events.json')).mode&0o777,0o600)
})
test('Update refresh uses current inventory, review does not ship, and a release blocks access changes',async t=>{
 const f=await controls();t.after(f.close)
 const id=f.id,action='ship'
 const refresh=await (await f.request('update',{op:'refresh',id})).json()
 assert.equal(refresh.update.state,'localAhead')
 assert.equal(refresh.app.canRelease,true)
 const ticket=await (await f.request('update',{op:'review',id,action})).json()
 assert.equal(ticket.phrase,'SHIP 5')
 assert.equal(f.runs.length,0)
 assert.equal((await f.request('update',{...ticket,op:'confirm',repo:'/different'})).status,202)
 assert.deepEqual(f.runs[0].slice(0,2),['/registered','ship'])
 assert.equal((await f.request('audience',{op:'confirm',id})).status,409)
 assert.equal((await f.request('review',{action})).status,409)
 assert.equal((await (await f.request('update',{op:'status',id})).json()).active,true)
 f.runs[0][3](true)
 assert.equal((await f.request('update',{...ticket,op:'confirm'})).status,409)
 assert.equal((await (await f.request('update',{op:'status',id})).json()).active,false)
})
test('Runtime HTTP serves only scoped, reviewed flags to the workspace owner',async t=>{
 const f=await controls();t.after(f.close)
 const route='features/'+f.app.bundle+'/IOS/1.0/4.json'
 const d={op:'review',id:f.id,build:f.build,key:'onboarding',value:true,revision:0}
 const {token}=await (await f.request('flags',d)).json()
 assert.equal((await f.request(route)).status,404)
 assert.equal((await f.request('flags',{...d,op:'confirm',token})).status,200)
 assert.equal((await f.request(route,null,{'tailscale-user-login':'other'})).status,403)
 assert.equal((await f.request(route.replace('4.json','5.json'))).status,404)
 const response=await f.request(route)
 assert.equal(response.headers.get('cache-control'),'no-store')
 assert.deepEqual(await response.json(),{schema:1,bundle:f.app.bundle,platform:'IOS',number:'4',version:'1.0',revision:1,flags:{onboarding:true}})
 assert.equal(f.writes.length+f.runs.length,0)
})
test('owner-only HTTP keeps Apple preparation separate from testing, submission and public release',async t=>{
 const f=await controls();t.after(f.close)
 const request=async d=>{
  const res=await f.request('production',{id:f.id,build:f.build,...d})
  assert.equal(res.status,200)
  return res.json()
 }
 const load=()=>request({op:'load'})
 async function change(action,options={}){
  const state=await load(),before=f.writes.length
  const ticket=await request({op:'review',action,revision:state.revision,qaKey:state.qa.key,...options})
  assert.equal(f.writes.length,before)
  const result=await request({op:'confirm',action,token:ticket.token,phrase:ticket.phrase})
  assert.ok(result.verified)
  assert.equal((await f.request('production',{...ticket,op:'confirm'})).status,409)
  return result
 }
 const initial=await load()
 assert.equal(initial.draft.build,null)
 assert.equal((await f.request('production',{op:'review',action:'submit',id:f.id,build:f.build,
  revision:initial.revision,qaKey:initial.qa.key})).status,409)
 await change('prepare',{createVersion:false})
 assert.equal(f.writes[0].op,'storePrepare')
 assert.equal(f.writes[0].expectedNumber,'4')
 assert.equal((await load()).draft.releaseType,'MANUAL')
 const value={...initial.qa.value,device:true,offline:true,support:true,policy:true,disclosures:true,blockers:true,
  crashes:true,minutes:600,saves:'pass',note:'Reviewed locally'}
 await change('evidence',{value})
 assert.equal(f.writes.length,1)
 await change('submit')
 assert.equal((await load()).draft.state,'WAITING_FOR_REVIEW')
 assert.equal((await load()).production,null)
 f.store.reviews=[];f.store.draft.state='PENDING_DEVELOPER_RELEASE';f.store.revision++
 assert.equal((await change('release')).live,true)
 const done=await load()
 assert.equal(done.production.build,f.build)
 assert.equal(done.history.length,4)
 assert.equal(f.runs.length,0)
 assert.deepEqual(f.writes.map(w=>w.op),['storePrepare','storeSubmit','storeRelease'])
 assert.ok(f.writes.every(w=>w.build===f.build&&w.bundle===f.app.bundle))
 assert.equal(JSON.stringify(f.writes).includes(value.note),false)
 assert.equal((await f.request('production.mjs')).status,403)
})
