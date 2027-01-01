import test from 'node:test'
import assert from 'node:assert/strict'
import {once} from 'node:events'
import {createServer} from './server.mjs'

test('only the owner can confirm a reviewed release once, without client-provided commands', async t=>{
  const config={repo:'/sample',appId:'42',name:'Example',login:'owner@example.invalid'}
  const calls=[]
  const runner={
    history:()=>[],
    plan:async()=>({approval:'42/abc/1/3',commit:'abc',version:'1',number:'3',name:'Example'}),
    run(...args){calls.push(args); args.at(-1)(true)}
  }
  const server=createServer(config,runner).listen(0,'127.0.0.1')
  await once(server,'listening')
  t.after(()=>server.close())
  const origin=config.origin='http://127.0.0.1:'+server.address().port
  const request=(path,body,extra={})=>fetch(origin+path,{method:'POST',body:JSON.stringify(body),
    headers:{origin,'content-type':'application/json','tailscale-user-login':config.login,...extra}})
  const ship={action:'ship'}
  assert.equal((await request('/review',ship,{'tailscale-user-login':'other'})).status,403)
  assert.equal((await request('/review',ship,{origin:'https://example.invalid'})).status,403)
  assert.equal((await request('/review',{action:'other'})).status,404)
  const {token}=await (await request('/review',ship)).json()
  assert.ok(token)
  assert.equal((await request('/confirm',{token,action:'dry-run'})).status,409)
  assert.equal(calls.length,0)
  assert.equal((await request('/confirm',{token,...ship,repo:'other',approval:'changed'})).status,202)
  assert.deepEqual(calls[0].slice(0,3),['/sample','ship','42/abc/1/3'])
  assert.equal((await request('/confirm',{token,...ship})).status,409)
  const dry={action:'dry-run'}
  const ticket=await (await request('/review',dry)).json()
  const ticketTime=Date.now()
  t.mock.method(Date,'now',()=>ticketTime+91000)
  assert.equal((await request('/confirm',{...dry,token:ticket.token})).status,409)
  assert.equal(calls.length,1)
})

test('dashboard uses a matching owner-only asset revision across deep links',async t=>{
 const config={login:'tester',repo:'sample'}
 const server=createServer(config,{history:()=>[]}).listen(0,'127.0.0.1')
 await once(server,'listening')
 t.after(()=>server.close())
 const origin=config.origin='http://127.0.0.1:'+server.address().port
 const get=endpoint=>fetch(origin+endpoint,{headers:{'tailscale-user-login':config.login}})
 assert.equal((await fetch(origin+'/suite-version')).status,403)
 const {revision}=await (await get('/suite-version')).json()
 const doc=await (await get('/suite.html?view=lab&app=3&build=4&version=1.0')).text()
 assert.ok(revision.length===16&&doc.includes('content="'+revision+'"'))
 for(const [,asset] of doc.matchAll(/(?:href|src)="(\/suite[^"]+)"/g)){
  const response=await get(asset)
  assert.equal(response.status,200,asset)
  assert.equal(response.headers.get('cache-control'),'no-store')
 }
})
