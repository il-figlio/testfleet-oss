import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import path from 'node:path'
import os from 'node:os'
import {fileURLToPath} from 'node:url'
import {spawnSync} from 'node:child_process'

const cli=fileURLToPath(new URL('./testfleet',import.meta.url))
const rpc=(id,method,params)=>({jsonrpc:'2.0',id,method,params})
const call=(id,name,args)=>rpc(id,'tools/call',{name:'testfleet_'+name,arguments:args})
function fixture(t){
 const home=fs.mkdtempSync(path.join(os.tmpdir(),'fleet cli '))
 t.after(()=>fs.rmSync(home,{recursive:true,force:true}))
 const state=path.join(home,'.local/state/testfleet')
 const cache=path.join(state,'feedback')
 const config=path.join(home,'.config/testfleet')
 const write=(dir,name,value)=>{
  fs.mkdirSync(dir,{recursive:true})
  fs.writeFileSync(path.join(dir,name+'.json'),JSON.stringify(value))
 }
 const run=(args,input='')=>spawnSync(cli,args,{env:{HOME:home,PATH:process.env.PATH},encoding:'utf8',input,timeout:15000})
 const read=(...args)=>{
  const r=run([...args,'--json'])
  assert.equal(r.status,0,r.stderr)
  return JSON.parse(r.stdout)
 }
 const mcp=(options,...messages)=>{
  const r=run(['mcp',...options],[rpc(1,'initialize',{protocolVersion:'2025-06-18'}),rpc(undefined,'notifications/initialized'),...messages].map(m=>JSON.stringify(m)).join('\n')+'\n')
  assert.equal(r.status,0,r.stderr)
  assert.doesNotMatch(r.stdout,/PRIVATE_DATA/)
  const [init,...responses]=r.stdout.trim().split('\n').map(s=>JSON.parse(s))
  assert.equal(init.result.protocolVersion,'2025-06-18')
  return responses
 }
 const setup=()=>{
  write(cache,'apps',[{id:'1',bundle:'example.one',name:'Demo One',builds:[{number:'17',version:'1.2',state:'VALID',unknown:'PRIVATE_DATA'}]},{id:'2',bundle:'example.two',name:'Demo Two',builds:[]}])
  write(cache,'changes',{jobs:[{status:'Running'}],changes:{'2':{name:'Demo Other',note:'PRIVATE_DATA'}}})
  write(cache,'fleet',[{host:'mac',label:'Desk',online:true,at:Date.now(),projects:[{id:'1',head:'a'.repeat(40),simulator:true,dirty:0}],items:[]}])
  write(cache,'discovery',{host:'mac',at:Date.now(),apps:[{id:'local-x',bundle:'example.one',name:'Demo',builds:[{version:'1',number:'123',path:'PRIVATE_DATA'}]}]})
  const id='11111111-2222-4444-8888-000000000000'
  write(path.join(state,'paired'),id,{id,host:'Laptop',at:Date.now(),digest:'PRIVATE_DATA',snapshot:{apps:[{id:'local-y',name:'Laptop',bundle:'example.one',projects:[{head:'b'.repeat(40),dirty:1,path:'PRIVATE_DATA',simulator:true}]}]}})
  write(config,'remote',{origin:'https://example.invalid',appId:'1',repo:'PRIVATE_DATA'})
 }
 return {home,config,state,cache,run,read,mcp,setup,write}
}

test('clean profile discovers a simulator app from a folder with spaces',t=>{
 const {home,config,read,write}=fixture(t)
 const dir=path.join(home,'first app','Demo.app')
 fs.mkdirSync(dir,{recursive:true})
 fs.writeFileSync(path.join(dir,'Info.plist'),'<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>example.first</string><key>CFBundleVersion</key><string>45</string><key>CFBundleShortVersionString</key><string>1.0</string><key>DTPlatformName</key><string>iphonesimulator</string></dict></plist>')
 assert.equal(read('discover','--root',home).apps[0].bundle,'example.first')
 write(config,'roots',[home])
 assert.equal(read('builds','example.first').builds[0].number,'45')
})
test('joins metadata without changing running jobs, exposes valid review links only',t=>{
 const {setup,cache,read,run,state}=fixture(t)
 setup()
 assert.equal(read('apps').apps[1].name,'Demo Other')
 assert.equal(read('builds','1').builds.length,2)
 assert.equal(read('machines').machines.length,2)
 assert.equal(read('compare','example.one').comparison,'Different revisions')
 assert.equal(read('doctor').suggestions.length,1)
 assert.match(run(['builds','Demo']).stderr,/Several apps/)
 const preview=read('build','1','--machine','auto')
 assert.equal(preview.machine,'Desk')
 assert.equal(preview.executed,false)
 assert.equal(read('build','1','--machine','Laptop').machine,null)
 assert.equal(run(['ship','1']).status,1)
 assert.equal(read('ship','1','--owner-only').reviewURL,'https://example.invalid/suite.html?view=releases&app=1')
 assert.match(read('ship','2','--owner-only').reviewURL,/app=2/)
 assert.equal(JSON.parse(fs.readFileSync(path.join(cache,'changes.json'))).jobs[0].status,'Running')
 assert.doesNotMatch(fs.readFileSync(path.join(state,'agent-events.jsonl'),'utf8'),/PRIVATE_DATA|example.one|Demo/)
})
test('an agent links to the chosen release review only while the Mac allows it',t=>{
 const {home,config,read,setup,write}=fixture(t)
 setup()
 const repo=path.join(home,'root'),other=path.join(home,'other')
 const app=(id,repoPath)=>({repoPath,name:'App '+id,branch:'main',asc:{appId:id,issuerId:'team',betaGroup:'Owner'}})
 fs.mkdirSync(other)
 write(repo,'release',app('1','.'))
 write(config,'remote',{origin:'https://example.invalid',appId:'1',name:'App 1',repo})
 write(config,'apps',{repos:[repo],inlineApps:[app('2',other)]})
 const review=id=>read('ship',id,'--owner-only')
 assert.match(review('1').reviewURL,/app=1&manage=updates$/)
 assert.doesNotMatch(review('2').reviewURL,/manage=updates/)
 write(config,'release-access',[{id:'2',name:'App 2',branch:'main',group:'Owner',issuer:'team',repo:other}])
 const result=review('2')
 assert.equal(result.executed,false)
 assert.equal(result.approvalRequired,true)
 assert.equal(result.reviewURL,'https://example.invalid/suite.html?view=releases&app=2&manage=updates')
 assert.match(result.next,/Review the pushed commit/)
 write(config,'release-access',[])
 assert.doesNotMatch(review('2').reviewURL,/manage=updates/)
})
test('MCP scopes reads, never offers write operations or arbitrary folders',t=>{
 const {setup,mcp}=fixture(t)
 setup()
 const [list,apps,blocked,unknown,scan,builds]=mcp(['--app','example.one'],rpc(2,'tools/list'),call(3,'apps',{}),call(4,'builds',{app:'2'}),call(5,'ship',{app:'1'}),call(6,'discover',{root:'/'}),call(7,'builds',{app:'1'}))
 assert.ok(list.result.tools.every(t=>t.annotations.readOnlyHint))
 assert.equal(JSON.parse(apps.result.content[0].text).apps.length,1)
 assert.ok(blocked.result.isError)
 assert.equal(unknown.error.code,-32602)
 assert.ok(scan.result.isError)
 assert.equal(JSON.parse(builds.result.content[0].text).builds.length,2)
})
test('MCP plans require opt-in and reject approval flags',t=>{
 const {setup,mcp}=fixture(t)
 setup()
 const [review,write]=mcp(['--plans'],call(2,'ship',{app:'1'}),call(3,'ship',{app:'1',confirmed:true}))
 const p=JSON.parse(review.result.content[0].text)
 assert.equal(p.executed,false)
 assert.equal(p.audience,'Owner only')
 assert.ok(write.result.isError)
})
test('different teams with the same bundle stay separate and ambiguous scopes fail closed',t=>{
 const {setup,mcp,cache,write,read,state}=fixture(t)
 setup()
 const entry=team=>({id:'local-x',team,bundle:'example.one',name:'Demo',projects:[{dirty:0}]})
 write(cache,'discovery',{host:'mac',at:Date.now(),apps:[entry('AAAA')]})
 const id='11111111-2222-4444-8888-000000000000'
 write(path.join(state,'paired'),id,{id,host:'Laptop',at:Date.now(),snapshot:{apps:[entry('BBBB')]}})
 const local=read('apps').apps.filter(a=>a.bundle==='example.one')
 assert.equal(new Set(local.map(a=>a.id)).size,3)
 const [blocked]=mcp(['--app','example.one'],call(2,'apps',{}))
 assert.equal(blocked.result.isError,true)
})
