import test from 'node:test'
import assert from 'node:assert/strict'
import {combine,catalog} from './catalog.mjs'
import {metadata} from './pairing.mjs'
import {workspace} from './work.mjs'
import {createServer} from './server.mjs'
import {once} from 'node:events'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
const source=(id,team='team')=>({id,host:id,snapshot:{apps:[{id:'local-'+id,name:'Example',bundle:'org.example.demo',team,projects:[{path:'/private/source',head:'abcdef'}],builds:[{path:'/private/build',number:'4'}]}]}})
const apple=[{id:'42',bundle:'org.example.demo',name:'Example'}]
test('A paired dry run stays marked without sending paths or arbitrary provenance',()=>{
 const laptop=source('laptop')
 laptop.snapshot.host=laptop.host
 laptop.snapshot.apps[0].builds=['dry-run','staging','/private/path'].map(purpose=>({purpose,path:'/private/build',kind:'ipa',number:'12'}))
 laptop.snapshot=metadata(metadata(laptop.snapshot))
 const [entry]=combine([laptop],apple)
 assert.deepEqual(entry.copies[0].builds.map(b=>b.purpose),['dry-run','staging',undefined])
 assert.ok(!JSON.stringify(entry).includes('/private'))
})
test('same app spans Macs without exposing paths, ambiguous teams remain separate',()=>{
 const one=combine([source('a'),source('b')],apple)
 assert.equal(one[0].apple,'42')
 assert.equal(one[0].copies.length,2)
 assert.ok(!JSON.stringify(one).includes('/private'))
 const two=combine([source('a'),source('b','different')],apple)
 assert.equal(two.length,2)
 assert.ok(two.every(a=>!a.apple))
})
test('clean profile serves inventory without Apple or a signing project',async t=>{
 const temp=fs.mkdtempSync(path.join(os.tmpdir(),'fleet-clean-'))
 const before=process.env.HOME
 process.env.HOME=temp
 t.after(()=>{process.env.HOME=before;fs.rmSync(temp,{recursive:true,force:true})})
 const dir=path.join(temp,'.config/testfleet')
 fs.mkdirSync(dir,{recursive:true})
 const work=workspace(temp,path.join(dir,'work.json'))
 fs.writeFileSync(path.join(dir,'roots.json'),JSON.stringify([temp]))
 const index=catalog(work,{machines:()=>[]},temp)
 await index.refresh()
 assert.equal(index.get().sources.length,1)
 const cfg={inventoryOnly:true,login:'test',origin:'https://workspace.example'}
 const server=createServer(cfg,undefined,work).listen(0,'127.0.0.1')
 await once(server,'listening')
 t.after(()=>server.close())
 cfg.origin='http://127.0.0.1:'+server.address().port
 const request=(url,data,user='test')=>fetch(cfg.origin+url,{method:'POST',headers:{origin:cfg.origin,'tailscale-user-login':user,'content-type':'application/json'},body:JSON.stringify(data)})
 const response=await request('/suite',{op:'overview'})
 assert.equal(response.status,200)
 assert.equal((await response.json()).inventoryOnly,true)
 assert.equal((await request('/pair',{op:'invite'},'stranger')).status,403)
 assert.equal((await request('/review',{action:'ship'})).status,409)
 assert.equal((await request('/suite',{op:'build'})).status,409)
 assert.equal((await request('/beta',{action:'all'})).status,409)
})
