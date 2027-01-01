import fs from 'node:fs'
import path from 'node:path'
import os from 'node:os'
import {randomUUID} from 'node:crypto'
import {execFile} from 'node:child_process'
import {isDeepStrictEqual,promisify} from 'node:util'

const exec=promisify(execFile)
const full=x=>typeof x==='string'&&/^(?:[0-9a-f]{40}|[0-9a-f]{64})$/i.test(x)
const number=x=>typeof x==='string'&&/^\d{1,12}(?:\.\d{1,12}){0,2}$/.test(x)
export class StoreSourceError extends Error {
 constructor(message,code='source'){super(message);this.name='StoreSourceError';this.code=code}
}
function check(ok,message,code){
 if(!ok)throw new StoreSourceError(message,code)
}
function project(targets,id,bundle){
 const map=typeof targets==='function'?targets():targets,t=map?.get?.(id)
 check(t&&t.id===id&&typeof t.repo==='string'&&path.isAbsolute(t.repo),'Link the project on the workspace Mac.','untrusted-target')
 check(bundle&&(!t.bundle||t.bundle===bundle),'The bundle does not match the approved project.','bundle-mismatch')
 return t.repo
}
function identity(id,bundle,b){
 check(b?.platform==='IOS'&&number(b.version)&&number(b.number)&&typeof b.appleID==='string'&&b.appleID,
  'Choose a specific iOS upload.','invalid-build')
 return {appId:id,bundle,platform:'IOS',version:b.version,number:b.number,appleID:b.appleID}
}
function readLedger(file){
 if(!fs.existsSync(file))return []
 try{
  const data=JSON.parse(fs.readFileSync(file,'utf8'))
  if(Array.isArray(data)&&data.every(x=>x&&x.appId&&x.bundle&&x.appleID&&full(x.commit)))return data
 }catch{}
 throw new StoreSourceError('Check the saved release links on the workspace Mac.','corrupt-store')
}
function save(file,list){
 const tmp=file+'.'+randomUUID()
 try{
  fs.writeFileSync(tmp,JSON.stringify(list),{mode:0o600,flag:'wx'})
  fs.renameSync(tmp,file)
 }finally{fs.rmSync(tmp,{force:true})}
}
function runs(work){
 const root=work.runRoot||path.join(os.homedir(),'.local/state/testfleet/runs')
 if(!fs.existsSync(root))return []
 return fs.readdirSync(root,{withFileTypes:true}).flatMap(d=>{
  if(!d.isDirectory())return []
  const file=path.join(root,d.name,'run.json')
  try{
   if(!fs.lstatSync(file).isFile())return []
   return [JSON.parse(fs.readFileSync(file,'utf8'))]
  }catch{return []}
 })
}
function shipped(work,repo,key){
 const matches=runs(work).filter(r=>r&&r.repoPath===repo&&r.status==='succeeded'&&['ship','resume'].includes(r.mode)&&
  !r.isPlanning&&String(r.version)===key.version&&String(r.buildNumber)===key.number&&
  (!r.appId||r.appId===key.appId)&&(!r.bundle||r.bundle===key.bundle)&&(!r.appleID||r.appleID===key.appleID))
 const commits=new Set()
 for(const r of matches){
  // Real RunRecord stores a short queue hash and a full archive hash.
  // Do not resolve a short hash against today's HEAD or a new branch tip.
  const value=r.archivedCommit||r.commit
  if(!full(value))continue
  const commit=value.toLowerCase()
  check((r.archivedBuild==null||String(r.archivedBuild)===key.number)&&[r.commit,r.testedCommit].filter(Boolean)
   .every(x=>typeof x==='string'&&x.length>=7&&commit.startsWith(x.toLowerCase())),
   'Shipping and archive records disagree.','conflict')
  commits.add(commit)
 }
 check(commits.size<=1,'Conflicting shipping records for this upload.','conflict')
 return [...commits][0]||null
}
async function git(repo,...args){
 return (await exec('/usr/bin/git',['-c','core.hooksPath=/dev/null','-c','core.fsmonitor=false',
  '-c','tag.gpgSign=false','--no-replace-objects',...args],
  {cwd:repo,timeout:15000,maxBuffer:200000,env:{...process.env,GIT_TERMINAL_PROMPT:'0',GIT_NO_LAZY_FETCH:'1'}})).stdout.trim()
}
async function resolve(repo,sha){
 check(full(sha),'Enter the full Git commit SHA.','invalid-commit')
 const commit=await git(repo,'rev-parse','--verify',sha+'^{commit}').catch(()=>null)
 check(commit===sha.toLowerCase(),'That exact commit is unavailable in the linked project.','missing-commit')
 return commit
}
function reference(key,action){
 return action==='tag'?'testfleet/production/'+key.version+'+'+key.number:'hotfix/'+key.version+'-'+key.number
}
async function readRef(repo,key,action,commit,saved){
 const name=reference(key,action),ref=(action==='tag'?'refs/tags/':'refs/heads/')+name
 let exists=true
 try{await git(repo,'show-ref','--verify','--quiet',ref)}
 catch(e){if(e.code!==1)throw e;exists=false}
 check(!saved||exists&&saved===name,'A previously saved Git reference changed.','conflict')
 if(!exists)return null
 const tip=await git(repo,'rev-parse','--verify',ref+'^{commit}')
 // An existing hotfix may have progressed since TestFleet created it.
 const child=action==='hotfix'&&saved&&await git(repo,'merge-base','--is-ancestor',commit,tip).then(()=>true,()=>false)
 check(tip===commit||child,'An existing Git reference points to a different release.','conflict')
 return name
}
async function githubTracking(repo,commit){
 // Only expose an ordinary GitHub slug. Never return raw remote URLs or
 // query private remotes while displaying a release.
 const url=await git(repo,'config','--get','remote.origin.url').catch(()=>'')
 const match=/^(?:https:\/\/github\.com\/|git@github\.com:|ssh:\/\/git@github\.com\/)([\w-]+\/[\w.-]+?)(?:\.git)?$/.exec(url)
 if(!match||match[1].split('/').some(x=>x==='.'||x==='..'))return null
 const tracked=await git(repo,'for-each-ref','--count=1','--format=%(refname)','--contains='+commit,'refs/remotes/origin/').catch(()=>null)
 return {repo:match[1],tracked:tracked===null?null:!!tracked}
}
async function info({work,targets,id,bundle,build}){
 const key=identity(id,bundle,build),repo=project(targets,id,bundle)
 const file=work.file('store-sources.json'),rows=readLedger(file)
 const saved=rows.filter(x=>x.appId===id&&x.appleID===key.appleID)
 const old=saved[0]
 check(!old||saved.length===1&&Object.keys(key).every(k=>key[k]===old[k]),'The saved source belongs to another build.','conflict')
 const proven=shipped(work,repo,key)
 check(!old||!proven||old.commit===proven,'Saved source conflicts with shipping evidence.','conflict')
 const value=proven||old?.commit
 const commit=value?await resolve(repo,value):null
 const [tag,hotfix,github]=commit?await Promise.all([readRef(repo,key,'tag',commit,old?.tag),
  readRef(repo,key,'hotfix',commit,old?.hotfix),githubTracking(repo,commit)]):[null,null,null]
 const source={available:true,commit,verified:!!proven,linked:!!old,tag,hotfix,tagged:!!tag,branched:!!hotfix,github}
 return {key,repo,file,old,source}
}
export async function productionSource(options){
 return (await info(options)).source
}
export async function planSource(options){
 const {action,commit:value}=options
 check(['link','tag','hotfix'].includes(action),'Unknown source action.','action')
 const {key,repo,file,old,source}=await info(options)
 let commit,ref=null
 if(action==='link'){
  check(!source.commit,'This upload already has a source commit.','conflict')
  commit=await resolve(repo,value)
 }else{
  check(value==null&&source.commit&&(source.verified||source.linked),'Review the production commit first.','unverified')
  check(!source[action],'This release already has that Git reference.','already-exists')
  commit=source.commit
  ref=reference(key,action)
 }
 return {key,repo,file,old,source,summary:{commit,ref,action,verified:source.verified}}
}
export async function applySource(plan,{work,targets,confirmed}={}){
 check(confirmed===true,'Confirm the selected commit first.','confirmation-required')
 const {appId:id,bundle}=plan.key,{action,commit,ref}=plan.summary
 const fresh=await planSource({work,targets,id,bundle,build:plan.key,action,commit:action==='link'?commit:undefined})
 check(isDeepStrictEqual(fresh,plan),'The Git source changed. Review again.','stale-plan')
 const {repo,key,file,old}=fresh
 if(action==='tag')await git(repo,'tag','-a',ref,commit,'-m','TestFleet production '+key.version+' ('+key.number+')\nCommit '+commit)
 if(action==='hotfix')await git(repo,'branch','--no-track',ref,commit)
 const rows=readLedger(file),previous=rows.find(x=>x.appId===id&&x.appleID===key.appleID)
 check(isDeepStrictEqual(old,previous),'The source record changed. Refresh and verify the local references.','stale-plan')
 const entry={...old,...key,commit,verified:plan.source.verified,savedAt:Date.now()}
 if(ref)entry[action]=ref
 save(file,[entry,...rows.filter(x=>x!==previous)])
 return productionSource({work,targets,id,bundle,build:key})
}
