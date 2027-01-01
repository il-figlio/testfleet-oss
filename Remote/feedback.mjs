import fs from 'node:fs'
import path from 'node:path'
import os from 'node:os'
import {createHash,randomUUID} from 'node:crypto'
import {execFile} from 'node:child_process'
import {promisify} from 'node:util'
import {fileURLToPath} from 'node:url'
const run=promisify(execFile)
const root=path.dirname(fileURLToPath(import.meta.url))
const dir=path.join(os.homedir(),'.local/state/testfleet/feedback')
const read=f=>JSON.parse(fs.readFileSync(f,'utf8'))
const file=name=>path.join(dir,name)
const valid=id=>/^[a-f0-9]{36}$/.test(id)
function write(name,data){
 const tmp=file(randomUUID()+'.tmp')
 fs.writeFileSync(tmp,data,{mode:0o600})
 fs.renameSync(tmp,file(name))
}
function photo(name,data){
 if(data.length>20000000 || !(data.readUInt16BE(0)===0xffd8||data.readUInt32BE(0)===0x89504e47))throw Error('Unsupported image')
 write(name,data)
 return name
}
async function collectApple(repo){
 const started=Date.now()
 const {stdout}=await run(path.join(root,'collect-apple'),[repo],{timeout:240000,maxBuffer:16000000})
 const {reports,apps,failed,portfolio}=JSON.parse(stdout)
 await Promise.all(portfolio.map(async app=>{
  const template=app.iconTemplate
  delete app.iconTemplate
  if(!template||!/^\d+$/.test(app.id))return
  const name=app.id+'.png'
  try{
   const url=new URL(template.replaceAll('{w}','128').replaceAll('{h}','128').replaceAll('{f}','png'))
   if(url.protocol!=='https:'||!url.hostname.endsWith('.mzstatic.com'))return
   const result=await fetch(url,{redirect:'error',signal:AbortSignal.timeout(10000)})
   if(result.ok)photo(name,Buffer.from(await result.arrayBuffer()))
  }catch{}
  if(fs.existsSync(file(name)))app.icon=name
 }))
 // A live check or a change made during this collection is more recent.
 const latest=fs.existsSync(file('apps.json'))?read(file('apps.json')):[]
 for(const app of portfolio){
  const last=latest.find(a=>a.id===app.id&&a.bundle===app.bundle)
  if(last?.checkedAt>started){app.builds=last.builds;app.checkedAt=last.checkedAt;app.error=false}
  else if(!app.error)app.checkedAt=started
 }
 write('apps.json',JSON.stringify(portfolio.sort((a,b)=>a.name.localeCompare(b.name))))
 let missing=0
 for(const {urls,...r} of reports){
  r.id=createHash('sha256').update('apple:'+r.id).digest('hex').slice(0,36)

  r.images=[]
  for(const [i,url] of urls.entries()){
   const name=r.id+'-'+i+'.img'
   if(fs.existsSync(file(name))){r.images.push(name);continue}
   try{
    const u=new URL(url)
    if(u.protocol!=='https:'||u.hostname!=='tf-feedback.itunes.apple.com')throw Error()
    const result=await fetch(u,{redirect:'error',signal:AbortSignal.timeout(25000)})
    if(!result.ok)throw Error()
    r.images.push(photo(name,Buffer.from(await result.arrayBuffer())))
   }catch{missing++}
  }
  write(r.id+'.json',JSON.stringify(r))
 }
 return {apps,failed,missing}
}
export function appleInbox(index={}){
 const {apple='Connecting',appleTime,reports=[]}=index
 return {apple,appleTime,reports:reports.filter(r=>r.source==='TestFlight'&&valid(r.id))}
}
export function inbox(){
 try{return appleInbox(read(file('index.json')))}catch{return appleInbox()}
}
export function imageData(name){
 if(!/^[a-f0-9]{36}-[0-9]+\.img$/.test(name)||!inbox().reports.some(r=>r.images?.includes(name)))throw Error()
 return fs.readFileSync(file(name))
}
export function startFeedback(repo){
 fs.mkdirSync(dir,{recursive:true,mode:0o700})
 const status=inbox()
 function update(){
  const reports=[]
  for(const f of fs.readdirSync(dir)){
   if(!valid(f.slice(0,-5))||!f.endsWith('.json'))continue
   const r=read(file(f))
   if(r.source==='TestFlight'&&f===r.id+'.json')reports.push(r)
  }
  status.reports=reports.sort((a,b)=>Date.parse(b.date)-Date.parse(a.date))
  write('index.json',JSON.stringify(status))
 }
 async function poll(){
  try{
   const result=await collectApple(repo)
   status.apple='Apple · '+(result.apps-result.failed)+'/'+result.apps+' apps'+(result.missing?' · '+result.missing+' images pending':'')
   status.appleTime=Date.now()
  }catch{status.apple='Apple sync delayed'}
  try{update()}finally{setTimeout(poll,600000)}
 }
 poll()
}
