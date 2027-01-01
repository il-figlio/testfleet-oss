import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs/promises'
import path from 'node:path'
import os from 'node:os'
import {publish} from './publish.mjs'

async function fixture(t,platform='CLI'){
 const root=await fs.mkdtemp(path.join(os.tmpdir(),'tf-dist-'))
 t.after(()=>fs.rm(root,{recursive:true,force:true}))
 const config=path.join(root,'work.json'),tickets=path.join(root,'tickets')
 const target=path.join(root,'out')
 await fs.mkdir(target)
 const file=path.join(root,platform==='macOS'?'Sample.pkg':'Sample.tar.gz')
 await fs.writeFile(file,'original')
 const entry={platform,name:'Sample',path:file,channel:'stable',version:'1.2.3',publish:{repo:'example/test',folder:target}}
 const save=()=>fs.writeFile(config,JSON.stringify({destinations:[entry]}),{mode:0o600})
 await save()
 const opts={config,tickets,run:async()=>assert.fail('unexpected publish'),verify:async()=>assert.fail('unexpected signature probe')}
 return {root,opts,entry,save,go:token=>publish(entry.name,token,opts)}
}

test('GitHub plan pins archive, tag, repository and single use confirmation',async t=>{
 const {go,opts,entry,save}=await fixture(t)
 const {approval,plan,status}=await go()
 assert.equal(status,'preview')
 assert.deepEqual(plan.args.slice(0,6),['release','create','v1.2.3','Sample.tar.gz','--verify-tag','--repo'])
 assert.equal(plan.destination,'github.com/example/test')
 await assert.rejects(go('yes'))
 await fs.writeFile(entry.path,'modified')
 await assert.rejects(go(approval),/changed/)
 await fs.writeFile(entry.path,'original')
 entry.publish.repo='example/other';await save()
 await assert.rejects(go(approval),/changed/)
 entry.publish.repo='example/test';await save()
 let n=0
 opts.run=async(plan,cwd)=>{
  n++
  await fs.writeFile(entry.path,'later')
  assert.equal(await fs.readFile(path.join(cwd,plan.args[3]),'utf8'),'original')
 }
 assert.equal((await go(approval)).status,'submitted')
 await fs.writeFile(entry.path,'original')
 await assert.rejects(go(approval),/ENOENT/)
 assert.equal(n,1)
})

test('internal publish uses exclusive atomic creation and refuses replacement',async t=>{
 const {go,entry}=await fixture(t,'internal')
 const {approval,plan}=await go()
 assert.deepEqual(await fs.readdir(entry.publish.folder),[])
 await go(approval)
 assert.equal(await fs.readFile(plan.destination,'utf8'),'original')
 await fs.writeFile(entry.path,'replacement')
 await assert.rejects(go((await go()).approval),/EEXIST/)
 assert.deepEqual(await fs.readdir(entry.publish.folder),['1.2.3-Sample.tar.gz'])
 assert.equal(await fs.readFile(plan.destination,'utf8'),'original')
})

test('prebuilt output rejects links, binds team and target, and stages only reviewed content',async t=>{
 const {go,opts,entry,save,root}=await fixture(t,'web')
 entry.path=path.join(root,'output')
 await fs.mkdir(entry.path)
 entry.publish={orgId:'team_example',projectId:'prj_example',environment:'preview'}
 await save()
 await fs.writeFile(path.join(entry.path,'config.json'),'{"version":3}')
 const link=path.join(entry.path,'bad')
 await fs.symlink(opts.config,link)
 await assert.rejects(go(),/symlinks/)
 await fs.unlink(link)
 const {approval}=await go()
 entry.publish.environment='production';await save()
 await assert.rejects(go(approval),/changed/)
 const fresh=await go()
 await fs.writeFile(path.join(entry.path,'index.html'),'changed')
 await assert.rejects(go(fresh.approval),/changed/)
 let n=0
 opts.run=async(plan,cwd)=>{
  n++
  assert.deepEqual(plan.args,['deploy','--prebuilt','--yes','--prod'])
  assert.deepEqual(await fs.readdir(cwd),['.vercel'])
  assert.deepEqual(JSON.parse(await fs.readFile(path.join(cwd,'.vercel/project.json'))),{orgId:'team_example',projectId:'prj_example'})
 }
 await go((await go()).approval)
 assert.equal(n,1)
})

test('macOS requires approval, successful checks on both copies and final digest comparison',async t=>{
 const {go,opts,entry}=await fixture(t,'macOS')
 opts.verify=async()=>[{status:'blocked'}]
 await assert.rejects(go(),/Signature/)
 opts.verify=async([value])=>{
  if(value.path!==entry.path)await fs.writeFile(value.path,'modified in staging')
  return [{status:'prepared'}]
 }
 await assert.rejects(go((await go()).approval),/Staged bytes/)
 let called=false
 opts.verify=async()=>[{status:'prepared'}]
 opts.run=async plan=>{called=true;assert.equal(plan.provider,'gh')}
 await go((await go()).approval)
 assert.ok(called)
})

test('expired approvals, unsafe configuration and digest mismatches fail closed',async t=>{
 const {go,opts,entry,save}=await fixture(t)
 const {approval}=await go()
 const file=path.join(opts.tickets,approval)
 const data=JSON.parse(await fs.readFile(file))
 await fs.writeFile(file,JSON.stringify({...data,expires:0}))
 await assert.rejects(go(approval),/expired/)
 entry.sha256='0'.repeat(64);await save()
 await assert.rejects(go(),/mismatch/)
 await fs.chmod(opts.config,0o666)
 await assert.rejects(go(),/owner-controlled/)
})
