import {test} from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import path from 'node:path'
import os from 'node:os'
import {flags,FlagError} from './flags.mjs'

const tuple={id:'10',build:'abc-4'}
const data={...tuple,op:'review',revision:0,key:'newLighting',value:true}
const url='/features/com.example.demo/IOS/1.1/4.json'
function fixture(t){
 const dir=fs.mkdtempSync(path.join(os.tmpdir(),'testfleet-flags-'))
 t.after(()=>fs.rmSync(dir,{recursive:true,force:true}))
 const build={appleID:'abc-4',number:'4',version:'1.1',platform:'IOS',date:'2026-12-01',expires:'2027-03-01',state:'VALID',expired:false}
 const app={id:'10',name:'Demo',bundle:'com.example.demo',builds:[build]}
 const work={file:key=>path.join(dir,key),apps:()=>[app]}
 const events=[]
 let clock=Date.parse('2026-12-29')
 const make=()=>flags(work,async req=>{
  assert.deepEqual(req,{op:'list',app:'10',bundle:'com.example.demo'})
  return app
 },{now:()=>clock,audit:r=>events.push(r)})
 const service=make()
 const confirm=ticket=>service.request({...tuple,op:'confirm',token:ticket.token})
 return {...service,make,app,build,events,confirm,advance:n=>clock+=n}
}
test('The runtime delivers only the reviewed build, excludes administrative metadata and supports a default reset',async t=>{
 const f=fixture(t)
 const initial=await f.request({...tuple,op:'load'})
 assert.deepEqual(initial.flags,{})
 const ticket=await f.request(data)
 assert.equal(f.runtime(url),undefined)
 const saved=await f.confirm(ticket)
 assert.equal(saved.revision,1)
 assert.deepEqual(f.make().runtime(url),{schema:1,bundle:'com.example.demo',platform:'IOS',version:'1.1',number:'4',revision:1,flags:{newLighting:true}})
 for(const other of [url.replace('/4.','/5.'),url.replace('IOS','TVOS'),url.replace('demo','other'),url+'?q',url.replace('1.1','1.10')]){
  assert.equal(f.runtime(other),undefined)
 }
 await assert.rejects(f.confirm(ticket),FlagError)
 await assert.rejects(f.request({...data,value:false}),FlagError)
 const next=await f.request({...data,revision:1,value:false})
 await f.confirm(next)
 assert.deepEqual(f.runtime(url).flags,{newLighting:false})
 await f.confirm(await f.request({...data,revision:2,value:null}))
 assert.deepEqual(f.runtime(url).flags,{})
 assert.equal(f.events.length,3)
 assert.equal(JSON.stringify(f.events).includes('newLighting'),false)
})
test('Expired, superseded and mismatched tickets cannot publish, even on an empty build',async t=>{
 const f=fixture(t)
 const expired=await f.request(data)
 f.advance(120001)
 await assert.rejects(f.confirm(expired),FlagError)
 const stale=await f.request(data),fresh=await f.request(data)
 await assert.rejects(f.confirm(stale),FlagError)
 await assert.rejects(f.request({...tuple,op:'confirm',id:'20',token:fresh.token}),FlagError)
 for(const changes of [{number:'5'},{version:'1.2'},{date:'2026-12-02'},{expired:true},{platform:'MAC_OS'},{state:'PROCESSING'}]){
  const faulty=fixture(t)
  const pending=await faulty.request(data)
  Object.assign(faulty.build,changes)
  await assert.rejects(faulty.confirm(pending),FlagError)
  assert.equal(faulty.runtime(url),undefined)
 }
 assert.equal(f.events.length,0)
})
test('Ambiguous builds, bad key names and non-boolean values fail closed',async t=>{
 const f=fixture(t)
 for(const key of ['__proto__','constructor','hasOwnProperty','has spaces','a'.repeat(49),'flag/unsafe','']){
  await assert.rejects(f.request({...data,key}),FlagError)
 }
 for(const value of [undefined,null,[],0,'enabled'])await assert.rejects(f.request({...data,value}),FlagError)
 await assert.rejects(f.request({...data,id:'12'}),FlagError)
 f.app.builds.push({...f.build,appleID:'different-id'})
 await assert.rejects(f.request(data),FlagError)
})
test('An expired build stops serving private flags',async t=>{
 const f=fixture(t)
 await f.confirm(await f.request(data))
 f.build.expired=true
 assert.equal(f.runtime(url),undefined)
 f.build.expired=false
 f.advance(90*86400000)
 assert.equal(f.runtime(url),undefined)
})
