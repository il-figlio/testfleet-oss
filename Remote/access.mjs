import fs from 'node:fs'
import path from 'node:path'
import os from 'node:os'
import {fileURLToPath} from 'node:url'
import {randomUUID} from 'node:crypto'
import {isDeepStrictEqual as same} from 'node:util'

// Only the Mac can modify this list. The web service can select an Apple ID,
// never supply the repository, branch or tester group to run against.
const read=p=>{try{return JSON.parse(fs.readFileSync(p,'utf8'))}catch{return null}}
function entry(repo,profile){
 if(typeof repo!=='string'||!path.isAbsolute(repo))return
 const r=profile||read(path.join(repo,'release.json'))
 if(!r||!r.asc?.issuerId||typeof r.asc.appId!=='string'||!/^\d+$/.test(r.asc.appId))return
 if(![r.name,r.branch,r.asc.betaGroup].every(x=>typeof x==='string'&&x.trim()))return
 if(!['.',repo].includes(r.repoPath))return
 if(r.internalTestingOnly!=null&&typeof r.internalTestingOnly!=='boolean')return
 return {id:r.asc.appId,name:r.name,repo,group:r.asc.betaGroup,branch:r.branch,issuer:r.asc.issuerId,
  ...(r.internalTestingOnly?{internalTestingOnly:true}:{})}
}
// Match the CLI's two sources. A checkout manifest wins over the local profile,
// even if it is unreadable. Never approve a different app at the same path.
function registrations(store,home){
 const paths=new Set(),result=[]
 function expand(value){
  if(typeof value!=='string')return
  if(value.startsWith('~/'))value=path.join(home,value.slice(2))
  return path.isAbsolute(value)?path.normalize(value):undefined
 }
 for(const value of Array.isArray(store?.repos)?store.repos:[]){
  const repo=expand(value)
  if(!repo||paths.has(repo))continue
  paths.add(repo)
  const item=entry(repo)
  if(item)result.push(item)
 }
 const profiles=Array.isArray(store?.inlineApps)?store.inlineApps:[]
 for(const profile of profiles){
  const repo=expand(profile?.repoPath)
  if(!repo||paths.has(repo))continue
  paths.add(repo)
  if(!fs.existsSync(repo)||fs.existsSync(path.join(repo,'release.json')))continue
  if(profiles.filter(p=>expand(p?.repoPath)===repo).length!==1)continue
  const item=entry(repo,{...profile,repoPath:repo})
  if(item)result.push(item)
 }
 return result
}
function candidates(config,home){
 const folder=path.join(home,'.config/testfleet')
 const file=path.join(folder,'release-access.json')
 const approved=fs.existsSync(file)?read(file):[]
 const valid=Array.isArray(approved)&&approved.every(g=>g&&['id','repo','branch','group','name','issuer'].every(k=>typeof g[k]==='string'))
 const primary=!config?.inventoryOnly&&entry(config?.repo)
 const empty={file,valid,primary:null,grants:valid?approved:[],choices:[]}
 if(!primary||config.appId!==primary.id||config.name!==primary.name)return empty
 const registered=read(path.join(folder,'apps.json'))
 const choices=registrations(registered,home).filter(item=>
  item.issuer===primary.issuer&&item.id!==primary.id&&item.repo!==primary.repo)
 return {...empty,primary,choices}
}
export function releaseTargets(config,home=os.homedir()){
 const out=new Map(),{primary,grants,choices}=candidates(config,home)
 if(!primary)return out
 out.set(primary.id,primary)
 for(const item of choices){
  if(grants.filter(g=>g.id===item.id).length!==1||!grants.some(g=>same(g,item)))continue
  out.set(item.id,item)
 }
 return out
}
export function releaseAccess(home=os.homedir(),change){
 const config=read(path.join(home,'.config/testfleet/remote.json'))
 const {file,valid,primary,choices,grants}=candidates(config,home)
 if(!valid||!primary)throw Error('Check the workspace project and saved release approvals.')
 const rows=[
  ...choices.map(c=>({...c,enabled:grants.some(g=>same(g,c)),stale:false})),
  ...grants.filter(g=>!choices.some(c=>same(c,g))).map(g=>({...g,enabled:true,stale:true}))
 ]
 if(!change)return {primary:primary.name,rows}
 if(!rows.some(row=>same(change,row)))throw Error('Refresh this project before changing release access.')
 const {enabled,stale,...item}=change
 const next=grants.filter(g=>!same(g,item))
 if(!enabled){
  if(stale||next.some(g=>g.id===item.id))throw Error('Revoke the existing approval for this app first.')
  next.push(item)
 }
 const temp=file+'.'+randomUUID()
 fs.writeFileSync(temp,JSON.stringify(next),{flag:'wx',mode:0o600})
 fs.renameSync(temp,file)
 return releaseAccess(home)
}
if(process.argv[1]===fileURLToPath(import.meta.url)){
 try{
  const input=fs.readFileSync(0,'utf8').trim()
  console.log(JSON.stringify(releaseAccess(os.homedir(),input?JSON.parse(input):null)))
 }catch(e){console.error(e.message||'Unable to check release approvals.');process.exitCode=1}
}
