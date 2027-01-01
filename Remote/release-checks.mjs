import fs from 'node:fs'
import path from 'node:path'
import os from 'node:os'
import {randomUUID} from 'node:crypto'
import {isDeepStrictEqual} from 'node:util'
import {listRecords} from './intelligence.mjs'

// Owner attestations are separate from Apple's metadata checks. A lab capture
// alone never means someone verified an upgrade or played through a game.
export class ProductionError extends Error {}
export function ensure(value,message='This release changed. Refresh and review it again.'){
 if(!value)throw new ProductionError(message)
}
const yesNo=['device','offline','policy','disclosures','blockers','crashes','support']
const read=file=>JSON.parse(fs.readFileSync(file,'utf8'))
const compact=b=>({build:b.appleID,number:b.number,version:b.version,date:b.date,platform:b.platform})
export function buildKey(a,b){
 return {id:a.id,bundle:a.bundle,...compact(b)}
}
function ownerInput(d,devices){
 ensure(d&&typeof d==='object'&&!Array.isArray(d))
 const answer={}
 for(const k of yesNo){
  ensure(typeof d[k]==='boolean')
  answer[k]=d[k]
 }
 ensure(['pending','pass','failed','none'].includes(d.saves))
 ensure(typeof d.game==='boolean'&&Number.isInteger(d.minutes)&&d.minutes>=0&&d.minutes<=600000)
 ensure(d.game||d.minutes===0)
 ensure(typeof d.note==='string'&&d.note.length<=500&&!/[\u0000-\u0008\u000b-\u001f\u007f]/.test(d.note),'Use a short testing note without private data.')
 ensure(Array.isArray(d.devices)&&d.devices.every(s=>devices.includes(s)))
 return {...answer,saves:d.saves,game:d.game,minutes:d.minutes,note:d.note.trim(),devices:devices.filter(x=>d.devices.includes(x))}
}
const empty=game=>({device:false,devices:[],offline:false,policy:false,disclosures:false,blockers:false,crashes:false,support:false,
 saves:'pending',game:!!game,minutes:0,note:''})
function ownerChecks(values,devices){
 const checks=[
  ...(devices.length?devices.map(x=>['device/'+x,'Tested on '+x]):[['device','Tested on a physical device']]),
  ['saves','Existing saves and upgrades'],
  ['crashes','Crashes reviewed'],
  ['support','Support and bug reports work'],
  ['offline','Offline or connection loss tested'],
  ['policy','Privacy policy opens in the app'],
  ['disclosures','Apple privacy answers verified'],
  ['blockers','No unresolved release blockers']
 ]
 if(values.game)checks.push(['play','10 hours of gameplay'])
 return checks.map(([key,label])=>{
  const pass=key.startsWith('device/')?values.devices.includes(key.slice(7)):key==='play'?values.minutes>=600:
   key==='saves'?(values.saves==='pass'||!values.game&&values.saves==='none'):values[key]
  return {key,label,state:pass?'pass':key==='saves'&&values.saves==='failed'?'failed':'pending'}
 })
}
export function releaseChecks(work,{labRoot=path.join(os.homedir(),'.local/state/testfleet/lab'),records=listRecords}={}){
 const file=work.file('production-checks.json')
 function policy(a){
  const f=work.file('production-policy.json')
  const local=fs.existsSync(f)?read(f)[a.id]:null
  if(!local)return {game:a.game===true,devices:[]}
  ensure(local.bundle===a.bundle&&typeof local.game==='boolean'&&Array.isArray(local.devices)&&local.devices.length<=12&&
   local.devices.every(s=>typeof s==='string'&&s.trim()&&s.length<64)&&new Set(local.devices).size===local.devices.length,
   'Check the release policy for this app on the Mac.')
  return {game:local.game||a.game===true,devices:local.devices}
 }
 function all(){
  if(!fs.existsSync(file))return []
  const rows=read(file)
  ensure(Array.isArray(rows),'Check the saved release evidence on the workspace Mac.')
  return rows
 }
 function flags(a,b){
  const flagFile=work.file('build-flags.json')
  const list=fs.existsSync(flagFile)?read(flagFile):[]
  ensure(Array.isArray(list))
  const rows=list.filter(f=>f.bundle===a.bundle&&f.platform==='IOS'&&f.number===b.number&&f.version===b.version)
  const f=rows[0]
  if(!f)return {revision:0,flags:{}}
  ensure(rows.length===1&&f.id===a.id&&f.build===b.appleID&&f.date===b.date&&Number.isSafeInteger(f.revision)&&
   f.flags&&Object.values(f.flags).every(v=>typeof v==='boolean'),'Check the feature flag record for this build.')
  return {revision:f.revision,flags:f.flags}
 }
 function state(a,b){
  const rows=all(),key=buildKey(a,b)
  const sameApp=rows.filter(x=>x.key.id===a.id&&x.key.bundle===a.bundle)
  const matches=sameApp.filter(x=>x.key.build===b.appleID)
  const requirements=policy(a)
  const record=matches[0],settings={...flags(a,b),...requirements,crashes:a.crashes??null}
  ensure(!record||matches.length===1&&isDeepStrictEqual(record.key,key),'The saved evidence belongs to a different upload.')
  const value=record?ownerInput({...record.value,devices:record.value.devices.filter(d=>settings.devices.includes(d))},settings.devices):empty(settings.game||sameApp[0]?.value.game)
  if(settings.game)value.game=true
  const checks=ownerChecks(value,settings.devices)
  const stale=!!record&&!isDeepStrictEqual(record.settings,settings)
  if(stale)checks.push({key:'changed',label:'Recheck flags, crashes and device requirements',state:'pending'})
  return {value,checks,settings,stale,revision:record?.revision??0,at:record?.at??null,
   ready:checks.every(c=>c.state==='pass')}
 }
 function plan(a,b,answer){
  const required=policy(a),data=ownerInput(answer,required.devices)
  ensure(!required.game||data.game,'Confirm gameplay for this game.')
  ensure(!data.game||data.saves!=='none','Review save upgrades for this game.')
  return data
 }
 function save(a,b,qa,value,at){
  ensure(isDeepStrictEqual(qa,state(a,b)))
  const key=buildKey(a,b)
  const rows=all().filter(x=>!(x.key.id===a.id&&x.key.build===b.appleID))
  rows.unshift({key,value:plan(a,b,value),revision:qa.revision+1,settings:qa.settings,at})
  const tmp=file+'.'+randomUUID()
  try{
   fs.writeFileSync(tmp,JSON.stringify(rows),{mode:0o600,flag:'wx'})
   fs.renameSync(tmp,file)
  }finally{fs.rmSync(tmp,{force:true})}
  const check=state(a,b)
  ensure(check.revision===qa.revision+1)
  return check
 }
 async function evidence(a,b){
  const result={lab:[],archives:[]}
  // Only return outcomes. No test save, file path, screenshot or console text
  // is transferred when opening a production panel.
  try{
   if(fs.existsSync(labRoot))for(const folder of fs.readdirSync(labRoot,{withFileTypes:true})){
    if(!folder.isDirectory()||!/^[a-f0-9-]{36}$/.test(folder.name))continue
    const p=path.join(labRoot,folder.name,'run.json')
    if(!fs.existsSync(p)||!fs.lstatSync(p).isFile())continue
    const r=read(p)
    if(r.bundle!==a.bundle||String(r.build)!==b.number||r.version!==b.version)continue
    const assertions=Array.isArray(r.assertions)?r.assertions:[]
    result.lab.push({at:r.at,device:r.device,previous:r.previous||null,status:r.status,passed:assertions.filter(x=>x.ok===true).length,
      total:assertions.length,documentsRetained:r.documentsRetained===true})
   }
   result.lab.sort((a,b)=>b.at-a.at)
   result.lab=result.lab.slice(0,6)
  }catch{result.labUnavailable=true}
  try{
   result.archives=(await records({bundle:a.bundle})).filter(r=>r.bundle===a.bundle&&r.version===b.version&&String(r.build)===b.number&&r.mode!=='dry-run')
    .slice(0,3).map(r=>({head:r.head,source:r.source,hash:r.artifact?.binarySHA256,checks:r.checks.length,
     passed:r.checks.filter(x=>x.ok===true).length,machine:r.machine}))
  }catch{result.archivesUnavailable=true}
  return result
 }
 return {state,plan,save,evidence}
}
