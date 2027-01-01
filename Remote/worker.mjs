// Outbound inventory only. No listener, remote command execution or Apple access.
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {fileURLToPath} from 'node:url'
import {execFile} from 'node:child_process'
import {promisify} from 'node:util'
import {createInterface} from 'node:readline'
import {setTimeout as delay} from 'node:timers/promises'
import {metadata,privateOrigin} from './pairing.mjs'
const exec=promisify(execFile)
const home=os.homedir()
const script=fileURLToPath(import.meta.url)
const root=path.dirname(script)
const label='local.testfleet.inventory'
const agentPath=path.join(home,'Library/LaunchAgents',label+'.plist')
const support=path.join(home,'Library/Application Support/TestFleet/Inventory')
const files=['worker.mjs','pairing.mjs','discover.py']
const workerHost=()=>os.hostname().split('.')[0].replace(/[^a-zA-Z0-9_-]/g,'_').slice(0,120)||'Mac'
const config=path.join(home,'.config/testfleet/worker.json')
const fail=message=>{throw new WorkerError(message)}
class WorkerError extends Error {}

async function send(dest,payload,fetcher){
 const origin=privateOrigin(dest)
 if(!origin)fail('Use the private HTTPS address on the pairing screen.')
 const body=JSON.stringify(payload)
 if(Buffer.byteLength(body)>2000000)fail('Inventory too large. Narrow the folders to index.')
 let response
 try{
  response=await fetcher(origin+'/pair',{method:'POST',redirect:'error',signal:AbortSignal.timeout(30000),
   headers:{'Content-Type':'application/json',Origin:origin},body})
 }catch{fail('Cannot reach TestFleet. Check the private connection and HTTPS certificate.')}
 if(response.status===409&&payload.op==='leave')return
 if(response.status===409)fail(payload.op==='pair'?'Invalid or expired code. Request a new code.':'Sync declined. Verify this Mac is still paired.')
 if(!response.ok)fail('Connection declined. Check the TestFleet owner and address.')
 return response.json()
}
export function worker({file=config,fetcher=globalThis.fetch,host=workerHost()}={}){
 const credentials=()=>{
  if(!fs.existsSync(file))fail('Pair this Mac first.')
  const {origin,id,token}=JSON.parse(fs.readFileSync(file,'utf8'))
  if(!privateOrigin(origin)||!id||!token)fail('Invalid worker configuration.')
  return {origin,id,token}
 }
 async function pair(dest,code){
  if(fs.existsSync(file))fail('This Mac is already paired. Disconnect it before pairing again.')
  const origin=privateOrigin(dest)
  if(!code||!origin)fail('Enter the private HTTPS address and one-time code.')
  fs.mkdirSync(path.dirname(file),{recursive:true,mode:0o700})
  const {id,token}=await send(origin,{op:'pair',host,code},fetcher)
  if(!id||!token)fail('Invalid pairing response.')
  fs.writeFileSync(file,JSON.stringify({origin,id,token}),{mode:0o600,flag:'wx'})
 }
 async function sync(scan=discover){
  const {origin,id,token}=credentials()
  const snapshot=metadata({...await scan(),host})
  const result=await send(origin,{op:'sync',id,token,snapshot},fetcher)
  if(!result?.ok)fail('TestFleet could not save the inventory.')
  return snapshot.apps.length
 }
 async function disconnect(){
  const {origin,id,token}=credentials()
  await send(origin,{op:'leave',id,token},fetcher)
  fs.unlinkSync(file)
 }
 return {pair,sync,disconnect,credentials}
}
export function selectedFolders(custom=path.join(home,'.config/testfleet/roots.json')){
 const roots=fs.existsSync(custom)?JSON.parse(fs.readFileSync(custom,'utf8')):[]
 if(!Array.isArray(roots)||!roots.every(r=>typeof r==='string'&&path.isAbsolute(r)))fail('Check your selected folders.')
 return roots
}
async function discover(){
 const roots=selectedFolders()
 const {stdout}=await exec('/usr/bin/python3',['-I',path.join(root,'discover.py'),...roots.flatMap(r=>['--root',r])],{
  maxBuffer:32*1024*1024,timeout:180000,env:{HOME:home,PATH:'/usr/bin:/bin:/usr/sbin:/sbin'}})
 return JSON.parse(stdout)
}
async function readCode(){
 if(process.stdin.isTTY)process.stderr.write('One-time code: ')
 const input=createInterface({input:process.stdin,terminal:false})
 try{for await(const line of input)return line.trim()}finally{input.close()}
}
function escape(s){return s.replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;')}
export function launchAgent(node,workerPath){
 return `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>${label}</string>
<key>ProgramArguments</key><array>
<string>${escape(node)}</string><string>${escape(workerPath)}</string><string>sync</string>
</array><key>RunAtLoad</key><true/><key>StartInterval</key><integer>300</integer>
<key>ProcessType</key><string>Background</string>
</dict></plist>`
}
async function manageAgent(install){
 if(process.platform!=='darwin')fail('Background sync requires macOS.')
 const domain='gui/'+process.getuid()
 const launch=(...args)=>exec('/bin/launchctl',args)
 if(fs.existsSync(agentPath)){
  try{await launch('bootout',domain+'/'+label)}catch{
   const running=await launch('print',domain+'/'+label).then(()=>true,()=>false)
   if(running)fail('Unable to stop the inventory service.')
  }
  fs.unlinkSync(agentPath)
 }
 if(!install){
  for(const name of files)fs.rmSync(path.join(support,name),{force:true})
  return
 }
 fs.mkdirSync(support,{recursive:true,mode:0o700})
 fs.mkdirSync(path.dirname(agentPath),{recursive:true,mode:0o700})
 for(const name of files){
  const from=path.join(root,name),to=path.join(support,name)
  if(from!==to){
   fs.copyFileSync(from,to+'.new')
   fs.renameSync(to+'.new',to)
  }
 }
 fs.writeFileSync(agentPath,launchAgent(process.execPath,path.join(support,'worker.mjs')),{flag:'wx',mode:0o600})
 await launch('bootstrap',domain,agentPath)
}
async function run([cmd,origin]){
 const agent=worker()
 switch(cmd){
 case 'pair':
  if(!privateOrigin(origin))fail('Enter a private HTTPS address.')
  await agent.pair(origin,await readCode())
  return 'Paired. Run sync once or install for background updates.'
 case 'sync': return 'Synced '+await agent.sync()+' apps.'
 case 'start':
  agent.credentials()
  while(fs.existsSync(config)){
   try{await agent.sync()}catch{console.error('Sync unavailable. Retrying in five minutes.')}
   await delay(300000)
  }
  return 'Disconnected.'
 case 'install':
  agent.credentials()
  await manageAgent(true)
  return 'Inventory sync enabled every five minutes.'
 case 'uninstall':
  await manageAgent(false)
  return 'Background inventory stopped.'
 case 'disconnect':
  if(process.platform==='darwin')await manageAgent(false)
  await agent.disconnect()
  return 'Disconnected.'
 default: return 'node worker.mjs pair https://host | sync | install | uninstall | start | disconnect'
 }
}
if(process.argv[1]===script){
 process.umask(0o077)
 run(process.argv.slice(2)).then(console.log).catch(error=>{
  console.error(error instanceof WorkerError?error.message:'Inventory failed. Check your installation and permissions.')
  process.exitCode=1
 })
}
