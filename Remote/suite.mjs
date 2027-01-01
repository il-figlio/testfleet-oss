import {builders} from './builders.mjs'
import {sourceCheck} from './fleet.mjs'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {execFile} from 'node:child_process'
import {promisify} from 'node:util'
import {fileURLToPath} from 'node:url'
import {destinations} from './destinations.mjs'
import {tracker} from './triage.mjs'
import {actions} from './actions.mjs'
import {compare,compareBuilds,listRecords} from './intelligence.mjs'
import {inbox} from './feedback.mjs'

const home=os.homedir()
const state=path.join(home,'.local/state/testfleet')
const script=fileURLToPath(new URL('./lab.py',import.meta.url))
async function lab(...args){
 const {stdout}=await promisify(execFile)('/usr/bin/python3',[script,...args],{timeout:750000,maxBuffer:4000000})
 return JSON.parse(stdout)
}
function config(){
 const file=path.join(home,'.config/testfleet/work.json')
 return fs.existsSync(file)?JSON.parse(fs.readFileSync(file)):{}
}
export function suite(work, tasks=actions(), tracking=tracker(state), read=config, reports=inbox, simulator=lab,workers=builders()){
 let running=false,lastError='',checking
 const lookup=id=>work.apps().find(a=>a.id===id)
 async function handle(d,active=false){
  if(!d||typeof d!=='object')return
  const app=lookup(d.id)
  const cfg=read()
  const repo=app&&cfg.projects?.[app.id]?.repo
  const bundle=app?.bundle
  switch(d.op){
   case 'overview': {
    const db=work.get(),status=tracking.all()
    const feedback=reports().reports.map(r=>({...r,triage:status[r.id]}))
    const builds=workers.history().map(job=>{
     if(job.status!=='Built')return job
     const machine=db.machines.find(m=>m.label===job.machine)
     const app=db.apps.find(a=>a.id===job.appId)
     const products=machine?.items?.filter(item=>item.bundle===app?.bundle&&item.path?.includes('/simulator-builds/'+job.id+'/Products/'))
     return products?.length===1?{...job,build:products[0].number,version:products[0].version}:job
    })
    return {apps:db.apps,machines:db.machines,reports:feedback,jobs:[...builds,...tasks.history(),...db.jobs.filter(j=>j.kind!=='edit').map(({request,...job})=>({...job,name:job.kind}))].sort((a,b)=>b.at-a.at).slice(0,100),running,active}
   }
   case 'build':if(!active&&app)return workers.start(d,cfg.hosts||[],work.get().machines);break
   case 'sources':return sourceCheck(d.label)
   case 'triage':return tracking.post(d,reports().reports)
   case 'actions':if(repo)return tasks.get(app.id);break
   case 'queue':
   case 'cancel':
    if(!repo||active&&d.op==='queue')return
    return tasks.post({...d,action:d.op})
   case 'targets':
    if(!checking)checking=destinations(cfg.destinations??[
     {name:'TestFleet',platform:'internal',channel:'Workspace Mac',version:'0.8.0',path:'/Applications/TestFleet.app'},
     {name:'testfleet',platform:'CLI',channel:'Bundled',version:'0.8.0',path:'/Applications/TestFleet.app/Contents/MacOS/testfleet-cli'},
     {name:'Companion',platform:'web',channel:'Tailscale',version:'0.8.0',path:fileURLToPath(new URL('./suite.html',import.meta.url))}
    ]).finally(()=>{checking=null})
    return {targets:await checking}
   case 'records':if(bundle)return {records:await listRecords({bundle})};break
   case 'compare':
    if(!repo)return
    if(d.mode==='builds'){
     if(![d.base,d.head].every(n=>typeof n==='string'&&/^\d{1,10}$/.test(n)))return
     return compareBuilds({repo,bundle,base:d.base,head:d.head})
    }
    return compare({repo,base:d.mode==='previous'?'HEAD^':d.mode==='upstream'?null:'origin/main',head:'HEAD'})
   case 'preview':
    if(typeof d.id==='string'&&/^[a-f0-9-]{36}$/.test(d.id))return simulator('preview','--id',d.id)
    break
   case 'lab':return {...await simulator('inventory'),running,lastError,peach:peachHistory()}
   case 'run': {
    if(d.report||active||running||d.confirmed!==true||!bundle||!Array.isArray(d.devices)||!d.devices.length||d.devices.length>5)return
    const catalog=await simulator('inventory')
    const builds=catalog.apps.filter(a=>a.bundle===bundle).map(a=>a.build)
    if(running||!builds.includes(d.build)||!d.devices.every(t=>catalog.types.includes(t))||new Set(d.devices).size!==d.devices.length)return
    const registered=catalog.apps.find(a=>a.bundle===bundle&&a.build===d.build)
    if(!registered?.version||registered.version!==d.version)return
    const args=['run','--bundle',bundle,'--build',d.build,'--version',d.version]
    if(d.previous){
     if(!builds.includes(d.previous)||Number(d.previous)>=Number(d.build))return
     args.push('--previous',d.previous)
    }
    running=true;lastError=''
    void (async()=>{
     try{
      for(const device of d.devices){
       try{await simulator(...args,'--device',device)}
       catch{lastError='Check the failed run and installed runtimes.'}
      }
     }finally{running=false}
    })()
    return {started:true}
   }
  }
 }
 return {handle}
}
export function shot(url){
 const match=/^\/lab\/([0-9a-f-]{36})\/(before|after|diff|preview)\.png$/.exec(url)
 if(!match)return
 const folder=path.join(state,'lab',match[1])
 const run=JSON.parse(fs.readFileSync(path.join(folder,'run.json')))
 if(run.id!==match[1]||run.report)return
 return fs.readFileSync(path.join(folder,match[2]+'.png'))
}

export function peachHistory(file=path.join(state,'peach','history.jsonl')){
 let rows=[]
 try{
  for(const line of fs.readFileSync(file,'utf8').split('\n')){
   try{
    const r=JSON.parse(line)
    if(!/^[a-f0-9]{40}$/.test(r.sha))continue
    if(!/^https:\/\/peachsim\.com\/sim\/[a-zA-Z0-9%:_-]+$/.test(r.url))delete r.url
    rows.push(r)
   }catch{}
  }
 }catch{}
 return {recent:rows.slice(-10).reverse(),reused:rows.filter(r=>r.status==='Reused').length,
  estimated:Math.round(rows.reduce((sum,r)=>sum+(r.estimatedSeconds||0),0))}
}
