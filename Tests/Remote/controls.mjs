import {once} from 'node:events'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {createServer} from '../../Remote/server.mjs'
import {workspace} from '../../Remote/work.mjs'

// A disposable workspace with fake Apple, inventory and release adapters.
// No system commands, Tailscale or Apple credentials needed.
export async function controls(inventoryOnly=false){
 const tmp=fs.mkdtempSync(path.join(os.tmpdir(),'testfleet-test-'))
 const id='42',build='beta-4',group='early'
 const config={login:'owner@example.test',origin:'https://example.test',repo:'/registered',appId:id,name:'Orchard',inventoryOnly}
 const b={appleID:build,platform:'IOS',version:'1.0',number:'4',date:'2026-12-15T12:00:00Z',state:'VALID',expired:false,
  expires:new Date(Date.now()+30*86400000).toISOString(),internalState:'IN_BETA_TESTING',externalState:'IN_BETA_TESTING',
  audience:'APP_STORE_ELIGIBLE',audienceLabels:['Internal','External'],autoNotify:true}
 const app={id,name:config.name,connected:true,bundle:'com.example.orchard',builds:[b]}
 fs.writeFileSync(path.join(tmp,'apps.json'),JSON.stringify([app]))
 const work=workspace(tmp,path.join(tmp,'work.json'))
 const make=(id,name,internal=false,owner=false)=>({id,name,internal,owner,public:false,automatic:false,limit:null})
 const groups=[make('owner','Owner',true,true),make(group,'Early access'),make('labs','Labs',true)]
 const direct=[]
 const rosters={
  owner:{builds:[build],people:[{id:'o',email:'owner@example.test',owner:true,state:'ACCEPTED'}]},
  early:{builds:[build],people:[{id:'t',email:'beta@example.test',owner:false,state:'ACCEPTED'}]},
  labs:{builds:[],people:[]}
 }
 const writes=[],runs=[],commit='ab'.repeat(20)
 const runner={
  history:()=>[],
  plan:async()=>({name:app.name,branch:'main',version:'1.0',bundle:app.bundle,commit,group:'Owner',number:'5',approval:id+'/'+commit+'/1.0/5'}),
  run:(...args)=>runs.push(args)
 }
 const targets=()=>new Map([[id,{id,name:app.name,repo:config.repo,branch:'main',group:'Owner'}]])
 const draft={id:'v1',version:b.version,state:'PREPARE_FOR_SUBMISSION',build:null,number:null,releaseType:'AFTER_APPROVAL'}
 const review={id:'review4',state:'WAITING_FOR_REVIEW',versionID:draft.id}
 const store={revision:1,draft,production:null,reviews:[]}
 const apple=async q=>{
  if(q.app!==id||q.bundle!==app.bundle)throw Error('Wrong app.')
  const attached=groups.filter(g=>rosters[g.id].builds.includes(build))
  b.audienceLabels=attached.map(g=>g.internal?'Internal':g.public?'Public link':'External')
  if(q.op==='list')return structuredClone(app)
  if(q.op==='store'){
   const candidate={...b,eligible:true}
   const attached=store.draft?.build===build,canPrepare=store.draft?.state==='PREPARE_FOR_SUBMISSION'
   return structuredClone({...app,...store,candidate,builds:[candidate],game:true,revision:'revision-'+store.revision,
    crashes:{available:true,count:0},canSubmit:attached&&canPrepare,canPrepare,canCreate:false,
    canRelease:attached&&store.draft.state==='PENDING_DEVELOPER_RELEASE',
    checks:[{key:'version',label:'Selected build',state:attached?'pass':'missing',detail:attached?'':'Attach a build.'},
     {key:'screenshots',label:'Screenshots',state:'pass'},{key:'review',label:'App Review',state:'pass'}]})
  }
  if(q.op==='audiences')return structuredClone({...app,pinned:true,direct,groups,assigned:attached.map(g=>g.id)})
  if(q.op==='roster')return structuredClone(rosters[q.group])
  if(q.op==='findTester')return {people:[]}
  if(q.op==='detail')return {notes:[{locale:'en-US',text:'Try the new orchard.'}]}
  writes.push(q)
  const g=groups.find(x=>x.id===q.group),r=rosters[q.group],people=r?.people||direct
  switch(q.op){
   case 'storePrepare':
    Object.assign(draft,{build,number:b.number,releaseType:q.releaseAt?'SCHEDULED':'MANUAL',earliestReleaseDate:q.releaseAt||null})
    store.revision++
    return {ok:true,versionID:draft.id,state:draft.state}
   case 'storeSubmit':
    draft.state='WAITING_FOR_REVIEW';store.reviews=[review];store.revision++
    return {ok:true,versionID:draft.id,state:draft.state,reviewID:review.id}
   case 'storeRelease':
    store.production={...draft,state:'READY_FOR_DISTRIBUTION'};store.draft=null;store.reviews=[];store.revision++
    return {ok:true,versionID:draft.id,state:store.production.state}
   case 'invite':case 'inviteDirect':people.push({id:'p'+writes.length,owner:false,email:q.email,state:'INVITED'});break
   case 'removeTester':case 'removeDirect':people.splice(people.findIndex(x=>x.id===q.tester),1);break
   case 'addBuild':r.builds.push(q.build);break
   case 'removeBuild':r.builds.splice(r.builds.indexOf(q.build),1);break
   case 'link':g.limit=q.limit;g.public=q.enabled;break
   case 'notify':b.autoNotify=q.enabled;break
   case 'renameGroup':g.name=q.groupName;break
   case 'createGroup':{
    const key='new'+writes.length
    groups.push(make(key,q.groupName,q.internalGroup))
    rosters[key]={builds:[],people:[]}
    break
   }
   default:throw Error('Unexpected operation '+q.op)
  }
  return {ok:true}
 }
 const machine={host:'Example Mac',online:true,at:Date.now(),tools:{xcodebuild:'Xcode 27.2',macOS:'27.2'}}
 const project={branch:'main',release:{number:'5',version:'1.0',platform:'IOS'}}
 const index={
  get:()=>({entries:[{id:'local',name:app.name,apple:id,bundle:app.bundle,copies:[{...machine,projects:[project],builds:[]}]}],
   sources:[{...machine,id:'local',count:1,diagnostics:[]}],events:[]}),
  refresh:async()=>{}
 }
 const hub={handle:async d=>d.op==='overview'?{apps:work.apps(),machines:[],jobs:[],reports:[]}:d.op==='records'?{records:[]}:undefined}
 const xcode={get:()=>({version:'27.3',minimum:'26.6'})}
 const server=createServer(config,runner,work,{hub,index,targets,store:xcode,apple}).listen(0,'127.0.0.1')
 await once(server,'listening')
 const origin=config.origin='http://127.0.0.1:'+server.address().port
 const headers={'tailscale-user-login':config.login}
 const request=(route,body,extra={})=>fetch(origin+'/'+route,body?
  {method:'POST',body:JSON.stringify(body),headers:{...headers,origin,'content-type':'application/json',...extra}}:
  {headers:{...headers,...extra}})
 const close=()=>{server.close();fs.rmSync(tmp,{force:true,recursive:true})}
 return {app,origin,headers,request,close,writes,runs,work,rosters,groups,build,group,id,store}
}
