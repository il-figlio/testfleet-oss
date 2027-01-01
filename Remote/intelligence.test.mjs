import test from 'node:test'
import assert from 'node:assert/strict'
import {execFileSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {checkArtifact,compare,compareBuilds,listRecords,record} from './intelligence.mjs'

function project(t){
 const root=fs.mkdtempSync(path.join(os.tmpdir(),'testfleet-evidence-'))
 t.after(()=>fs.rmSync(root,{recursive:true,force:true}))
 const repo=path.join(root,'repo'),dir=path.join(root,'records')
 fs.mkdirSync(repo)
 const git=(...args)=>execFileSync('/usr/bin/git',['-C',repo,'-c','user.name=Test','-c','user.email=test@example.invalid','-c','commit.gpgsign=false',...args],{encoding:'utf8'}).trim()
 git('init','-q','-b','main')
 fs.writeFileSync(path.join(repo,'one'),'1')
 git('add','.')
 git('commit','-qm','first')
 const base=git('rev-parse','HEAD')
 git('update-ref','refs/remotes/origin/main',base)
 fs.writeFileSync(path.join(repo,'second file'),'2')
 git('add','.')
 git('commit','-qm','feat(game): Add lights')
 const head=git('rev-parse','HEAD')
 return {repo,base,head,git,dir,root}
}
test('diff reports local changes separately, tracks cached upstream and rejects option injection',async t=>{
 const {repo,git,base,head}=project(t)
 const diff=await compare({repo,base:'origin/main'})
 assert.equal(diff.base,base)
 assert.equal(diff.head,head)
 assert.equal(diff.ready,false)
 assert.equal(diff.notes,'• Add lights')
 assert.equal(diff.commitCount,1)
 assert.equal(diff.ahead,1)
 assert.equal(diff.behind,0)
 assert.deepEqual(diff.files,[{status:'A',path:'second file'}])
 git('update-ref','refs/remotes/origin/main',head)
 assert.equal((await compare({repo})).ready,true)
 fs.writeFileSync(path.join(repo,'second file'),'pending')
 const local=await compare({repo,base:'origin/main'})
 assert.deepEqual(local.local,['second file'])
 assert.equal(local.ready,false)
 assert.equal(local.fileCount,0)
 assert.equal((await compare({repo,base:head,head:base})).behind,1)
 await assert.rejects(compare({repo,base:'--all'}),/Invalid Git ref/)
 await assert.rejects(compare({repo,head:'HEAD:foo'}),/Invalid Git ref/)
})

function archive(t){
 const {root,repo,base,head,dir}=project(t)
 const archive=path.join(root,'Game.xcarchive')
 const app=path.join(archive,'Products/Applications/Game.app')
 fs.mkdirSync(app,{recursive:true})
 const bundle='org.example.game',version='1.0'
 const plist=(dir,object)=>fs.writeFileSync(path.join(dir,'Info.plist'),JSON.stringify(object))
 plist(archive,{ApplicationProperties:{ApplicationPath:'Applications/Game.app'}})
 const write=(sha,build)=>plist(app,{CFBundleExecutable:'Game',CFBundleIdentifier:bundle,CFBundleVersion:String(build),CFBundleShortVersionString:version,Commit:sha})
 write(head,4)
 fs.writeFileSync(path.join(app,'Game'),'binary')
 fs.writeFileSync(path.join(app,'lights'),'on')
 const features=[{name:'Lighting',path:'lights',sha256:createHash('sha256').update('on').digest('hex')}]
 return {app,base,head,write,plan:{repo,archive,bundle,version,build:'4',dir,features,sourceKey:'Commit'}}
}

test('record preserves multiple builds with embedded commit and exact asset checks, never overwrites',async t=>{
 const {app,base,head,write,plan}=archive(t)
 const current=await record({...plan,base})
 assert.equal(current.source,'embedded')
 assert.equal(current.head,head)
 assert.equal(current.notes,'• Add lights')
 assert.equal(current.artifact.bytes,6)
 assert.equal(current.checks.at(-1).ok,true)
 assert.equal(fs.statSync(path.join(plan.dir,plan.bundle,current.id+'.json')).mode&0o777,0o600)
 write(base,2)
 await record({...plan,head:base,build:'2'})
 const args={...plan,base:2,head:4}
 assert.equal((await compareBuilds(args)).head,head)
 assert.equal((await listRecords(plan)).length,2)
 await assert.rejects(compareBuilds({...args,base:3}),/No archive evidence/)
 fs.writeFileSync(path.join(app,'Game'),'rebuilt')
 await record({...plan,head:base,build:'2'})
 await assert.rejects(compareBuilds(args),/Ambiguous/)
})

test('identity, stale commit, changed resource and path escapes fail closed',async t=>{
 const {app,plan,base}=archive(t)
 await assert.rejects(record({...plan,build:2}),/Build/)
 await assert.rejects(record({...plan,head:base}),/Embedded commit/)
 await assert.rejects(record({...plan,version:'2.0'}),/Version/)
 await assert.rejects(record({...plan,bundle:'other'}),/Bundle/)
 for(const rel of ['../other','/tmp/outside','link']){
  if(rel==='link')fs.symlinkSync('lights',path.join(app,'link'))
  await assert.rejects(checkArtifact({...plan,features:[{...plan.features[0],path:rel}]}),/artifact/)
 }
 fs.writeFileSync(path.join(app,'lights'),'off')
 assert.equal((await checkArtifact(plan)).ok,false)
 await assert.rejects(record(plan),/Lighting/)
 assert.deepEqual(await listRecords(plan),[])
 await assert.rejects(listRecords({bundle:'../'}),/identity/)
})
