import test from 'node:test'
import assert from 'node:assert/strict'
import {execFileSync} from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import os from 'node:os'
import {sourceCheck} from './fleet.mjs'

test('project checks are read-only and coalesce requests for the same Mac',async t=>{
 const root=fs.mkdtempSync(path.join(os.tmpdir(),'testfleet-fleet-'))
 const prior=process.env.HOME
 process.env.HOME=root
 t.after(()=>{process.env.HOME=prior;fs.rmSync(root,{recursive:true,force:true})})
 const repo=path.join(root,'project')
 fs.mkdirSync(repo)
 const git=(...args)=>execFileSync('/usr/bin/git',['-C',repo,'-c','user.name=Test','-c','user.email=test@example.invalid','-c','commit.gpgsign=false',...args])
 git('init','-q','-b','main')
 git('commit','-qm','initial','--allow-empty')
 git('update-ref','refs/remotes/origin/main','HEAD')
 git('commit','-qm','next','--allow-empty')
 fs.writeFileSync(path.join(repo,'local-work'),'preserve')
 fs.mkdirSync(path.join(root,'.config/testfleet'),{recursive:true})
 fs.writeFileSync(path.join(root,'.config/testfleet/work.json'),JSON.stringify({hosts:[],projects:{'42':{repo}}}))
 await assert.rejects(sourceCheck('unknown'),/Unknown machine/)
 await assert.rejects(sourceCheck('--invalid'),/Invalid machine/)
 const [a,b]=await Promise.all([sourceCheck('Studio'),sourceCheck('Studio')])
 assert.equal(a,b)
 assert.deepEqual(a.projects,[{id:'42',head:git('rev-parse','HEAD').toString().trim(),branch:'main',dirty:1,upstream:'origin/main',ahead:1,behind:0}])
 assert.equal(JSON.stringify(a).includes('local-work'),false)
 assert.equal(fs.readFileSync(path.join(repo,'local-work'),'utf8'),'preserve')
 git('update-ref','-d','refs/remotes/origin/main')
 const c=await sourceCheck('Studio')
 assert.equal(c.projects[0].ahead,null)
 assert.equal(c.projects[0].upstream,null)
})

test('Rex probes use only the configured host and a new no-shell block',async t=>{
 const root=fs.mkdtempSync(path.join(os.tmpdir(),'tf-rex-'))
 const prior=process.env.HOME
 process.env.HOME=root
 t.after(()=>{process.env.HOME=prior;fs.rmSync(root,{recursive:true,force:true})})
 const rex=path.join(root,'rex')
 fs.mkdirSync(path.join(root,'.config/testfleet'),{recursive:true})
 fs.writeFileSync(path.join(root,'.config/testfleet/work.json'),JSON.stringify({hosts:['mini-rex']}))
 fs.writeFileSync(rex,`#!/usr/bin/python3
import sys,json
a=sys.argv[1:]
assert a[:4]==['-S','mini-rex','--timeout','6s']
if a[4]=='new':
    assert a[7:11]==['--shell=none','--','/usr/bin/python3','-c']
    assert a[-2:]==['--terminal','--sources']
    print(json.dumps({'session_id':'session','initial_windows':[{'block_ids':['block']}]}))
else:
    assert a[4:9]==['capture','-s','session','-b','block']
    print('TESTFLEET_DATA '+json.dumps({'host':'Mini','projects':[]}))
`,{mode:0o700})
 const script=fs.readFileSync(new URL('./fleet.mjs',import.meta.url),'utf8')
 const fixture=path.join(root,'fleet.mjs')
 fs.writeFileSync(fixture,script.replace(/^const rex=.*$/m,'const rex='+JSON.stringify(rex)))
 fs.copyFileSync(new URL('./inventory.py',import.meta.url),path.join(root,'inventory.py'))
 const {sourceCheck:check}=await import(fixture)
 assert.deepEqual(await check('mini-rex'),{host:'Mini',projects:[],label:'mini-rex',online:true})
})
