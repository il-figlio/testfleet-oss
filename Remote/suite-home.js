const destinations=['Overview','Apps','Activity','Feedback','Machines']
const workspaceTitle=s=>s==='Overview'?'Home':s
const inventory=()=>db.catalog?.entries||[]
const localApps=()=>inventory().filter(e=>!e.apple)
const sources=()=>db.catalog?.sources||[]
const paired=()=>sources().filter(s=>s.id!=='local')
function copyRow(e){
 const machines=new Set(e.copies.map(c=>c.id)).size
 const builds=e.copies.reduce((n,c)=>n+c.builds.length,0)
 return row(e.name,e.bundle||'Unidentified project',machines+' Mac'+(machines===1?'':'s')+' · '+builds+' build'+(builds===1?'':'s'),()=>copyDetail(e),e)
}
function copyDetail(e){
 const nodes=[note([e.bundle,e.team].filter(Boolean).join(' · '))]
 if(e.apple)nodes.push(primary('Open TestFlight builds',()=>details(byID(e.apple))))
 const revisions=new Set(e.copies.flatMap(c=>c.projects.map(p=>p.head).filter(Boolean)))
 if(revisions.size>1)nodes.push(heading('Different revisions'),note('Compare commits before choosing a build.'))
 for(const c of e.copies){
  nodes.push(heading(c.host),note(machineSeen(c)))
  for(const p of c.projects){
   nodes.push(row(p.branch||'Project',[p.release?versionLabel(p.release):'',p.head?.slice(0,8),p.dirty!=null?p.dirty+' local edits':'',p.behind?p.behind+' behind':'',p.ahead?p.ahead+' ahead':''].filter(Boolean).join(' · '),'Source',()=>{
    show(c.host,machineFacts([['Branch',p.branch],['Commit',p.head],['Local edits',p.dirty],['Ahead',p.ahead],['Behind',p.behind]]),note('Compared with the last fetched branch.'))
   }))
  }
  for(const b of c.builds){
   const purpose=b.purpose==='dry-run'?'Dry run':b.purpose==='staging'?'Working copy':''
   nodes.push(row('Build '+(b.number||'unknown'),[b.version,b.platform,time(b.date)].filter(Boolean).join(' · '),purpose||b.kind,()=>show(e.name,machineFacts([['Mac',c.host],['Type',[purpose,b.kind].filter(Boolean).join(' · ')],['Build',b.number],['Version',b.version],['Platform',b.platform],['Date',time(b.date)]]),note('Open TestFleet on '+c.host+' to reveal the file.'))))
  }
  if(!c.builds.length)nodes.push(note('No builds found on this Mac.'))
 }
 show(e.name,...nodes)
}
function locationLink(a){
 const e=inventory().find(e=>e.apple===a.id)
 return e?[button('On my Macs',()=>copyDetail(e))]:[]
}
function scanButton(){
 const b=button('Scan workspace Mac',async()=>{
  b.textContent='Scanning…'
  try{await api('discover');if(b.isConnected)await go(section,selected,null,null,true)}
  finally{b.textContent='Scan this Mac'}
 })
 return b
}
function appList(){
 const filter=el('input'),results=el('div')
 filter.type='search';filter.placeholder='Find by name or bundle ID'
 filter.setAttribute('aria-label',filter.placeholder)
 function draw(){
  const matches=a=>[a.name,a.bundle,a.original].some(x=>x?.toLowerCase().includes(filter.value.trim().toLowerCase()))
  const apple=db.apps.filter(matches),found=localApps().filter(matches)
  results.replaceChildren()
  if(apple.length)results.append(heading('TestFlight · '+apple.length),...apple.map(a=>appRow(a)))
  if(found.length)results.append(heading('On your Macs · '+found.length),...found.map(copyRow))
  if(!apple.length&&!found.length)results.append(note(filter.value?'No matches':'Scan your Mac or choose a project folder in the Mac app.'))
 }
 filter.oninput=draw;draw()
 add(filter,...shippingEntry(),...productionEntry(),results,scanButton())
}
async function pairRequest(data){
 const r=await fetch('/pair',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(data)})
 if(!r.ok)throw Error('Could not update pairing. Check the private connection.')
 return r.json()
}
async function inviteMac(){
 const t=await pairRequest({op:'invite'})
 show('Connect another Mac',note('On the other Mac, open TestFleet → Machines → Join a workspace.'),heading('Workspace address'),code(t.origin),heading('One-time code'),code(t.code),note('Expires in five minutes. Only project, build and machine details are shared. Source stays on the Mac. Pairing does not grant build permissions.'),primary('Check connection',()=>go('Machines')))
}
function peerRow(s){
 return row(s.host,machineSeen(s),s.online?'Online':'Offline',()=>{
  const entries=inventory().filter(e=>e.copies.some(c=>c.id===s.id))
  show(s.host,note('Inventory only · '+machineSeen(s)),machineFacts([...Object.entries(s.tools||{}),['Free space',s.freeGB!=null?s.freeGB+' GB':null]]),
   button('Disconnect…',()=>show('Disconnect '+s.host+'?',note('Remove this inventory and stop future syncs. Files on the Mac stay in place.'),group(button('Cancel',back),button('Disconnect',async()=>{await pairRequest({op:'revoke',id:s.id});await go('Machines')},'beta-danger')))),
   ...entries.map(copyRow))
 },{symbol:'Machines'})
}
function fleetSetup(){
 add(group(button('Connect a Mac',inviteMac),scanButton(),button('Connect iPhone',()=>show('Connect iPhone',note('Open this address on your private network, or enter it in TestFleet on your phone.'),code(location.origin+'/suite.html')))))
 if(db.catalog?.issue)add(note(db.catalog.issue))
 for(const s of sources().filter(x=>x.id==='local')){
  add(row(s.host+' · Workspace Mac',s.count+' apps · '+machineSeen(s),'Inventory',()=>show(s.host,...inventory().filter(e=>e.copies.some(c=>c.id===s.id)).map(copyRow))))
  if(s.truncated)add(note('Partial scan. Choose a smaller folder on this Mac.'))
  for(const d of s.diagnostics||[])add(note(d))
 }
 if(paired().length)add(heading('Connected Macs'),...paired().map(peerRow))
 const behind=db.xcodes?.filter(m=>m.behind)||[]
 if(behind.length)add(heading('Xcode versions'),...behind.map(xcodeRow))
 add(heading('Build tools'))
}
function activity(){
 const events=(db.catalog?.events||[]).map(e=>{
  const a=byID(e.appId)
  const label=audienceActions[e.action]||e.action
  return {at:e.at,draw:()=>row(label,[a?.name,e.build?'Build '+e.build:null,e.source,time(e.at)].filter(Boolean).join(' · '),e.status,
   ()=>show(label,machineFacts([['Source',e.source],['App',a?.name||e.appId],['Build',e.build],['Result',e.status],['Time',time(e.at)]]),
    ...(a?[button('Open app',()=>details(a))]:[]),...(a?.canRelease&&e.source==='Release'?[primary('Release activity',()=>releaseProgress(a))]:[])),a)}
 })
 const list=[...events,...db.jobs.map(j=>({at:j.at,draw:()=>jobRow(j)}))].sort((a,b)=>b.at-a.at)
 if(!db.inventoryOnly)add(group(button('Simulator lab',()=>go('Lab')),button('Release channels',()=>go('Channels')),...(enabled().length?[button('Agents',()=>go('Agents',enabled()[0].id))]:[])))
 if(db.running||db.active)add(note(db.active?'Release in progress':'Simulator running'))
 if(!list.length)add(note('Builds and automation will appear here.'))
 add(...list.map(x=>x.draw()))
}
