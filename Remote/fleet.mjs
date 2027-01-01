import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {execFile} from 'node:child_process'
import {promisify} from 'node:util'
import {fileURLToPath} from 'node:url'
const exec=promisify(execFile)
const probe=fileURLToPath(new URL('./inventory.py',import.meta.url))
// Keep the old Studio alias for saved job references. New installs use local.
export const localLabel=()=>{
 try{return JSON.parse(fs.readFileSync(path.join(os.homedir(),'.config/testfleet/remote.json'))).inventoryOnly?'local':'Studio'}
 catch{return 'Studio'}
}
const rex='/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex'
const read=out=>{
 const line=out.split('\n').findLast(line=>line.startsWith('TESTFLEET_DATA '))
 return JSON.parse(line.slice('TESTFLEET_DATA '.length))
}
async function snapshot(label,sources=false){
 const flags=sources?['--sources']:[]
 if(label===localLabel())return read((await exec('/usr/bin/python3',[probe,...flags],{timeout:60000})).stdout)
 const call=async(...args)=>(await exec(rex,['-S',label,'--timeout','6s',...args],{timeout:15000,maxBuffer:4000000})).stdout
 const session=JSON.parse(await call('new',sources?'TestFleet source check':'TestFleet inventory','--json','--shell=none','--','/usr/bin/python3','-c',fs.readFileSync(probe,'utf8'),'--terminal',...flags))
 for(let i=0;i<30;i++){
  await new Promise(r=>setTimeout(r,1200))
  const output=await call('capture','-s',session.session_id,'-b',session.initial_windows[0].block_ids[0],'--unwrap','--trim')
  if(output.includes('TESTFLEET_DATA ')){try{return read(output)}catch{/* incomplete frame */}}
 }
 throw Error('No inventory')
}
let busy=false
export async function sync(file,hosts){
 if(busy)return
 busy=true
 try{
  const previous=fs.existsSync(file)?JSON.parse(fs.readFileSync(file)):[]
  const rows=await Promise.all([localLabel(),...hosts].map(async label=>{
   try{return {...await snapshot(label),label,online:true}}
   catch{return {...previous.find(x=>x.label===label),label,online:false}}
  }))
  fs.writeFileSync(file+'.tmp',JSON.stringify(rows),{mode:0o600})
  fs.renameSync(file+'.tmp',file)
 }finally{busy=false}
}

// Schedule a single host probe, coalescing duplicate taps. Only trusted local
// configuration can authorize Rex labels. No caller-supplied paths or commands.
const checks=new Map()
export async function sourceCheck(label){
 if(typeof label!=='string'||!/^[a-zA-Z0-9][a-zA-Z0-9._-]{0,95}$/.test(label))throw Error('Invalid machine')
 if(label!==localLabel()){
  const {hosts}=JSON.parse(fs.readFileSync(path.join(os.homedir(),'.config/testfleet/work.json'),'utf8'))
  if(!Array.isArray(hosts)||!hosts.includes(label))throw Error('Unknown machine')
 }
 if(!checks.has(label))checks.set(label,snapshot(label,true)
  .then(data=>({...data,label,online:true})).finally(()=>checks.delete(label)))
 return checks.get(label)
}
