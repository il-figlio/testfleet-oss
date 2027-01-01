import {randomUUID} from 'node:crypto'
import {execFile} from 'node:child_process'
import {fileURLToPath} from 'node:url'
import {promisify} from 'node:util'
const exec=promisify(execFile)
const helper=fileURLToPath(new URL('./beta-manager',import.meta.url))
export function appleBridge(repo){
 return async request=>{
  const proc=exec(helper,[repo],{timeout:140000,maxBuffer:8000000})
  proc.child.stdin.on('error',()=>{})
  proc.child.stdin.end(JSON.stringify(request))
  const data=JSON.parse((await proc).stdout)
  if('error' in data)throw Error('Apple unavailable')
  return data
 }
}
const eligible=b=>b.expired===false&&b.state==='VALID'
const identity=b=>[b.appleID,b.platform,b.version,b.number,b.date]
const same=(a,b)=>JSON.stringify(a)===JSON.stringify(b)
function snapshot(a,app){
 if(!a||app.id!==a.id||app.bundle!==a.bundle||!a.bundle||!app.name||!Array.isArray(app.builds))throw Error('App mismatch')
 const seen=new Set()
 for(const b of app.builds){
  if(!identity(b).every(v=>typeof v==='string'&&v.length>0)||seen.has(b.appleID)||typeof b.expired!=='boolean'||!b.state)throw Error('Incomplete build list')
  seen.add(b.appleID)
 }
 return app
}
export function distribution(work,call){
 const pending=new Map()
 let writing=false
 const lookup=id=>work.apps().find(a=>a.id===id)
 const list=async a=>snapshot(a,await call({op:'list',app:a.id,bundle:a.bundle}))
 const detail=(a,build)=>call({op:'detail',app:a.id,bundle:a.bundle,build})
 async function plan(d){
  const a=lookup(d.id)
  if(!a)return
  const app=await list(a)
  const {action}=d
  if(action==='list')return app
  const b=app.builds.find(x=>x.appleID===d.build)
  if(action==='detail'&&b)return detail(a,b.appleID)
  if(!['expire','all','notes'].includes(action))return
  const targets=action==='all'?app.builds.filter(eligible):b&&eligible(b)?[b]:[]
  if(!targets.length||targets.some(t=>t.platform==='?'||t.version==='?'))return
  const request={action,id:a.id,name:app.name,bundle:app.bundle,targets}
  if(action==='notes'){
   const note=d.note?.trim()
   if(typeof note!=='string'||!note||note.length>4000||typeof d.locale!=='string')return
   const notes=(await detail(a,b.appleID)).notes
   const previous=notes.find(x=>x.locale===d.locale)
   if(!previous&&d.locale!=='en-US'||(previous?.text||'')!==d.previous||note===d.previous)return
   Object.assign(request,{note,locale:d.locale,previous:previous||null})
  }
  const token=randomUUID()
  for(const [key,value] of pending)if(value.until<Date.now()||value.id===a.id)pending.delete(key)
  const phrase=action==='all'?app.name:action==='expire'?'EXPIRE '+b.number:''
  const ticket={...request,phrase,until:Date.now()+120000}
  pending.set(token,ticket)
  return {...ticket,token,skipped:action==='all'?app.builds.filter(x=>!x.expired&&!eligible(x)):[]}
 }
 async function confirm(d){
  const ticket=pending.get(d.token)
  pending.delete(d.token)
  if(!ticket||writing||d.id!==ticket.id||d.action!==ticket.action||d.phrase!==ticket.phrase||ticket.until<=Date.now())return
  writing=true
  try{
   const a=lookup(ticket.id)
   if(!a||a.bundle!==ticket.bundle)return
   const app=await list(a)
   if(app.name!==ticket.name)return
   const targets=app.builds.filter(x=>eligible(x)&&(ticket.action==='all'||x.appleID===ticket.targets[0].appleID))
   if(!same(targets.map(identity),ticket.targets.map(identity))||ticket.until<=Date.now())return
   const context={app:a.id,bundle:a.bundle}
   if(ticket.action==='notes'){
    const build=targets[0].appleID
    const current=(await detail(a,build)).notes.find(x=>x.locale===ticket.locale)||null
    if(!same(current,ticket.previous)||ticket.until<=Date.now())return
    await call({...context,op:'notes',build,locale:ticket.locale,note:ticket.note,localization:current?.id,previous:current?.text})
    const verified=(await detail(a,build)).notes.some(x=>x.locale===ticket.locale&&x.text===ticket.note)
    return {verified}
   }
   for(const b of targets){
    try{await call({...context,op:'expire',build:b.appleID})}
    catch{break} // Apple changes are not atomic. Reconcile before any further attempt.
   }
   const fresh=await list(a)
   work.refreshBuilds?.(fresh)
   const remaining=targets.filter(b=>!fresh.builds.some(x=>x.appleID===b.appleID&&x.expired))
   const stillAvailable=fresh.builds.filter(eligible)
   return {verified:!remaining.length&&(ticket.action!=='all'||!stillAvailable.length),
    count:targets.length-remaining.length,remaining,stillAvailable,builds:fresh.builds}
  }finally{writing=false}
 }
 return {plan,confirm,busy:()=>writing}
}
