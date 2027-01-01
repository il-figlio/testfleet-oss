import test from 'node:test'
import assert from 'node:assert/strict'
import {mkdtempSync,rmSync,writeFileSync} from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {suite,shot} from './suite.mjs'
import {tracker} from './triage.mjs'
import {destinations} from './destinations.mjs'

function temp(t){
 const root=mkdtempSync(path.join(os.tmpdir(),'tfsuite-'))
 t.after(()=>rmSync(root,{force:true,recursive:true}))
 return root
}
test('triage survives restart and requires an existing report and current revision',t=>{
 const folder=temp(t),reports=[{id:'r'}],d={id:'r',stage:'Reproduced',note:'Upgrade',revision:0}
 const a=tracker(folder)
 assert.equal(a.post(d,[]),null)
 assert.equal(a.post({...d,stage:'Other'},reports),null)
 assert.equal(a.post(d,reports).revision,1)
 assert.equal(tracker(folder).post(d,reports),null)
 assert.equal(a.post({...d,revision:1,stage:'Fixed'},reports).history.length,2)
})
test('channel checks flag missing artifacts and wrong digests',async t=>{
 const file=path.join(temp(t),'app')
 writeFileSync(file,'artifact')
 const d={name:'Demo',version:'1',platform:'internal',channel:'local',path:file}
 const rows=await destinations([d,{...d,path:file+'missing'},{...d,sha256:'0'.repeat(64)}])
 assert.deepEqual(rows.map(r=>r.status),['prepared','blocked','blocked'])
})
test('simulator work limited to owner catalog, versions and confirmed devices',async t=>{
 const calls=[],app={id:'3',bundle:'com.example.demo'}
 const simulate=async(...args)=>{
  if(args[0]==='inventory')return {apps:['2','4'].map(build=>({build,bundle:app.bundle,version:'1.0'})),types:['iPhone']}
  calls.push(args)
 }
 const {handle}=suite({apps:()=>[app]}, {},tracker(temp(t)),()=>({}),()=>({reports:[]}),simulate,{})
 const d={op:'run',id:'3',devices:['iPhone'],build:'4',version:'1.0',previous:'2',confirmed:true}
 for(const patch of [{version:'1.1'},{version:undefined},{id:'4'},{devices:['host']},{report:'x'},{build:'1'},{confirmed:false},{previous:'4'},{devices:['iPhone','iPhone']},{op:'queue'}]){
  assert.equal(await handle({...d,...patch}),undefined)
 }
 assert.equal(await handle(d,true),undefined)
 assert.equal((await handle(d)).started,true)
 assert.deepEqual(calls,[['run','--bundle',app.bundle,'--build','4','--version','1.0','--previous','2','--device','iPhone']])
 assert.equal(shot('/lab/../../../test.png'),undefined)
})

import {builders} from './builders.mjs'
test('build dispatch pins host and approved commit, coalesces busy work and retains history',async t=>{
 const folder=temp(t),head='a'.repeat(40),payload={id:'123',label:'Mini',head,confirmed:true}
 const hosts=[{label:'Mini',online:true,projects:[{id:'123',head,simulator:true}]}]
 const queue=builders(folder,async()=> 'Built')
 assert.equal(queue.start(payload,[],hosts),undefined)
 for(const patch of [{id:'2'},{head:'b'.repeat(40)},{confirmed:false},{label:'Other'}]){
  assert.equal(queue.start({...payload,...patch},['Mini'],hosts),undefined)
 }
 assert.ok(queue.start(payload,['Mini'],hosts).id)
 assert.equal(queue.start(payload,['Mini'],hosts),undefined)
 await new Promise(resolve=>setImmediate(resolve))
 assert.equal(builders(folder).history()[0].status,'Built')
})

test('build history links products by machine, job and bundle only',async t=>{
 const id='job-1',bundle='com.example.game'
 const copy={bundle,path:'~/simulator-builds/job-1/Products/Game.app',number:'7',version:'1.2'}
 const machines=[{label:'Studio',items:[copy,{...copy,bundle:'com.example.other'}]}]
 const apps=[{id:'5',bundle}]
 const work={apps:()=>apps,get:()=>({apps,machines,jobs:[]})}
 const job={machine:'Studio',appId:'5',status:'Built',id}
 const {handle}=suite(work,{history:()=>[]},tracker(temp(t)),()=>({}),()=>({reports:[]}),null,{history:()=>[job]})
 const latest=async()=>(await handle({op:'overview'})).jobs[0]
 assert.deepEqual(await latest(),{...job,build:'7',version:'1.2'})
 machines[0].items.push({...copy,number:'8'})
 assert.equal((await latest()).build,undefined)
 machines[0].items=[copy]
 job.machine='Mini'
 assert.equal((await latest()).build,undefined)
})
test('Peach history tolerates interrupted writes and only links to Peach simulators',async()=>{
 const {peachHistory}=await import('./suite.mjs')
 const fs=await import('node:fs')
 const dir=fs.mkdtempSync('/tmp/testfleet-peach-')
 try{
  const file=dir+'/log'
  const r={sha:'a'.repeat(40),url:'https://peachsim.com/sim/test',status:'Ready'}
  fs.writeFileSync(file,JSON.stringify(r)+'\n'+JSON.stringify({...r,url:'https://example.org/',status:'Reused',estimatedSeconds:9})+'\n{')
  const h=peachHistory(file)
  assert.equal(h.reused,1)
  assert.equal(h.estimated,9)
  assert.equal(h.recent[0].url,undefined)
  assert.equal(h.recent[1].url,r.url)
 }finally{fs.rmSync(dir,{recursive:true})}
})
