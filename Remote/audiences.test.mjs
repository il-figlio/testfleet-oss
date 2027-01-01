import {test} from 'node:test'
import assert from 'node:assert/strict'
import {audiences,AudienceError} from './audiences.mjs'

const tester=(id,email,owner=false)=>({id,email,owner,state:'ACCEPTED'})
const group=(id,inside=false,owner=false)=>({id,name:'Group '+id,owner,internal:inside,public:false,automatic:false})
const id='12',build='b2',load={id,build,op:'load'},d={...load,op:'review'}
const add={...d,action:'addBuild',group:'g'}
const invite={...d,action:'invite',group:'g',emails:['one@example.net','two@example.net']}
function fixture(){
 const production=n=>({appleID:'b'+n,number:String(n),version:'1.0',date:'2026-12-01',state:'VALID',platform:'IOS',expired:false,
  audience:'APP_STORE_ELIGIBLE',externalState:'READY_FOR_BETA_SUBMISSION',internalState:'IN_BETA_TESTING',autoNotify:true})
 const app={id,bundle:'com.example.test',name:'Example',pinned:true,groups:[group('owner',true,true),group('g'),group('j',true)],
  builds:[production(2),production(1)],assigned:['owner'],direct:[]}
 const rosters={owner:{builds:[build],people:[tester('t1','owner@example.net',true)]},g:{builds:['b1'],people:[tester('t2','external@example.net')]},j:{builds:[],people:[]}}
 let clock=0
 const f={app,rosters,writes:[],events:[],tick:()=>clock+=120001}
 const service=audiences({apps:()=>[{id,bundle:'com.example.test'}],refreshBuilds:s=>f.refreshed=s},async q=>{
  const r=rosters[q.group]
  assert.equal(q.app,id)
  assert.equal(q.bundle,'com.example.test')
  switch(q.op){
   case 'audiences':return structuredClone(app)
   case 'roster':return structuredClone(r)
   case 'findTester':return {people:[...Object.values(rosters).flatMap(r=>r.people),...app.direct].filter(t=>t.email===q.email).slice(0,1)}
  }
  f.writes.push(q)
  if(f.fail===f.writes.length)throw Error()
  const people=r?.people||app.direct
  const live=app.groups.find(x=>x.id===q.group)
  switch(q.op){
   case 'addBuild':app.assigned.push(q.group);r.builds.push(q.build);break
   case 'removeBuild':app.assigned.splice(app.assigned.indexOf(q.group),1);r.builds.splice(r.builds.indexOf(q.build),1);break
   case 'invite':case 'inviteDirect':people.push(tester(q.tester||'new'+people.length,q.email));break
   case 'removeTester':case 'removeDirect':people.splice(people.findIndex(p=>p.id===q.tester),1);break
   case 'submit':app.builds[0].externalState='WAITING_FOR_BETA_REVIEW';break
   case 'notify':app.builds[0].autoNotify=q.enabled;break
   case 'notifyNow':return {accepted:true}
   case 'createGroup':app.groups.push({...group('new',q.internalGroup),name:q.groupName});break
   case 'renameGroup':live.name=q.groupName;break
   case 'link':live.public=q.enabled;live.limit=q.limit;break
   default:assert.fail(q.op)
  }
  f.after?.(q)
  return {ok:true}
 },{now:()=>clock,audit:e=>f.events.push(e)})
 return Object.assign(f,service)
}
test('review before assignment, only selected build, verifies with Apple and rejects replay',async()=>{
 const f=fixture()
 const preview=await f.plan(add)
 assert.equal(preview.people.length,1)
 assert.deepEqual(preview.targets.map(b=>b.appleID),[build])
 assert.equal(f.writes.length,0)
 assert.equal((await f.confirm(preview)).verified,true)
 assert.equal(f.writes[0].expectedVersion,'1.0')
 assert.equal(f.writes[0].expectedNumber,'2')
 assert.deepEqual(f.refreshed.assigned,['g','owner'])
 await assert.rejects(f.confirm(preview),AudienceError)
 const remove=await f.plan({...add,action:'removeBuild'})
 assert.ok((await f.confirm(remove)).verified)
 assert.deepEqual(f.app.assigned,['owner'])
 assert.deepEqual(f.rosters.g.builds,['b1'])
})
test('protected, automatic, mismatched, ambiguous, expired and unpinned requests are blocked',async()=>{
 for(const mutate of [f=>f.app.pinned=false,f=>f.app.bundle='wrong',f=>f.app.builds[0].expired=true,
  f=>f.app.groups[1].automatic=true,f=>f.app.groups[1].owner=true,f=>f.app.builds[0].audience='INTERNAL_ONLY',
  f=>f.app.groups.push(group('g')),f=>f.app.assigned.push('unknown'),f=>f.rosters.g.builds.push('unknown')]){
  const f=fixture();mutate(f)
  await assert.rejects(f.plan(add),AudienceError)
  assert.equal(f.writes.length,0)
 }
 for(const bad of [{id:'100'},{group:'missing'},{build:'wrong'},{group:'owner'},{build:null}]){
  const f=fixture()
  await assert.rejects(f.plan({...add,...bad}),AudienceError)
 }
})
test('single use approvals recheck members, link, identity, source and deadline',async()=>{
 for(const mutate of [f=>f.app.groups[1].public=true,f=>f.app.builds[0].date='changed',f=>f.tick(),
  f=>f.rosters.g.people.push(tester('t5','new@example.net')),f=>f.app.name='Other',
  (f,t)=>t.phrase='wrong',(f,t)=>t.action='removeBuild',(f,t)=>t.id='14']){
  const f=fixture(),t=await f.plan(add)
  mutate(f,t)
  await assert.rejects(f.confirm(t),AudienceError)
  assert.equal(f.writes.length,0)
 }
})
test('group invitations review all assigned builds, individual invitations only the selected build',async()=>{
 const f=fixture()
 const t=await f.plan(invite)
 assert.equal(t.targets.length,1)
 assert.equal(t.targets[0].appleID,'b1')
 const res=await f.confirm(t)
 assert.ok(res.verified)
 assert.deepEqual(res.verifiedEmails,invite.emails)
 assert.equal(f.writes[0].build,undefined)
 const direct=await f.plan({...d,action:'inviteDirect',emails:['one@example.net']})
 assert.equal(direct.targets[0].appleID,'b2')
 assert.ok((await f.confirm(direct)).verified)
 assert.equal(f.app.direct.length,1)
 assert.equal(f.writes[2].tester,f.rosters.g.people[1].id)
 assert.equal(JSON.stringify(f.events).includes('@'),false)
 const remove=await f.plan({...d,action:'removeDirect',tester:f.app.direct[0].id})
 assert.ok((await f.confirm(remove)).verified)
 assert.equal(f.rosters.g.people.length,3)
})
test('incorrect email, non-internal users and duplicate emails do not send',async()=>{
 const f=fixture()
 for(const emails of [['a'],['one@example.net','ONE@example.net'],['external@example.net'],[],['x@local'],['foo@example.net\nbad'],Array(11).fill('x@example.net')]){
  await assert.rejects(f.plan({...invite,emails}),AudienceError)
 }
 await assert.rejects(f.plan({...invite,group:'j'}),AudienceError)
 await assert.rejects(f.plan({...invite,group:'owner'}),AudienceError)
 await assert.rejects(f.plan({...invite,group:'j',emails:['external@example.net']}),AudienceError)
 assert.equal(f.writes.length,0)
})
test('partial membership changes are reconciled without retrying',async()=>{
 const f=fixture()
 const t=await f.plan({...invite,emails:[...invite.emails,'three@example.net']})
 f.fail=2
 const result=await f.confirm(t)
 assert.equal(result.attempted,2)
 assert.equal(result.verified,false)
 assert.deepEqual(result.verifiedEmails,['one@example.net'])
 assert.equal(f.events[0].status,'Check Apple')
})
test('creation, rename, manual review, notifications and public links are separate operations',async()=>{
 const f=fixture()
 const perform=async q=>assert.ok((await f.confirm(await f.plan({...d,...q}))).verified)
 await perform({action:'createGroup',groupName:'Friends',internalGroup:false})
 await perform({action:'renameGroup',group:'g',groupName:'Beta'})
 await assert.rejects(f.plan({...d,action:'submit'}))
 await perform(add)
 await perform({action:'notify',enabled:false})
 await perform({action:'submit'})
 assert.equal(f.app.builds[0].externalState,'WAITING_FOR_BETA_REVIEW')
 const link={...d,action:'link',group:'g',enabled:true,limit:25}
 await assert.rejects(f.plan(link))
 f.app.builds[0].externalState='IN_BETA_TESTING'
 await assert.rejects(f.plan({...link,limit:10001}))
 await perform(link)
 await perform({...link,enabled:false})
 assert.equal(f.app.groups[1].public,false)
 assert.deepEqual(f.writes.map(w=>w.op),['createGroup','renameGroup','addBuild','notify','submit','link','link'])
})
test('group membership updates do not remove a tester from Apple or from other groups',async()=>{
 const f=fixture()
 await assert.rejects(f.plan({...d,action:'removeTester',group:'owner',tester:'t1'}))
 const t=await f.plan({...d,action:'removeTester',group:'g',tester:'t2'})
 assert.ok((await f.confirm(t)).verified)
 assert.equal(f.rosters.g.people.length,0)
 assert.equal(f.rosters.owner.people.length,1)
})


test('stop a batch when another build is assigned between invitations',async()=>{
 const f=fixture()
 const t=await f.plan(invite)
 f.after=()=>{
  f.app.assigned.push('g')
  f.rosters.g.builds.push('b2')
 }
 const result=await f.confirm(t)
 assert.equal(result.verified,false)
 assert.equal(result.attempted,1)
 assert.deepEqual(result.verifiedEmails,['one@example.net'])
 assert.equal(f.writes.length,1)
})

test('manual notifications require approval, show all assigned testers and never claim email delivery',async()=>{
 const f=fixture()
 await f.confirm(await f.plan(add))
 const request={...d,action:'notifyNow'}
 await assert.rejects(f.plan(request),AudienceError)
 f.app.builds[0].externalState='BETA_APPROVED'
 await assert.rejects(f.plan(request),AudienceError)
 f.app.builds[0].autoNotify=false
 const preview=await f.plan(request)
 assert.equal(preview.phrase,'NOTIFY 2')
 assert.equal(preview.people.length,2)
 assert.equal(preview.affectedGroups.length,2)
 assert.equal((await f.confirm(preview)).accepted,true)
 await assert.rejects(f.confirm(preview),AudienceError)
 assert.equal(f.writes.filter(x=>x.op==='notifyNow').length,1)
 assert.equal(f.events.at(-1).status,'Accepted')
})
