// Owner routes must keep their regular authorization and Origin checks. A worker
// credential is only an additional requirement for that worker's own updates.
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {randomBytes,randomUUID,createHash,timingSafeEqual} from 'node:crypto'

export function privateOrigin(value){
 try{
  const url=new URL(value)
  if(url.protocol==='https:'&&!url.username&&!url.password&&url.pathname==='/'&&!url.search&&!url.hash)return url.origin
 }catch{}
 return null
}
const count=n=>Number.isFinite(n)&&n>=0?n:null
const label=(value,n=128)=>typeof value==='string'&&!/(?:^|\s)(?:~?\/)|\/Users\/|\/home\/|file:\/\//i.test(value)?value.replace(/[\x00-\x1f\x7f]/g,'').trim().slice(0,n):''
const validHost=value=>typeof value==='string'&&/^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,127}$/.test(value)
const array=v=>Array.isArray(v)?v:[]
const idPattern=/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
const digest=value=>createHash('sha256').update(value).digest()

// Apply the same allowlist before transmission and before persistence. Never
// transport a checkout path, a build path, a remote URL, credentials or source.
export function metadata(raw){
 if(!Array.isArray(raw?.apps)||!validHost(raw.host))throw Error('Invalid inventory')
 let truncated=raw.truncated===true,budget=2400
 function bounded(rows){
  if(rows.length>budget)truncated=true
  const items=rows.slice(0,budget)
  budget-=items.length
  return items
 }
 const tools={}
 for(const key of ['xcodebuild','Git','iPhone SDK','simctl','macOS']){
  const version=typeof raw.tools?.[key]==='string'&&raw.tools[key].includes('/')?'Installed':label(raw.tools?.[key])
  if(version)tools[key]=version
 }
 const apps=bounded(raw.apps).map(a=>{
  if(typeof a.id!=='string'||!/^local-[\w.-]{1,100}$/.test(a.id))throw Error('Invalid local app')
  return {id:a.id,name:label(a.name),bundle:label(a.bundle,255),team:label(a.team)||null,
   projects:bounded(array(a.projects)).map(p=>({
    path:null,repo:null,branch:label(p.branch)||null,
    head:typeof p.head==='string'&&/^[a-f0-9]{7,64}$/.test(p.head)?p.head:null,
    dirty:count(p.dirty),ahead:count(p.ahead),behind:count(p.behind),
    release:p.release?.platform==='IOS'&&[p.release.version,p.release.number].every(n=>typeof n==='string'&&/^\d{1,12}(?:\.\d{1,12}){0,2}$/.test(n))?
      {platform:'IOS',version:p.release.version,number:p.release.number}:null
   })),
   builds:bounded(array(a.builds)).map(b=>({
    path:null,kind:label(b.kind,20),tool:label(b.tool,40),number:label(b.number,48),version:label(b.version,48),
    date:label(b.date,48),platform:label(b.platform,40),
    ...(['dry-run','staging'].includes(b.purpose)?{purpose:b.purpose}:{})
   }))}
 })
 const diagnostics=array(raw.diagnostics).slice(0,40).map(d=>({
  level:label(d.level,16),title:label(d.title),detail:label(d.detail,256)
 }))
 return {host:raw.host,at:count(raw.at),tools,apps,diagnostics,truncated,roots:[],
  freeGB:count(raw.freeGB),memoryGB:count(raw.memoryGB),cpuCount:count(raw.cpuCount),load1:count(raw.load1)}
}

export function pairing({origin,dir=path.join(os.homedir(),'.local/state/testfleet/paired'),now=Date.now}={}){
 let invitation
 const hostOrigin=privateOrigin(origin)
 const file=id=>path.join(dir,id+'.json')
 function load(id){
  if(typeof id!=='string'||!idPattern.test(id))return
  try{
   const record=JSON.parse(fs.readFileSync(file(id),'utf8'))
   if(record.id===id)return record
  }catch{}
 }
 function save(record){
  fs.mkdirSync(dir,{recursive:true,mode:0o700})
  const temp=path.join(dir,randomUUID()+'.tmp')
  try{
   fs.writeFileSync(temp,JSON.stringify(record),{flag:'wx',mode:0o600})
   fs.renameSync(temp,file(record.id))
  }finally{fs.rmSync(temp,{force:true})}
 }
 function machines(){
  if(!fs.existsSync(dir))return []
  return fs.readdirSync(dir).filter(n=>n.endsWith('.json')).flatMap(n=>{
   const row=load(n.slice(0,-5))
   if(!row)return []
   const {id,host,at,snapshot}=row
   return [{id,host,label:host,at,snapshot,online:!!snapshot&&now()-at<12*60000}]
  }).sort((a,b)=>a.label.localeCompare(b.label))
 }
 function handle(data){
  if(data?.op==='list')return {machines:machines()}
  if(data?.op==='revoke'){
   if(!load(data.id))return
   fs.unlinkSync(file(data.id))
   return {ok:true}
  }
  if(!hostOrigin)return
  if(data?.op==='invite'){
   const code=randomBytes(12).toString('base64url'),until=now()+300000
   invitation={proof:digest(code),until}
   return {code,origin:hostOrigin,until}
  }
  if(data?.op==='pair'){
   if(!invitation||now()>=invitation.until||!validHost(data.host)||typeof data.code!=='string'||
    !timingSafeEqual(digest(data.code),invitation.proof))return
   invitation=undefined
   const id=randomUUID(),token=randomBytes(32).toString('base64url')
   save({id,host:data.host,proof:digest(token).toString('hex'),at:now(),snapshot:null})
   return {id,token}
  }
  if(data?.op!=='sync'&&data?.op!=='leave')return
  const record=load(data.id)
  if(!record||typeof data.token!=='string'||!timingSafeEqual(digest(data.token),Buffer.from(record.proof,'hex')))return
  if(data.op==='leave'){
   fs.unlinkSync(file(record.id))
   return {ok:true}
  }
  let snapshot
  try{snapshot=metadata(data.snapshot)}catch{return}
  if(snapshot.host!==record.host)return
  save({...record,at:now(),snapshot})
  return {ok:true}
 }
 return {machines,handle}
}
