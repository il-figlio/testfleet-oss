import {localLabel} from './fleet.mjs'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {fileURLToPath} from 'node:url'
import {execFile} from 'node:child_process'
import {promisify} from 'node:util'
import {randomUUID} from 'node:crypto'
const worker=fileURLToPath(new URL('./builder.py',import.meta.url))
const exec=promisify(execFile)
const rex='/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex'
async function dispatch(job){
 const args=[job.appId,job.base,job.id]
 const parse=out=>JSON.parse(out.split('\n').find(s=>s.startsWith('TESTFLEET_RESULT ')).slice(17)).result
 if(job.machine===localLabel())return parse((await exec('/usr/bin/python3',[worker,...args],{timeout:1800000})).stdout)
 const call=async(...args)=>(await exec(rex,['-S',job.machine,'--timeout','8s',...args],{timeout:14000})).stdout
 const task=JSON.parse(await call('new','TestFleet simulator build','--json','--shell=none','--','/usr/bin/python3','-c',fs.readFileSync(worker,'utf8'),...args,'--terminal'))
 for(let i=0;i<360;i++){
  await new Promise(resolve=>setTimeout(resolve,5000))
  const out=await call('capture','-s',task.session_id,'-b',task.initial_windows[0].block_ids[0],'--unwrap','--trim')
  if(out.includes('TESTFLEET_RESULT '))return parse(out)
 }
 throw Error('Timed out')
}
export function builders(dir=path.join(os.homedir(),'.local/state/testfleet'),run=dispatch){
 fs.mkdirSync(dir,{recursive:true,mode:0o700})
 const file=path.join(dir,'builders.json')
 const jobs=fs.existsSync(file)?JSON.parse(fs.readFileSync(file)):[]
 function save(){
  fs.writeFileSync(file+'.tmp',JSON.stringify(jobs),{mode:0o600})
  fs.renameSync(file+'.tmp',file)
 }
 for(const j of jobs)if(j.status==='Running'){j.status='Unknown';save()}
 function start(d,hosts,machines){
  const m=machines.find(x=>x.label===d.label&&x.online)
  const p=m?.projects?.find(p=>p.id===d.id&&p.simulator===true&&p.head===d.head)
  if(!p||d.confirmed!==true||![localLabel(),...hosts].includes(m.label)||!/^[\w.-]+$/.test(m.label)||
     !/^\d+$/.test(d.id)||!/^[0-9a-f]{40}$/.test(d.head)||jobs.some(j=>j.machine===m.label&&j.status==='Running'))return
  const job={id:randomUUID(),name:'Simulator build · '+m.label,machine:m.label,appId:d.id,base:d.head,at:Date.now(),status:'Running'}
  jobs.unshift(job);save()
  void run(job).then(result=>{
   job.status=result==='Built'?'Built':'Blocked'
   job.result=result+' · '+job.machine+' · ~/.local/state/testfleet/simulator-builds/'+job.id
  }).catch(()=>{job.status='Unknown';job.result='Check the selected Mac before retrying.'}).finally(save)
  return {id:job.id}
 }
 return {start,history:()=>jobs}
}
