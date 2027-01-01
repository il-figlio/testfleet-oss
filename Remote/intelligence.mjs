// Read-only Git analysis and opt-in archive evidence. No network, checkout, or upload.
import {execFile} from 'node:child_process'
import {promisify} from 'node:util'
import {createHash,randomUUID} from 'node:crypto'
import {createReadStream,promises as fs} from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {pathToFileURL} from 'node:url'

const exec=promisify(execFile)
const store=path.join(os.homedir(),'.local/state/testfleet/evidence')
const limits={timeout:20000,maxBuffer:8*1024*1024}
const validRef=/^[a-zA-Z0-9_][a-zA-Z0-9_./~^-]{0,199}$/
const parts=s=>s.split('\0').slice(0,-1)
function git(repo,...args){
 if(typeof repo!=='string'||!repo)throw Error('No linked project')
 return exec('/usr/bin/git',['--no-optional-locks','-c','core.fsmonitor=false','-c','core.hooksPath=/dev/null',...args],{...limits,cwd:repo,env:{...process.env,GIT_TERMINAL_PROMPT:'0',GIT_NO_LAZY_FETCH:'1'}})
  .then(r=>r.stdout,()=>{throw Error('Git comparison unavailable. Check local refs and project size.')})
}
async function resolve(repo,ref){
 if(typeof ref!=='string'||!validRef.test(ref)||ref.includes('..'))throw Error('Invalid Git ref')
 return (await git(repo,'rev-parse','--verify','--end-of-options',ref+'^{commit}')).trim()
}
function draft(commits){
 const lines=commits.map(c=>c.subject)
  .filter(s=>! /^(?:merge |bump (?:build|version)|(?:ci|build|test|docs|chore)(?:\(.*?\))?:)/i.test(s))
  .map(s=>s.replace(/^(?:feat|fix|perf|refactor)(?:\(.*?\))?!?:\s*/i,'').trim()).filter(Boolean)
 return [...new Set(lines)].slice(0,12).map(s=>'• '+s).join('\n')
}
export async function compare({repo,base='HEAD^',head='HEAD',upstream}){

 if(!upstream){
  const branch=(await git(repo,'rev-parse','--abbrev-ref','HEAD')).trim()
  upstream=(await git(repo,'for-each-ref','--format=%(upstream:short)','refs/heads/'+branch)).trim()||'origin/main'
 }
 if(base===null)base=upstream
 const [a,b,checkout]=await Promise.all([base,head,'HEAD'].map(r=>resolve(repo,r)))
 const [counts,log,diff,status,remote]=await Promise.all([
  git(repo,'rev-list','--left-right','--count',a+'...'+b),
  git(repo,'log','--no-show-signature','-z','-n','100','--format=%H%x00%s',a+'..'+b,'--'),
  git(repo,'diff','--no-ext-diff','--no-textconv','--no-renames','--name-status','-z',a,b,'--'),
  git(repo,'status','--porcelain=v1','--no-renames','-z','--untracked-files=normal'),
  resolve(repo,upstream).catch(()=>null)
 ])
 const [behind,ahead]=counts.trim().split(/\s+/).map(Number)
 const rows=parts(log),changes=parts(diff),pending=parts(status)
 const commits=[],files=[]
 for(let i=0;i<rows.length;i+=2)commits.push({sha:rows[i],subject:rows[i+1].slice(0,240)})
 for(let i=0;i<Math.min(changes.length,600);i+=2)files.push({status:changes[i],path:changes[i+1]})
 const blockers=[]
 if(pending.length)blockers.push('Local edits excluded from releases')
 if(checkout!==b)blockers.push('Checkout differs from candidate')
 if(!remote)blockers.push('No cached upstream')
 else if(remote!==b)blockers.push('Candidate differs from cached upstream')
 if(behind)blockers.push('Candidate is missing base commits')
 return {base:a,head:b,checkout,upstream,remote,ahead,behind,commits,commitCount:ahead,files,fileCount:changes.length/2,
  dirty:pending.length,local:pending.slice(0,100).map(s=>s.slice(3)),notes:draft(commits),blockers,ready:!blockers.length}
}

function identity(s){
 if(typeof s!=='string'||!/^[a-zA-Z0-9][a-zA-Z0-9.-]{0,199}$/.test(s))throw Error('Invalid app identity')
 return s
}
async function fileInside(root,rel){
 if(typeof rel!=='string'||!rel||path.isAbsolute(rel)||rel.split('/').some(s=>!s||s==='.'||s==='..'))throw Error('Invalid artifact path')
 const file=path.join(root,rel)
 if(await fs.realpath(file)!==file||/\.p8$/i.test(file)||!(await fs.lstat(file)).isFile())throw Error('Expected a regular artifact file')
 return file
}
async function digest(file){
 const hash=createHash('sha256')
 for await(const chunk of createReadStream(file))hash.update(chunk)
 return hash.digest('hex')
}
async function metadata(root){
 const file=await fileInside(root,'Info.plist')
 const {stdout}=await exec('/usr/bin/plutil',['-convert','json','-o','-',file],limits)
 return JSON.parse(stdout)
}
async function application(archive){
 const root=await fs.realpath(archive)
 if(root.endsWith('.app'))return root
 if(!root.endsWith('.xcarchive'))throw Error('Expected .app or .xcarchive')
 const file=await fileInside(root,'Info.plist')
 const rel=(await exec('/usr/bin/plutil',['-extract','ApplicationProperties.ApplicationPath','raw','-o','-',file],limits)).stdout.trim()
 if(!/^Applications\/[^/]+\.app$/.test(rel))throw Error('Invalid application in archive')
 const app=path.join(root,'Products',rel)
 if(await fs.realpath(app)!==app)throw Error('Invalid archive target')
 return app
}

// Check exact payload bytes, never execute the inspected app. A feature's name is
// only a label for its resource hash; runtime behaviour needs a separate lab test.
export async function checkArtifact({repo='.',archive=process.env.TESTFLEET_ARCHIVE_PATH,bundle,version,
 build=process.env.TESTFLEET_BUILD_NUMBER,head='HEAD',features=[],sourceKey,executableSHA256}){
 if(!archive||!version||!build||!/^\d+$/.test(build))throw Error('Archive, version and numeric build required')
 identity(bundle)
 if(!Array.isArray(features))throw Error('Expected a feature list')
 const sha=await resolve(repo,head)
 const app=await application(archive)
 const contents=path.join(app,'Contents')
 const mac=await fs.stat(path.join(contents,'Info.plist')).then(()=>true,()=>false)
 const info=await metadata(mac?contents:app)
 const exe=await fileInside(app,mac?'Contents/MacOS/'+info.CFBundleExecutable:info.CFBundleExecutable)
 const binarySHA256=await digest(exe)
 const checks=[
  {name:'Bundle',ok:info.CFBundleIdentifier===bundle},
  {name:'Version',ok:info.CFBundleShortVersionString===String(version)},
  {name:'Build',ok:info.CFBundleVersion===String(build)},
  {name:'Executable',ok:(await fs.stat(exe)).size>0&&(!executableSHA256||binarySHA256===executableSHA256)}
 ]
 if(sourceKey)checks.push({name:'Embedded commit',ok:info[sourceKey]===sha})
 for(const feature of features){
  if(typeof feature?.name!=='string'||!feature.name.trim()||!/^[a-f0-9]{64}$/.test(feature.sha256))throw Error('Name and SHA-256 required for each feature')
  const hash=await digest(await fileInside(app,feature.path))
  checks.push({name:feature.name,ok:hash===feature.sha256,path:feature.path,sha256:hash,expected:feature.sha256})
 }
 return {bundle,version:String(version),build:String(build),head:sha,source:sourceKey?'embedded':'declared',
  artifact:{name:path.basename(app),binarySHA256,bytes:(await fs.stat(exe)).size,xcode:info.DTXcodeBuild||null,sdk:info.DTSDKName||null},
  checks,ok:checks.every(c=>c.ok)}
}

export async function listRecords({bundle,dir=store}){
 const root=path.join(dir,identity(bundle))
 const files=await fs.readdir(root).catch(e=>{if(e.code==='ENOENT')return [];throw e})
 const records=[]
 for(const name of files.filter(n=>/^[0-9a-f-]{36}\.json$/.test(n))){
  const data=JSON.parse(await fs.readFile(path.join(root,name),'utf8'))
  if(data.bundle===bundle)records.push(data)
 }
 return records.sort((a,b)=>b.at-a.at)
}
export async function record({dir=store,repo='.',base,...plan}){
 const evidence=await checkArtifact({repo,...plan})
 if(!evidence.ok)throw Error('Failed checks: '+evidence.checks.filter(c=>!c.ok).map(c=>c.name).join(', '))
 const diff=base?await compare({repo,base,head:evidence.head}):null
 const entry={...evidence,id:randomUUID(),at:Date.now(),machine:os.hostname().split('.')[0],
  base:diff?.base||null,notes:diff?.notes||''}
 const root=path.join(dir,evidence.bundle)
 await fs.mkdir(root,{recursive:true,mode:0o700})
 const temp=path.join(root,entry.id+'.tmp')
 await fs.writeFile(temp,JSON.stringify(entry),{flag:'wx',mode:0o600})
 await fs.rename(temp,path.join(root,entry.id+'.json'))
 return entry
}
export async function compareBuilds({repo,bundle,base,head,version,dir=store}){
 const records=await listRecords({bundle,dir})
 function pick(n){
  const matches=records.filter(r=>r.mode!=='dry-run'&&r.build===String(n)&&(!version||r.version===String(version)))
  if(!matches.length)throw Error('No archive evidence for this build')
  if(new Set(matches.map(r=>r.version+':'+r.head+':'+r.artifact.binarySHA256)).size>1)throw Error('Ambiguous archive evidence. Compare exact commits instead.')
  return matches[0]
 }
 const from=pick(base),to=pick(head)
 return {...await compare({repo,base:from.head,head:to.head}),from,to}
}

if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href){
 try{
  const [cmd,arg,head]=process.argv.slice(2)
  let result
  if(cmd==='compare')result=await compare({repo:'.',base:arg,head})
  else if(cmd==='list')result=await listRecords({bundle:arg})
  else if(['check','record','builds'].includes(cmd)&&arg&&!/\.p8$/i.test(arg)){
   const plan=JSON.parse(await fs.readFile(arg,'utf8'))
   result=await ({check:checkArtifact,record,builds:compareBuilds})[cmd](plan)
  }else throw Error('Usage: compare [base] [head] | list bundle | check|record|builds plan.json')
  console.log(JSON.stringify(result))
  if(result.ok===false)process.exitCode=1
 }catch(e){
  console.error(e.code?'TestFleet could not read the requested project or artifact.':e.message)
  process.exitCode=1
 }
}
