import test from 'node:test'
import assert from 'node:assert/strict'
import {distribution} from './distribution.mjs'

function fixture(){
 const build=number=>({number,appleID:'id'+number,platform:'IOS',version:'1',date:'today',expired:false,state:'VALID'})
 const app={id:'1',bundle:'one',name:'Ante MC Mobile',builds:[build('413'),build('410'),{...build('403'),expired:true},{...build('500'),state:'PROCESSING'}]}
 const other={id:'2',bundle:'two',name:'Ante Mobile',builds:[build('480')]}
 const writes=[],notes=[{locale:'en-US',text:'Old',id:'existing'}]
 const opts={app,writes,notes}
 const beta=distribution({apps:()=>[app,other],refreshBuilds:a=>opts.cache=a},async d=>{
  if(d.op==='list')return structuredClone(d.app==='1'?app:other)
  if(d.op==='detail')return structuredClone({notes})
  writes.push(d)
  if(d.build===opts.fail)throw Error()
  if(d.op==='expire')app.builds.find(b=>b.appleID===d.build).expired=true
  else notes[0].text=d.note
 })
 return Object.assign(opts,beta)
}
const all={id:'1',action:'all'},single={id:'1',action:'expire',build:'id413'}
test('one build only, verified, cached and single use',async()=>{
 const f=fixture(),t=await f.plan(single)
 assert.equal(t.phrase,'EXPIRE 413')
 assert.equal(f.writes.length,0)
 assert.equal((await f.confirm(t)).verified,true)
 assert.equal(await f.confirm(t),undefined)
 assert.equal(f.cache.builds[1].expired,false)
 assert.equal(f.writes.length,1)
})
test('reject mismatched app, wrong phrase, changed build list, processing and expired',async()=>{
 const f=fixture()
 for(const build of ['id480','id500','id403'])assert.equal(await f.plan({...single,build}),undefined)
 for(const change of [{id:'2'},{phrase:'Ante Mobile'},{action:'expire'}])assert.equal(await f.confirm({...await f.plan(all),...change}),undefined)
 const t=await f.plan(all)
 f.app.builds[3].state='VALID'
 assert.equal(await f.confirm(t),undefined)
 assert.equal(f.writes.length,0)
})
test('all lists each eligible build, reconciles partial failures',async()=>{
 const f=fixture(),t=await f.plan(all)
 assert.equal(t.phrase,'Ante MC Mobile')
 assert.equal(t.targets.length,2)
 assert.equal(t.skipped.length,1)
 f.fail='id410'
 const result=await f.confirm(t)
 assert.equal(result.verified,false)
 assert.equal(result.count,1)
 assert.equal(result.remaining[0].number,'410')
})
test('notes compare original and verify saved content',async()=>{
 const f=fixture(),d={...single,action:'notes',locale:'en-US',previous:'Old',note:'New'}
 const t=await f.plan(d)
 f.notes[0].text='Updated'
 assert.equal(await f.confirm(t),undefined)
 assert.equal(await f.plan(d),undefined)
 assert.equal(f.writes.length,0)
 assert.ok((await f.confirm(await f.plan({...d,previous:'Updated'}))).verified)
 assert.equal(f.writes[0].localization,'existing')
})
