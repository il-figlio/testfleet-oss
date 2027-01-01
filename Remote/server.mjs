import {audiences,AudienceError} from './audiences.mjs'
import {updates,xcodeVersions,xcodeStore,updateReviews,releaseTargets,releaseApproval,UpdateError} from './updates.mjs'
import {flags,FlagError} from './flags.mjs'
import {production,ProductionError,StoreSourceError} from './production.mjs'
import {pairing} from './pairing.mjs'
import {catalog} from './catalog.mjs'
import {distribution,appleBridge} from './distribution.mjs'
import {suite,shot} from './suite.mjs'
import {workspace} from './work.mjs'
import {inbox,startFeedback,imageData} from './feedback.mjs'
import http from 'node:http'
import fs from 'node:fs'
import path from 'node:path'
import os from 'node:os'
import {createHash,randomUUID} from 'node:crypto'
import {spawn,execFile} from 'node:child_process'
import {promisify} from 'node:util'
import {fileURLToPath} from 'node:url'
const root = path.dirname(fileURLToPath(import.meta.url))
const cli = '/Applications/TestFleet.app/Contents/MacOS/testfleet-cli'
const runs = path.join(os.homedir(), '.local/state/testfleet/runs')
const execute = promisify(execFile)
const read = file => JSON.parse(fs.readFileSync(file,'utf8'))
const assets = new Map([['/suite.html','text/html'],['/suite.css','text/css'],['/suite.js','text/javascript'],['/work.html','text/html'],['/work.js','text/javascript'],['/work.css','text/css'],['/','text/html'],['/ui.js','text/javascript'],['/style.css','text/css'],['/manifest.webmanifest','application/manifest+json'],['/icon.png','image/png']])

for(const name of ['lab','machines','search','beta','home','audiences','updates','flags','production']){
 assets.set('/suite-'+name+'.js','text/javascript')
 assets.set('/suite-'+name+'.css','text/css')
}
function uiRevision(){
 const hash=createHash('sha256')
 for(const name of assets.keys())if(name.startsWith('/suite'))hash.update(fs.readFileSync(path.join(root,name)))
 return hash.digest('hex').slice(0,16)
}

function history(repo) {
  if (!fs.existsSync(runs)) return []
  return fs.readdirSync(runs).sort().reverse().flatMap(folder => {
    let r
    try { r=read(path.join(runs,folder,'run.json')) } catch { return [] }
    if (r.repoPath!==repo || r.mode==='doctor') return []
    return [{id:r.id, mode:r.mode, status:r.status, version:r.version, number:r.buildNumber,
      start:r.startedAt, end:r.finishedAt, phase:r.failedStep || r.steps.at(-1)?.step || 'preflight',
      tests:r.liveTestsRun, percent:r.livePercent, commit:r.commit?.slice(0,8)}]
  }).slice(0,6)
}

export function createServer(config, runner = {
  async plan(repo) {
    const result=await execute(cli,['remote-plan',repo],{timeout:45000})
    return JSON.parse(result.stdout)
  },
  async verify(repo,version,number) {
    await execute(cli,['verify-owner',repo,version,String(number)],{timeout:45000})
  },
  run(repo,action,approval,done) {
    const proc=spawn(cli,['remote-'+action,repo,approval],{stdio:'ignore'})
    proc.once('error',()=>done(false))
    proc.once('close',code=>done(code===0))
  }, history
}, work, options={}) {
  const {login,repo,appId,name}=config
  const approvals=new Map()
  const hub=work?(options.hub||suite(work)):null
  const peers=work?.file?pairing({origin:config.origin}):null
  const index=peers?(options.index||catalog(work,peers)):null
  const apple=work&&repo&&!config.inventoryOnly?(options.apple||appleBridge(repo)):null
  const targets=options.targets||(()=>releaseTargets(config))
  const events=()=>work?.file&&fs.existsSync(work.file('workspace-events.json'))?read(work.file('workspace-events.json')):[]
  const audit=event=>{
    const temp=work.file('events-'+randomUUID()+'.tmp')
    fs.writeFileSync(temp,JSON.stringify([event,...events()].slice(0,250)),{mode:0o600,flag:'wx'})
    fs.renameSync(temp,work.file('workspace-events.json'))
  }
  const beta=apple?distribution(work,apple):null
  const audience=apple?audiences(work,apple,{audit}):null
  const feature=apple?flags(work,apple,{audit}):null
  const storeRelease=apple?production(work,apple,targets,{audit}):null
  const reviews=apple?updateReviews(work,runner,targets,{audit}):null
  function enrich(result){
    result.catalog=index.get()
    result.inventoryOnly=!!config.inventoryOnly
    result.catalog.events=[...events(),...result.catalog.events].sort((a,b)=>b.at-a.at).slice(0,100)
    result.updates=updates(result.apps,result.catalog,result.machines)
    result.xcodes=xcodeVersions(result.machines,result.catalog.sources,Date.now(),options.store?.get())
    const approved=targets()
    for(const app of result.apps)app.canRelease=approved.has(app.id)
    return result
  }
  let busy=false, flagWrite=false, error=false, verification=null
  return http.createServer(async(req,res)=>{
    const {origin}=config
    res.setHeader('Cache-Control','no-store')
    res.setHeader('Content-Security-Policy',"default-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'")
    res.setHeader('X-Content-Type-Options','nosniff')
    const send=(code,body)=>{res.writeHead(code,{'Content-Type':'application/json'});res.end(JSON.stringify(body))}
    // Trust the local Mac and Tailscale Serve. Never bind this listener to the LAN.
    if(!login || req.headers['tailscale-user-login']!==login || req.headers.host!==new URL(origin).host) return send(403,{})
    const url=/^\/(work|suite)\.html\?/.test(req.url)?req.url.split('?')[0]:req.url
    try {
      if(req.method==='GET'&&url.startsWith('/features/')&&feature){
        const payload=feature.runtime(url)
        return payload?send(200,payload):send(404,{})
      }
      if(req.method==='GET'&&url==='/suite-version')return send(200,{revision:uiRevision()})
      if(req.method==='GET' && assets.has(url)){
        const content=fs.readFileSync(path.join(root,url==='/'?(config.inventoryOnly?'suite.html':'index.html'):url.slice(1)))
        res.writeHead(200,{'Content-Type':assets.get(url)})
        return res.end(url==='/suite.html'?content.toString().replace('<head>','<head><meta name="ui-revision" content="'+uiRevision()+'">'):content)
      }
      if(req.method==='GET' && url==='/apps'){
        const apps=work.apps()
        if(index){
          const statuses=updates(apps,index.get(),work.get().machines)
          for(const app of apps)app.updateState=statuses.find(u=>u.id===app.id)?.state
        }
        return send(200,apps)
      }
      if(req.method==='GET' && url==='/work')return send(200,work.get())
      if(req.method==='GET' && /^\/icon\/\d+(?:-\d+)?\.png$/.test(url)){
        const data=fs.readFileSync(work.file(url.slice(6)))
        res.writeHead(200,{'Content-Type':'image/png'})
        return res.end(data)
      }
      if(req.method==='GET' && url==='/feedback')return send(200,inbox())
      if(req.method==='GET' && url.startsWith('/photo/')){
        const data=imageData(url.slice(7))
        res.writeHead(200,{'Content-Type':data[0]===137?'image/png':'image/jpeg'})
        return res.end(data)
      }
      if(req.method==='GET'&&url.startsWith('/lab/')){
        const png=shot(url)
        if(!png)return send(404,{})
        res.writeHead(200,{'Content-Type':'image/png'});return res.end(png)
      }
      const records=config.inventoryOnly?[]:runner.history(repo)
      let active=busy || records[0]?.status==='running'||!!reviews?.active()||!!storeRelease?.busy()
      if(req.method==='GET' && url==='/status') return send(200,{name,records,active,error,verification})
      if(req.method!=='POST' || req.headers.origin!==origin || req.headers['content-type']!=='application/json') return send(403,{})
      req.setEncoding('utf8')
      let body=''
      for await(const part of req){ body+=part; if(body.length>(url==='/pair'?2000000:url==='/work'?370000:url==='/suite'?20000:url==='/beta'?28000:url==='/audience'||url==='/production'?8192:url==='/flags'?4096:1024)) return send(413,{}) }
      const data=JSON.parse(body)
      if(!data||typeof data!=='object'||Array.isArray(data))return send(400,{})
      active=active||busy||!!reviews?.active()||!!storeRelease?.busy()
      const changing=()=>active||busy||flagWrite||beta?.busy()||audience?.busy()||reviews?.active()||storeRelease?.busy()
      if(url==='/pair'&&peers){
        const result=await peers.handle(data)
        return result?send(200,result):send(409,{})
      }
      if(url==='/suite'&&index&&data.op==='discover'){
        await index.refresh()
        return send(200,index.get())
      }
      if(config.inventoryOnly&&!(url==='/suite'&&data.op==='overview'||url==='/work'&&data.action==='sync'))return send(409,{})
      if(url==='/production'&&storeRelease){
        if(data.op==='confirm'){
          if(changing())return send(409,{message:'Wait for the current release or change to finish.'})
          verification=null
          approvals.clear()
        }
        return send(200,await storeRelease.request(data))
      }
      if(url==='/audience'&&audience){
        if(data.op==='confirm'){
          if(changing())return send(409,{message:'Wait for the current release or change to finish.'})
          verification=null
          approvals.clear()
          return send(200,await audience.confirm(data))
        }
        return send(200,await audience.plan(data))
      }
      if(url==='/flags'&&feature){
        if(data.op!=='confirm')return send(200,await feature.request(data))
        if(changing())return send(409,{message:'Wait for the current release or change to finish.'})
        flagWrite=true
        try{return send(200,await feature.request(data))}
        finally{flagWrite=false}
      }
      if(url==='/update'&&reviews){
        if(data.op==='status')return send(200,reviews.status(data.id))
        if(data.op==='refresh'&&index){
          const app=work.apps().find(a=>a.id===data.id)
          if(!app)return send(409,{})
          if(data.rescan===true)await index.refresh()
          const started=Date.now()
          const live=await beta.plan({id:app.id,action:'list'})
          work.refreshBuilds(live,started)
          const result=enrich(await hub.handle({op:'overview'},active))
          return send(200,{update:result.updates.find(x=>x.id===app.id),app:result.apps.find(a=>a.id===app.id),issue:result.catalog.issue})
        }
        if(changing())return send(409,{message:'Wait for the current release or change to finish.'})
        if(data.op==='review')return send(200,await reviews.plan(data))
        if(data.op==='confirm'){
          verification=null
          approvals.clear()
          return send(202,reviews.confirm(data))
        }
        return send(409,{})
      }
      if(url==='/beta'&&beta){
        if(data.token&&changing())return send(409,{})
        if(data.token)verification=null
        const result=await (data.token?beta.confirm(data):beta.plan(data))
        return result?send(200,result):send(409,{})
      }
      if(url==='/suite'&&hub){
        const result=await hub.handle(data,active)
        if(result&&index&&data.op==='overview'){
          enrich(result)
        }
        return result?send(200,result):send(409,{})
      }
      if(url==='/work'){
        if(active&&['agent','rename'].includes(data.action))return send(409,{})
        const result=work.post(data)
        return result?send(200,result):send(409,{})
      }
      if(url==='/verify'){
        const r=records.find(r=>r.mode!=='dry-run' && r.status==='succeeded')
        if(!r) return send(404,{})
        verification=null
        await runner.verify(repo,r.version,r.number)
        verification={id:r.id,time:Date.now()}
        return send(200,verification)
      }
      if(changing())return send(409,{})
      if(url==='/review' && ['ship','dry-run'].includes(data.action)){
        const plan=await runner.plan(repo)
        if(plan.name!==name || plan.approval!==releaseApproval(targets().get(appId)??{id:appId},plan)) return send(409,{})
        const token=randomUUID()
        for(const [id,a] of approvals) if(Date.now()>a.until) approvals.delete(id)
        approvals.set(token,{action:data.action,approval:plan.approval,until:Date.now()+90000})
        const {approval,...preview}=plan
        return send(200,{...preview,token})
      }
      if(url==='/confirm'){
        const a=approvals.get(data.token)
        if(!a || a.until<=Date.now() || a.action!==data.action) return send(409,{})
        approvals.clear()
        busy=true; error=false
        try {runner.run(repo,a.action,a.approval,ok=>{busy=false;error=!ok})}
        catch{busy=false;error=true;return send(503,{})}
        return send(202,{})
      }
      send(404,{})
    }catch(e){
      if(e instanceof AudienceError||e instanceof UpdateError||e instanceof FlagError||e instanceof ProductionError||e instanceof StoreSourceError)return send(409,{message:e.message})
      send(503,{})
    }
  })
}

if(process.argv[1]===fileURLToPath(import.meta.url)){
  process.umask(0o077)
  const config=read(path.join(os.homedir(),'.config/testfleet/remote.json'))
  fs.mkdirSync(path.join(os.homedir(),'.local/state/testfleet/feedback'),{recursive:true,mode:0o700})
  if(!config.inventoryOnly)startFeedback(config.repo)
  const work=workspace()
  const automatic=catalog(work,pairing({origin:config.origin}))
  const store=xcodeStore()
  const refresh=()=>{work.update().catch(()=>{});automatic.refresh();if(!config.inventoryOnly)store.refresh()}
  refresh()
  setInterval(refresh,900000)
  createServer(config,undefined,work,{store}).listen(48811,'127.0.0.1')
}
