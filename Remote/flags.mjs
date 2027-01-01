import {randomUUID} from 'node:crypto'
import fs from 'node:fs'

export class FlagError extends Error {}
function check(ok,reason='Flags changed. Reload this build and review again.'){
 if(!ok)throw new FlagError(reason)
}
const numeric=v=>typeof v==='string'&&/^\d{1,12}(?:\.\d{1,12}){0,2}$/.test(v)
const keyPattern=/^[a-z][A-Za-z0-9_-]{0,47}$/
const same=(a,b)=>a.bundle===b.bundle&&a.version===b.version&&a.number===b.number&&a.platform===b.platform
const external=e=>({schema:1,bundle:e.bundle,platform:e.platform,version:e.version,number:e.number,revision:e.revision,flags:e.flags})

export function flags(work,apple,{now=Date.now,audit=()=>{}}={}){
 const file=work.file('build-flags.json'),pending=new Map()
 const rows=()=>{
  const list=fs.existsSync(file)?JSON.parse(fs.readFileSync(file,'utf8')):[]
  check(Array.isArray(list))
  return list
 }
 async function target(d){
  const app=work.apps().find(a=>a.id===d.id)
  check(typeof app?.bundle==='string'&&/^[a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9_-]+)+$/.test(app.bundle)&&
   typeof d.build==='string'&&d.build.length>0)
  const result=await apple({op:'list',app:app.id,bundle:app.bundle})
  check(result.id===app.id&&result.bundle===app.bundle&&result.name)
  const b=result.builds.find(b=>b.appleID===d.build)
  check(b&&b.expired===false&&b.date&&(!b.expires||Date.parse(b.expires)>now())&&b.state==='VALID'&&numeric(b.number)&&numeric(b.version)&&b.platform==='IOS'&&
   result.builds.filter(x=>x.platform===b.platform&&x.number===b.number&&x.version===b.version).length===1,
   'Select a valid, unexpired iOS build with a unique version and build number.')
  return {id:app.id,build:b.appleID,date:b.date,expires:b.expires||null,bundle:app.bundle,version:b.version,number:b.number,platform:b.platform,name:result.name}
 }
 function current(t){
  const matching=rows().filter(r=>same(r,t))
  check(matching.length<=1)
  const entry=matching[0]
  if(!entry)return {...t,revision:0,flags:{}}
  check(entry.id===t.id&&entry.build===t.build&&entry.date===t.date)
  return {...t,revision:entry.revision,flags:entry.flags}
 }
 async function request(d){
  if(d.op==='confirm'){
   const t=pending.get(d.token)
   pending.delete(d.token)
   check(t&&d.id===t.id&&d.build===t.build&&t.until>now())
   const value=current(await target(d))
   check(same(value,t)&&value.name===t.name&&value.date===t.date&&value.expires===t.expires&&
    value.revision===t.revision&&t.until>now())
   const list=rows().filter(r=>!same(r,t))
   const entry={...value,flags:t.flags,revision:t.revision+1}
   const tmp=file+'.'+randomUUID()
   fs.writeFileSync(tmp,JSON.stringify([...list,entry]),{mode:0o600,flag:'wx'})
   fs.renameSync(tmp,file)
   const result=current(value)
   check(result.revision===entry.revision)
   audit({at:now(),appId:t.id,build:t.number,action:'Feature flags',source:'Workspace',status:'Published'})
   return result
  }
  check(d.op==='load'||d.op==='review')
  const state=current(await target(d))
  if(d.op==='load')return state
  check(state.revision===d.revision)
  const key=d.key
  check(typeof key==='string'&&keyPattern.test(key)&&!Object.hasOwn(Object.prototype,key),'Start with a lowercase letter. Use up to 48 letters, digits, hyphens or underscores.')
  check(d.value===null||typeof d.value==='boolean')
  const before=state.flags[key]??null
  check(before!==d.value,'No changes to publish.')
  const values={...state.flags}
  if(d.value===null)delete values[key]
  else values[key]=d.value
  check(Object.keys(values).length<=100,'Up to 100 flags per build.')
  const token=randomUUID(),until=now()+120000
  for(const [k,t] of pending)if(t.until<=now()||t.build===state.build)pending.delete(k)
  pending.set(token,{...state,flags:values,until})
  return {...state,key,before,value:d.value,token,until}
 }
 // Runtime responses contain no tester, group, app record or reviewer details.
 function runtime(path){
  const m=/^\/features\/([a-z0-9._-]{1,255})\/IOS\/([0-9.]+)\/([0-9.]+)\.json$/i.exec(path)
  if(!m||!numeric(m[2])||!numeric(m[3]))return
  const selected=rows().filter(r=>same(r,{bundle:m[1],version:m[2],number:m[3],platform:'IOS'}))
  if(selected.length!==1)return
  const entry=selected[0]
  const app=work.apps().find(a=>a.id===entry.id&&a.bundle===m[1])
  const current=app?.builds?.find(b=>b.appleID===entry.build)
  if(!app||entry.expires&&!(Date.parse(entry.expires)>now())||current&&(current.expired||current.state!=='VALID'||
   current.version!==entry.version||current.number!==entry.number||current.platform!==entry.platform||current.date!==entry.date))return
  return external(selected[0])
 }
 return {request,runtime}
}
