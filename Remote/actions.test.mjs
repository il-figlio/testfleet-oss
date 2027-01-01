import test from 'node:test'
import assert from 'node:assert/strict'
import os from 'node:os'
import fs from 'node:fs'
import path from 'node:path'
import {execFileSync} from 'node:child_process'
import {actions,parseActions,trust} from './actions.mjs'

function setup(t){
 const root=fs.mkdtempSync(path.join(os.tmpdir(),'tf-actions-'))
 const repo=path.join(root,'repo')
 const dir=path.join(root,'queue')
 const cfg=path.join(root,'work.json')
 fs.mkdirSync(repo)
 fs.writeFileSync(cfg,JSON.stringify({projects:{'1':{repo}}}))
 const git=(...args)=>execFileSync('/usr/bin/git',['-C',repo,...args]).toString().trim()
 const commit=()=>{
  git('add','.')
  git('-c','user.name=Test','-c','user.email=test@example.invalid','-c','commit.gpgsign=false','commit','-qm','Test')
  return git('rev-parse','HEAD')
 }
 git('init','-q')
 fs.writeFileSync(path.join(repo,'testfleet.actions.json'),JSON.stringify({actions:[
  {id:'check',name:'Test Node',run:'node test.cjs'},{id:'suite',name:'Suite',run:'npm run test:saves'}
 ]}))
 fs.writeFileSync(path.join(repo,'package.json'),JSON.stringify({scripts:{'test:saves':'node test.cjs'}}))
 fs.writeFileSync(path.join(repo,'test.cjs'),`
  const fs=require('fs'),assert=require('assert')
  assert.equal(process.env.TESTFLEET_TEST_SECRET,undefined)
  assert.throws(()=>fs.writeFileSync(${JSON.stringify(path.join(root,'escape'))},'no'))
  fs.writeFileSync('proof','passed')
  console.log('checked')
 `)
 const head=commit()
 const q=actions(dir,cfg)
 t.after(()=>{q.close();fs.rmSync(root,{recursive:true,force:true})})
 return {q,dir,cfg,repo,commit,head,queue:{action:'queue',id:'1',task:'check',head,confirmed:true}}
}
async function result(q,id){
 for(let i=0;i<120;i++){
  const job=q.history().find(j=>j.id===id)
  if(job.finished)return job
  await new Promise(resolve=>setTimeout(resolve,50))
 }
 throw Error('queue timeout')
}
test('reject shell strings, unsafe paths, duplicate IDs and agent overrides',()=>{
 const make=(run,id='ok')=>({id,name:'Check',run})
 for(const list of [[make('npm run x; echo fail')],[make('node ../test.js')],[make('node app.js','fix')],[make('node app.js'),make('node app.js')]])
  assert.throws(()=>parseActions(JSON.stringify({actions:list})))
})
test('fresh confirmation, local trust and matching HEAD required',async t=>{
 const {q,queue,head,dir,cfg}=setup(t)
 assert.equal((await q.get('1')).actions.filter(a=>a.kind==='agent').length,9)
 assert.deepEqual((await q.get('2')).actions,[])
 assert.equal(await q.post(queue),null)
 await assert.rejects(trust('1','check','bad',true,dir,cfg))
 await trust('1','check',head,true,dir,cfg)
 for(const change of [{head:'bad'},{confirmed:false},{task:'invalid'},{task:'suite'},{scheduledAt:null},{action:'trust'}])
  assert.equal(await q.post({...queue,...change}),null)
 const later={...queue,task:'review',scheduledAt:Date.now()+60000}
 const j=await q.post(later)
 assert.equal(await q.post(later),null)
 assert.equal(await q.post({action:'cancel',id:'2',job:j.id}),null)
 assert.deepEqual(await q.post({action:'cancel',id:'1',job:j.id}),j)
 assert.equal(q.history()[0].status,'Cancelled')
 assert.ok(!('repo' in q.history()[0]))
 await trust('1','check',head,false,dir,cfg)
 assert.equal(await q.post(queue),null)
})
test('scheduled jobs survive restart and fail closed when source changes',async t=>{
 const {q,queue,head,dir,cfg,repo,commit}=setup(t)
 await trust('1','check',head,true,dir,cfg)
 const j=await q.post({...queue,scheduledAt:Date.now()+200})
 q.close()
 fs.writeFileSync(path.join(repo,'changed'),'other')
 commit()
 const worker=actions(dir,cfg)
 t.after(()=>worker.close())
 assert.equal((await result(worker,j.id)).status,'Blocked')
 assert.equal((await worker.get('1')).actions.find(a=>a.id==='check').trusted,false)
})
test('trusted scripts run in separate offline clones preserving dirty work',{skip:process.platform!=='darwin'},async t=>{
 const {q,queue,head,dir,cfg,repo}=setup(t)
 process.env.TESTFLEET_TEST_SECRET='fixture'
 t.after(()=>delete process.env.TESTFLEET_TEST_SECRET)
 fs.writeFileSync(path.join(repo,'test.cjs'),'throw Error("dirty")')
 for(const task of ['check','suite']){
  await trust('1',task,head,true,dir,cfg)
  const j=await q.post({...queue,task})
  const job=await result(q,j.id)
  assert.equal(job.status,'Ready for review',job.result)
  assert.match(job.result,/checked/)
  assert.equal(fs.readFileSync(path.join(dir,j.id,'proof'),'utf8'),'passed')
  assert.equal(fs.existsSync(path.join(repo,'proof')),false)
 }
})

test('interrupted actions stay stopped and the fake agent runs with constrained modes',async t=>{
 const {q,queue,dir,cfg}=setup(t)
 q.close()
 fs.writeFileSync(path.join(dir,'queue.json'),JSON.stringify([{id:'old',appId:'1',status:'Running'}]))
 const fake=path.join(dir,'fixture.cjs')
 fs.writeFileSync(fake,`#!${process.execPath}
 const fs=require('fs')
 const assert=require('assert/strict')
 const args=process.argv.slice(2)
 assert.equal(args[0],'exec')
 assert.ok(args.includes('--ignore-user-config'))
 assert.ok(args.includes('approval_policy="never"'))
 assert.equal(fs.readFileSync(0,'utf8'),'')
 assert.ok(args.at(-1).includes('Never publish'))
 assert.doesNotMatch(fs.readFileSync('.git/config','utf8'),/remote "origin"/)
 fs.writeFileSync(args[args.indexOf('--output-last-message')+1],args[args.indexOf('--sandbox')+1])
 `,{mode:0o700})
 const worker=actions(dir,cfg,fake)
 t.after(()=>worker.close())
 assert.equal(worker.history()[0].status,'Interrupted')
 for(const [task,mode] of [['review','read-only'],['fix','workspace-write']]){
  const j=await worker.post({...queue,task,brief:'example'})
  const job=await result(worker,j.id)
  assert.equal(job.status,'Ready for review',job.result)
  assert.equal(job.result,mode)
 }
})
