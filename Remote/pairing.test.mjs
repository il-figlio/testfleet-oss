import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import path from 'node:path'
import os from 'node:os'
import {pairing,metadata,privateOrigin} from './pairing.mjs'
import {worker,launchAgent,selectedFolders} from './worker.mjs'

const origin='https://coordinator.local:8811'
const host='My-Mac'
const snapshot={
 host,at:1,roots:['/Users/private/projects'],tools:{simctl:'/Users/private/tools',Git:'git version 2'},
 apps:[{id:'local-abc123',bundle:'com.test.app',name:'App',team:'ABC',source:'private',
  projects:[{repo:'https://example.com/private.git',path:'/private',branch:'main',dirty:1,head:'a'.repeat(40)}],
  builds:[{path:'/Users/private/archive',version:'1',number:'7',kind:'archive',platform:'IOS',date:'2026-04-05'}]}],
 freeGB:30,token:'private',diagnostics:[{title:'Folder',detail:'Skipped /Users/private/path'}],signingKey:'private'
}
function fixture(t){
 const tmp=fs.mkdtempSync(path.join(os.tmpdir(),'testfleet-pair-'))
 t.after(()=>fs.rmSync(tmp,{recursive:true,force:true}))
 const dir=path.join(tmp,'paired'),file=path.join(tmp,'config','worker.json')
 let at=1000
 const peers=pairing({dir,origin,now:()=>at})
 const invite=()=>peers.handle({op:'invite'})
 const register=()=>peers.handle({op:'pair',host,code:invite().code})
 return {dir,file,peers,invite,register,tick:n=>at+=n}
}
test('read-only listing is lazy, pairing requires private HTTPS origin',t=>{
 const {dir}=fixture(t)
 assert.deepEqual(pairing({dir}).machines(),[])
 assert.equal(fs.existsSync(dir),false)
 for(const bad of ['http://localhost','ftp://server','https://u:p@localhost','https://example.com/pair','https://example.com?q=a']){
  assert.equal(privateOrigin(bad),null)
  assert.equal(pairing({dir,origin:bad}).handle({op:'invite'}),undefined)
 }
 assert.equal(privateOrigin(origin+'/'),origin)
})
test('invites expire, supersede, and can be consumed only once',t=>{
 const {peers,invite,tick}=fixture(t)
 const pair=code=>peers.handle({op:'pair',host,code})
 const expired=invite()
 tick(300000)
 assert.equal(pair(expired.code),undefined)
 const old=invite(),current=invite()
 assert.equal(pair(old.code),undefined)
 assert.ok(pair(current.code).id)
 assert.equal(pair(current.code),undefined)
 assert.equal(peers.machines().length,1)
})
test('only the paired worker may sync, owner revocation deletes and invalidates it',t=>{
 const {dir,peers,register,tick}=fixture(t)
 const a=register(),b=register()
 const sync={...a,snapshot,op:'sync'}
 for(const change of [{token:b.token},{id:'../unrelated'},{id:b.id},{snapshot:{...snapshot,host:'Other'}}]){
  assert.equal(peers.handle({...sync,...change}),undefined)
 }
 assert.equal(peers.handle(sync).ok,true)
 const record=path.join(dir,a.id+'.json')
 assert.equal(fs.statSync(record).mode&0o777,0o600)
 const raw=fs.readFileSync(record,'utf8')
 assert.equal(raw.includes(a.token),false)
 assert.equal(raw.includes('private'),false)
 assert.equal(JSON.stringify(peers.machines()).includes('proof'),false)
 assert.equal(peers.machines().find(x=>x.id===a.id).online,true)
 tick(730000)
 assert.equal(peers.machines().find(x=>x.id===a.id).online,false)
 assert.equal(pairing({dir,origin}).handle(sync).ok,true)
 assert.equal(peers.handle({op:'revoke',id:a.id}).ok,true)
 assert.equal(fs.existsSync(record),false)
 assert.equal(peers.handle(sync),undefined)
 assert.deepEqual(peers.machines().map(row=>row.id),[b.id])
})
test('metadata allowlist removes paths, source and unrecognized fields',()=>{
 const clean=metadata(snapshot)
 assert.equal(JSON.stringify(clean).includes('private'),false)
 assert.equal(clean.apps[0].builds[0].number,'7')
 assert.equal(clean.apps[0].projects[0].dirty,1)
 assert.deepEqual(metadata(clean),clean)
 assert.throws(()=>metadata({...snapshot,apps:[{id:'bad'}]}))
})
test('worker pairs, syncs and disconnects through owner endpoint with no redirects',async t=>{
 const {file,invite,peers}=fixture(t)
 const fetcher=async(url,options)=>{
  assert.equal(url,origin+'/pair')
  assert.equal(options.redirect,'error')
  assert.equal(options.headers.Origin,origin)
  assert.equal(options.body.includes('private'),false)
  const data=peers.handle(JSON.parse(options.body))
  return {status:data?200:409,ok:!!data,json:async()=>data}
 }
 const node=worker({file,fetcher,host})
 await assert.rejects(node.pair(origin,'invalid'))
 assert.equal(fs.existsSync(file),false)
 const invitation=invite()
 await node.pair(origin,invitation.code)
 assert.equal(fs.statSync(file).mode&0o777,0o600)
 assert.equal(fs.readFileSync(file,'utf8').includes(invitation.code),false)
 await assert.rejects(node.pair(origin,invite().code))
 assert.equal(await node.sync(async()=>snapshot),1)
 assert.equal(peers.machines()[0].snapshot.freeGB,30)
 await node.disconnect()
 assert.equal(fs.existsSync(file),false)
 assert.deepEqual(peers.machines(),[])
})
test('launch agent runs sync only, including folders with special characters',()=>{
 const xml=launchAgent('/Applications/A & B/node','/A < B/worker.mjs')
 assert.match(xml,/A &amp; B/)
 assert.match(xml,/A &lt; B/)
 assert.match(xml,/<string>sync<\/string>/)
 assert.doesNotMatch(xml,/token|origin|pair/)
})
test('folder selection defaults only on missing or empty list and rejects malformed configurations',t=>{
 const {dir}=fixture(t)
 assert.deepEqual(selectedFolders(dir),[])
 for(const list of [[],['/Users/test/Product Builds','/Volumes/Examples']]){
  fs.writeFileSync(dir,JSON.stringify(list))
  assert.deepEqual(selectedFolders(dir),list)
 }
 for(const unsafe of ['{','{}','null','["/Mac",1]','["/Mac","relative"]','["~/Projects"]']){
  fs.writeFileSync(dir,unsafe)
  assert.throws(()=>selectedFolders(dir))
 }
})
