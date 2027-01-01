// Local CLI only. Nothing in the HTTP server imports this file.
import fs from 'node:fs/promises'
import {createReadStream} from 'node:fs'
import path from 'node:path'
import os from 'node:os'
import {createHash,randomUUID} from 'node:crypto'
import {execFile} from 'node:child_process'
import {promisify} from 'node:util'
import {pathToFileURL} from 'node:url'
import {destinations} from './destinations.mjs'

const home=os.homedir()
const exec=promisify(execFile)
function requireValue(ok,message){if(!ok)throw Error(message)}
const digest=value=>createHash('sha256').update(JSON.stringify(value)).digest('hex')
const safe=s=>typeof s==='string'&&/^[a-zA-Z0-9][a-zA-Z0-9._+-]{0,127}$/.test(s)
async function checksum(file){
 const hash=createHash('sha256')
 for await(const chunk of createReadStream(file))hash.update(chunk)
 return hash.digest('hex')
}
async function inventory(root){
 const files=[]
 let bytes=0,count=0
 async function visit(file,relative){
  const info=await fs.lstat(file)
  requireValue(files.length<100000,'Too many paths')
  if(info.isDirectory()){
   files.push(['directory',relative])
   const names=(await fs.readdir(file)).sort()
   for(const name of names){
    requireValue(!/[\x00-\x1f]/.test(name),'Invalid file name')
    await visit(path.join(file,name),relative?relative+'/'+name:name)
   }
  }else{
   requireValue(info.isFile(),'Use regular files only, without symlinks')
   bytes+=info.size
   requireValue(bytes<=8*1024**3,'Artifact too large')
   count++
   files.push([relative,info.size,await checksum(file),info.mode&0o111])
  }
 }
 await visit(root,'')
 requireValue(bytes>0,'Empty artifact')
 return {sha256:files.length===1&&!files[0][0]?files[0][2]:digest(files),files:count,bytes}
}
async function prepare(entry){
 const {name,platform,version,publish:p,path:file}=entry
 requireValue(typeof name==='string'&&/^[^\s-][^\x00-\x1f]{0,79}$/.test(name)&&p&&safe(version)&&typeof file==='string'&&path.isAbsolute(file),'Check local publish settings')
 const asset=path.basename(file)
 const stat=await fs.lstat(file)
 requireValue(platform==='web'?stat.isDirectory():stat.isFile()&&safe(asset),'Invalid artifact type or file name')
 let destination,args,provider
 if(platform==='macOS'||platform==='CLI'){
  requireValue(platform==='macOS'?/\.(pkg|dmg)$/.test(asset):/\.(zip|tar\.gz|tgz|tar\.xz)$/.test(asset),'Use a signed package or CLI archive')
  requireValue(typeof p.repo==='string'&&p.repo.split('/').length===2&&p.repo.split('/').every(safe),'Check GitHub repository')
  const tag='v'+version
  provider='gh'
  destination='github.com/'+p.repo
  args=['release','create',tag,asset,'--verify-tag','--repo',destination,'--title',tag,'--notes',name+' '+version]
 }else if(platform==='web'){
  requireValue(safe(p.orgId)&&safe(p.projectId)&&p.projectId.startsWith('prj_')&&['preview','production'].includes(p.environment),'Check Vercel team, project and environment')
  requireValue((await fs.lstat(path.join(file,'config.json'))).isFile(),'Expected prebuilt .vercel/output')
  provider='vercel'
  destination={orgId:p.orgId,projectId:p.projectId,environment:p.environment}
  args=['deploy','--prebuilt','--yes',...(p.environment==='production'?['--prod']:[])]
 }else{
  requireValue(platform==='internal'&&typeof p.folder==='string'&&path.isAbsolute(p.folder),'Check internal destination')
  const folder=await fs.realpath(p.folder)
  requireValue((await fs.stat(folder)).isDirectory(),'Expected an existing folder')
  provider='copy'
  destination=path.join(folder,version+'-'+asset)
  args=[]
 }
 const content=await inventory(file)
 requireValue(!entry.sha256||entry.sha256===content.sha256,'Pinned SHA-256 mismatch')
 return {name,platform,version,source:file,provider,destination,args,...content,...(provider==='copy'?{executable:!!(stat.mode&0o100)}:{})}
}
async function execute(plan,folder){
 const roots=[path.join(home,'.local/bin'),path.join(home,'.local/node/bin'),'/opt/homebrew/bin','/usr/local/bin']
 if(plan.provider==='vercel')roots.unshift(path.join(home,'.local/share/testfleet/tools/node_modules/.bin'))
 const env={HOME:home,PATH:[...roots,'/usr/bin','/bin'].join(':'),CI:'1',GH_PROMPT_DISABLED:'1'}
 if(plan.provider==='vercel'){
  env.VERCEL_TELEMETRY_DISABLED='1'
  env.VERCEL_ORG_ID=plan.destination.orgId
  env.VERCEL_PROJECT_ID=plan.destination.projectId
 }
 for(const root of roots){
  const bin=path.join(root,plan.provider)
  try{await fs.access(bin,fs.constants.X_OK)}catch{continue}
  await exec(bin,plan.args,{cwd:folder,env,timeout:900000,maxBuffer:4*1024*1024})
  return
 }
 throw Error('Provider CLI unavailable')
}
async function deliver(plan,verify,run){
 const internal=plan.provider==='copy'
 const folder=await fs.mkdtemp(path.join(internal?path.dirname(plan.destination):os.tmpdir(),'.testfleet-'))
 try{
  const web=plan.provider==='vercel'
  const staged=path.join(folder,web?'.vercel/output':path.basename(plan.source))
  if(web){
   await fs.mkdir(path.join(folder,'.vercel'))
   const {orgId,projectId}=plan.destination
   await fs.writeFile(path.join(folder,'.vercel/project.json'),JSON.stringify({orgId,projectId}))
  }
  await fs.cp(plan.source,staged,{recursive:web,errorOnExist:true,force:false})
  if(plan.platform==='macOS'){
   const [result]=await verify([{...plan,channel:'GitHub',path:staged}])
   requireValue(result.status==='prepared','Staged package failed signature checks')
  }
  requireValue((await inventory(staged)).sha256===plan.sha256,'Staged bytes changed')
  if(internal){
   await fs.chmod(staged,plan.executable?0o555:0o444)
   await fs.link(staged,plan.destination) // Atomic, fails if the version already exists.
  }else await run(plan,folder)
 }finally{await fs.rm(folder,{force:true,recursive:true})}
}

// Test doubles are supplied only by module callers. CLI callers cannot override paths or commands.
export async function publish(name,approval,{config=path.join(home,'.config/testfleet/work.json'),
 tickets=path.join(home,'.local/state/testfleet/publish'),verify=destinations,run=execute}={}){
 const configInfo=await fs.lstat(config)
 requireValue(configInfo.isFile()&&configInfo.uid===process.getuid()&&!(configInfo.mode&0o022),'Use an owner-controlled config file')
 const list=JSON.parse(await fs.readFile(config,'utf8')).destinations?.filter(d=>d.name===name)
 requireValue(list?.length===1,'Expected one named destination')
 const plan=await prepare(list[0])
 if(plan.platform==='macOS'){
  const [status]=await verify([{...list[0],sha256:plan.sha256}])
  requireValue(status.status==='prepared','Signature or Gatekeeper check failed')
 }
 const hash=digest(plan)
 if(approval===undefined){
  const expires=Date.now()+600000
  const token=digest([hash,expires,randomUUID()])
  await fs.mkdir(tickets,{recursive:true,mode:0o700})
  for(const old of await fs.readdir(tickets)){
   if(!/^[a-f0-9]{64}$/.test(old))continue
   const file=path.join(tickets,old)
   try{
    if((await fs.lstat(file)).mtimeMs<Date.now()-600000)await fs.unlink(file)
   }catch(e){if(e.code!=='ENOENT')throw e}
  }
  await fs.writeFile(path.join(tickets,token),JSON.stringify({hash,expires}),{flag:'wx',mode:0o600})
  return {status:'preview',plan,approval:token,expires}
 }
 requireValue(typeof approval==='string'&&/^[a-f0-9]{64}$/.test(approval),'Use the preview approval digest')
 const ticket=path.join(tickets,approval)
 const record=JSON.parse(await fs.readFile(ticket,'utf8'))
 requireValue(record.hash===hash&&Date.now()<record.expires,'Plan changed or expired')
 await fs.unlink(ticket) // Only one concurrent caller can consume the approval.
 await deliver(plan,verify,run)
 return {status:'submitted',plan}
}

if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href){
 const [name,flag,token,...rest]=process.argv.slice(2)
 try{
  requireValue(name&&!rest.length&&(flag===undefined||flag==='--publish'&&token),'Usage: node Remote/publish.mjs NAME [--publish DIGEST]')
  console.log(JSON.stringify(await publish(name,token),null,2))
 }catch(error){
  console.error(error.cmd?'Provider failed. Check the destination before retrying.':error.message)
  process.exitCode=1
 }
}
