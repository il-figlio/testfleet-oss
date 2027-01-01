import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {execFile} from 'node:child_process'
import {promisify} from 'node:util'
import {fileURLToPath} from 'node:url'
import {randomUUID} from 'node:crypto'

const exec=promisify(execFile)
const script=fileURLToPath(new URL('./discover.py',import.meta.url))
const read=(p,f)=>{try{return JSON.parse(fs.readFileSync(p))}catch{return f}}

// Never promote a discovered project into a trusted execution target.
export function combine(sources,registered){
 const map=new Map(),teams=new Map()
 for(const s of sources)for(const a of s.snapshot?.apps||[]){
  if(!a.bundle||!a.team)continue
  if(!teams.has(a.bundle))teams.set(a.bundle,new Set())
  teams.get(a.bundle).add(a.team)
 }
 for(const s of sources)for(const a of s.snapshot?.apps||[]){
  const choices=teams.get(a.bundle)
  const team=a.team||(choices?.size===1?[...choices][0]:'')
  const key=JSON.stringify([a.bundle||[s.id,a.id],team])
  const matches=registered.filter(r=>a.bundle&&r.bundle===a.bundle&&(!team||!r.team||r.team===team))
  const linked=matches.length===1&&!(choices?.size>1)?matches[0]:null
  if(!map.has(key))map.set(key,{id:a.id,name:linked?.name||a.name,bundle:a.bundle,team,apple:linked?.id,copies:[]})
  map.get(key).copies.push({id:s.id,host:s.host,online:s.online,at:s.at,
   builds:(a.builds||[]).map(({kind,version,number,date,platform,purpose})=>({kind,version,number,date,platform,
    ...(['dry-run','staging'].includes(purpose)?{purpose}:{})})),
   projects:(a.projects||[]).map(({branch,head,ahead,behind,dirty,release})=>({branch,head,ahead,behind,dirty,release}))})
 }
 return [...map.values()].sort((a,b)=>a.name.localeCompare(b.name))
}
export function catalog(work,peers,home=os.homedir()){
 const file=work.file('discovery.json')
 let scanning,issue
 function refresh(){
  if(!scanning)scanning=(async()=>{
   const config=path.join(home,'.config/testfleet/roots.json')
   const roots=fs.existsSync(config)?JSON.parse(fs.readFileSync(config)):[]
   if(!Array.isArray(roots)||!roots.every(x=>typeof x==='string'&&path.isAbsolute(x)))throw Error()
   const {stdout}=await exec('/usr/bin/python3',[script,...roots.flatMap(x=>['--root',x])],{timeout:90000,maxBuffer:16000000})
   const data=JSON.parse(stdout)
   if(!Array.isArray(data.apps))throw Error()
   const tmp=file+'.'+randomUUID()
   fs.writeFileSync(tmp,stdout,{mode:0o600})
   fs.renameSync(tmp,file)
   issue=null
  })().catch(()=>{issue='Scan failed. Check Python 3 and folder permissions on this Mac.'}).finally(()=>{scanning=null})
  return scanning
 }
 function get(){
  const local=read(file,null)
  const paired=peers.machines()
  const sources=local?[{id:'local',host:local.host,at:local.at,online:Date.now()-local.at<1800000,snapshot:local},...paired]:paired
  let events=[]
  try{events=fs.readFileSync(path.join(home,'.local/state/testfleet/agent-events.jsonl'),'utf8').trim().split('\n').slice(-50).reverse().map(line=>JSON.parse(line))}catch{}
  return {entries:combine(sources,work.apps()),scanning:!!scanning,issue,events,
   sources:sources.map(({id,host,at,online,snapshot})=>({id,host,at,online,count:snapshot?.apps?.length||0,
    diagnostics:id==='local'?snapshot?.diagnostics?.map(d=>d.title):[],truncated:snapshot?.truncated,tools:snapshot?.tools,freeGB:snapshot?.freeGB}))}
 }
 return {get,refresh}
}
