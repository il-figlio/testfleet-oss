import {test} from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {execFileSync} from 'node:child_process'
import {productionSource,planSource,applySource,StoreSourceError} from './store-source.mjs'

const id='42',bundle='com.example.app',build={platform:'IOS',version:'0.8.0',number:'17',appleID:'asc-17'}
function fixture(t){
 const root=fs.mkdtempSync(path.join(os.tmpdir(),'testfleet-source-'))
 t.after(()=>fs.rmSync(root,{recursive:true,force:true}))
 const repo=path.join(root,'repo'),runRoot=path.join(root,'runs')
 const git=(...args)=>execFileSync('/usr/bin/git',['-C',repo,'-c','core.hooksPath=/dev/null',
  '-c','commit.gpgsign=false',...args],{encoding:'utf8'}).trim()
 fs.mkdirSync(repo);fs.mkdirSync(runRoot)
 git('init','-q','-b','main')
 git('config','user.name','Test')
 git('config','user.email','test@example.invalid')
 git('commit','--allow-empty','-m','ship')
 const sha=git('rev-parse','HEAD')
 git('commit','--allow-empty','-m','next beta')
 const head=git('rev-parse','HEAD')
 const targets=new Map([[id,{id,repo,bundle}]]),work={runRoot,file:n=>path.join(root,n)}
 const opts={work,targets,id,bundle,build}
 function run(fields={}){
  const dir=fs.mkdtempSync(path.join(runRoot,'run-'))
  fs.writeFileSync(path.join(dir,'run.json'),JSON.stringify({id:path.basename(dir),appName:'Example',
   repoPath:repo,mode:'ship',status:'succeeded',buildNumber:17,version:'0.8.0',commit:sha.slice(0,7),
   archivedCommit:sha,archivedBuild:17,testedCommit:sha.slice(0,7),...fields}))
 }
 return {root,repo,sha,head,git,opts,run,read:()=>productionSource(opts),
  plan:(action,commit)=>planSource({...opts,action,commit}),apply:p=>applySource(p,{work,targets,confirmed:true})}
}
test('matches the short queue hash to the full archived commit, distinct from HEAD',async t=>{
 const f=fixture(t)
 f.run()
 const s=await f.read()
 assert.equal(s.commit,f.sha);assert.equal(s.verified,true);assert.notEqual(s.commit,f.head)
 assert.ok(!JSON.stringify(s).includes(f.repo))
 await assert.rejects(f.plan('link',f.head),StoreSourceError)
 await assert.rejects(f.plan('tag',f.head),StoreSourceError)
})
test('dry runs, failures, untrusted projects and a wrong upload ID never establish provenance',async t=>{
 const f=fixture(t)
 for(const entry of [{mode:'dry-run'},{status:'failed'},{repoPath:'/different'},{appleID:'other'},{bundle:'wrong'},
  {isPlanning:true},{appId:'123'},{archivedCommit:null}])f.run(entry)
 assert.equal((await f.read()).verified,false)
 await assert.rejects(f.plan('tag'),StoreSourceError)
 await assert.rejects(productionSource({...f.opts,targets:new Map()}),StoreSourceError)
 f.run();f.run({commit:f.head,archivedCommit:f.head,testedCommit:null})
 await assert.rejects(f.read(),/Conflicting/)
})
test('same-run archive and test mismatches block any commit association',async t=>{
 const f=fixture(t);f.run({testedCommit:f.head})
 await assert.rejects(f.read(),/disagree/)
 const g=fixture(t);g.run({archivedBuild:18})
 await assert.rejects(g.read(),/disagree/)
})
test('manual source links are scoped to one Apple upload and stay unverified',async t=>{
 const f=fixture(t)
 for(const bad of [f.sha.slice(0,7),'0'.repeat(41),'v0.8.0','main'])await assert.rejects(f.plan('link',bad),StoreSourceError)
 const link=await f.plan('link',f.sha)
 await assert.rejects(applySource(link,f.opts),/Confirm/)
 const result=await f.apply(link)
 assert.equal(result.verified,false);assert.equal(result.linked,true)
 await assert.rejects(f.apply(link),StoreSourceError)
 const other=await productionSource({...f.opts,build:{...build,appleID:'asc-18'}})
 assert.equal(other.commit,null)
 await assert.rejects(productionSource({...f.opts,build:{...build,version:'0.9'}}),/another build/)
 await assert.rejects(f.plan('hotfix',f.head),StoreSourceError)
})
test('corrupt state remains untouched and newly discovered evidence invalidates a pending link',async t=>{
 const f=fixture(t),plan=await f.plan('link',f.sha),file=f.opts.work.file('store-sources.json')
 fs.writeFileSync(file,'[{"changed":true}]')
 await assert.rejects(f.apply(plan),StoreSourceError)
 assert.equal(fs.readFileSync(file,'utf8'),'[{"changed":true}]')
 fs.writeFileSync(file,'[]')
 f.run()
 await assert.rejects(f.apply(plan),StoreSourceError)
})
test('local tag and branch preserve each other and never move the working tree',async t=>{
 const f=fixture(t);f.run()
 const tag=await f.plan('tag'),hotfix=await f.plan('hotfix')
 assert.equal((await f.apply(tag)).tagged,true)
 await assert.rejects(f.apply(hotfix),StoreSourceError)
 const s=await f.apply(await f.plan('hotfix'))
 assert.equal(s.branched,true);assert.equal(s.tagged,true);assert.equal(s.verified,true)
 assert.equal(f.git('rev-parse',s.tag+'^{commit}'),f.sha)
 assert.equal(f.git('rev-parse',s.hotfix),f.sha)
 assert.equal(f.git('rev-parse','HEAD'),f.head)
 assert.equal(f.git('branch','--show-current'),'main')
 f.git('tag','-d',s.tag)
 await assert.rejects(f.read(),/changed/)
})
test('tracking information uses cached remote branches and never leaks a remote credential',async t=>{
 const f=fixture(t);f.run()
 f.git('remote','add','origin','https://example:placeholder@github.com/acme/demo.git')
 assert.equal((await f.read()).github,null)
 f.git('remote','set-url','origin','git@github.com:acme/demo.git')
 assert.deepEqual((await f.read()).github,{repo:'acme/demo',tracked:false})
 f.git('update-ref','refs/remotes/origin/main',f.head)
 assert.deepEqual((await f.read()).github,{repo:'acme/demo',tracked:true})
})
