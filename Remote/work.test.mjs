import test from 'node:test'
import assert from 'node:assert/strict'
import os from 'node:os'
import fs from 'node:fs'
import path from 'node:path'
import {execFileSync} from 'node:child_process'
import {workspace,rename} from './work.mjs'
const fixture='{ objects = { a = { buildSettings = {\n PRODUCT_BUNDLE_IDENTIFIER = org.example.app;\n INFOPLIST_KEY_CFBundleDisplayName = First;\n }; }; b = { buildSettings = {\n PRODUCT_BUNDLE_IDENTIFIER = org.example.tests;\n INFOPLIST_KEY_CFBundleDisplayName = Tests;\n }; }; }; }'
test('rename is target-specific',()=>{
 const result=rename(fixture,'org.example.app','New Name')
 assert.equal(result,fixture.replace('First','"New Name"'))
 assert.throws(()=>rename(fixture,'missing','Name'))
 assert.throws(()=>rename(fixture,'org.example.app','Bad;"'))
})
test('requests survive a restart, reject stale revisions and edit only a disposable checkout',async t=>{
 const root=fs.mkdtempSync(path.join(os.tmpdir(),'tf-work-'))
 t.after(()=>fs.rmSync(root,{recursive:true,force:true}))
 const repo=path.join(root,'repo')
 fs.mkdirSync(repo)
 const git=(...args)=>execFileSync('/usr/bin/git',['-C',repo,...args])
 git('init','-q')
 fs.writeFileSync(path.join(repo,'project.pbxproj'),fixture)
 git('add','.')
 git('-c','user.name=Test','-c','user.email=test@example.invalid','-c','commit.gpgsign=false','commit','-qm','First')
 const cfg=path.join(root,'cfg')
 fs.writeFileSync(cfg,JSON.stringify({projects:{'1':{repo,pbx:'project.pbxproj'}}}))
 fs.writeFileSync(path.join(root,'apps.json'),JSON.stringify([{name:'First',id:'1',bundle:'org.example.app'}]))
 const first=workspace(root,cfg)
 const request={action:'save',id:'1',name:'Second',revision:0,note:'Check naming'}
 assert.equal(first.post(request).revision,1)
 const w=workspace(root,cfg)
 assert.equal(w.apps()[0].name,'Second')
 assert.equal(w.post(request),null)
 assert.equal(w.post({action:'shell',revision:1,id:'1'}),null)
 const job=w.post({action:'rename',id:'1',revision:1})
 assert.equal(w.post({action:'rename',id:'1',revision:1}),null)
 w.post({...request,revision:1,name:'Third'})
 for(let i=0;i<100&&w.get().jobs.some(j=>j.status==='Running');i++)await new Promise(res=>setTimeout(res,50))
 assert.equal(w.get().jobs.find(j=>j.id===job.id).status,'Ready for review')
 assert.equal(fs.readFileSync(path.join(repo,'project.pbxproj'),'utf8'),fixture)
 assert.match(fs.readFileSync(path.join(root,'jobs',job.id,'project.pbxproj'),'utf8'),/"Second"/)
})
