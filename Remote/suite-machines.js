// These presentation helpers are shared with Changes & Macs. Rex labels are
// routing identifiers and can describe a different computer than their name.
function machineName(m){
 const host=m.host?.toLowerCase()
 if(m.label==='local')return m.host||'This Mac'
 return m.host||m.label
}
function machineSeen(m){
 if(!m.at)return 'Never synced'
 const elapsed=Math.max(0,Date.now()-m.at)
 const age=elapsed<60000?'just now':elapsed<3600000?Math.floor(elapsed/60000)+'m ago':
  elapsed<86400000?Math.floor(elapsed/3600000)+'h ago':Math.floor(elapsed/86400000)+'d ago'
 return (m.online?'Synced ':'Last seen ')+age
}
function machineSummary(m){
 return [m.tools?.xcodebuild,m.freeGB!=null?m.freeGB+' GB free':'',machineSeen(m)].filter(Boolean).join(' · ')
}
function newestBuild(a,b){
 const descending=(x,y)=>String(y).localeCompare(String(x),undefined,{numeric:true})
 return descending(a.version,b.version)||descending(a.number,b.number)
}
function machineFacts(entries){
 const facts=el('dl',null,'machine-facts')
 for(const [label,value] of entries){
  if(value!==undefined&&value!==null&&value!=='')facts.append(el('dt',label),el('dd',value))
 }
 return facts
}
function machineTools(m){
 const tools=Object.entries(m.tools||{}).map(([key,value])=>{
  const label=key==='xcodebuild'?'Xcode':key
  const path=value?.startsWith('/')
  const version=value?.match(/\d+\.\d+(?:\.\d+)?/)?.[0]
  return row(label,'',path?'Path':version||value||'Unknown',()=>show(label,note(machineName(m)),code(value||'Unavailable')))
 })
 show('Tools',note(machineName(m)+' · '+machineSeen(m)),...tools,
  machineFacts([['RAM',m.memoryGB==null?null:m.memoryGB+' GB'],['CPU cores',m.cpuCount],['1 min load',m.load1],
   ['Simulators',m.simulators],['Signing identities',m.signing]]))
}
function machineProject(m,p){
 const app=byID(p.id),title=app?.name||p.id
 const changes=p.dirty==null?'Unavailable':p.dirty===0?'Clean':p.dirty===1?'1 edit':p.dirty+' edits'
 const drift=p.ahead==null?'No upstream data':p.ahead||p.behind?
  [p.ahead&&p.ahead+' ahead',p.behind&&p.behind+' behind'].filter(Boolean).join(' · '):'In sync'
 const worker=!m.online?'Offline':p.simulator?'Commit approved':'No approved commit'
 const summary=[changes,p.upstream?drift+' vs cached '+p.upstream:'',p.simulator?'Simulator approved':''].filter(Boolean)
 return row(title,summary.join(' · '),p.ahead||p.behind?'Review':'Details',()=>{
  const info=machineFacts([['Mac',machineName(m)],['Branch',p.branch],['Local edits',p.dirty],
   ['Cached branch',p.upstream],['Compared',drift],['Simulator build',worker]])
  show(title,info,...(p.head?[button('Commit '+p.head.slice(0,8),()=>show('Commit',note(title),code(p.head)))]:[]),
   ...(app?[primary('View releases',()=>go('Releases',app.id))]:[]))
 },app)
}
function machineProjectList(m){
 return m.projects?.length?m.projects.map(p=>machineProject(m,p)):[note('No registered checkouts')]
}
function machineCopies(m){
 const groups=new Map()
 for(const copy of m.items||[]){
  const app=db.apps.find(a=>a.id===copy.appId||a.bundle&&a.bundle===copy.bundle)
  const key=app?.id||copy.bundle||copy.appId
  if(!groups.has(key))groups.set(key,{app,name:app?.name||key,copies:[]})
  groups.get(key).copies.push(copy)
 }
 return [...groups.values()].sort((a,b)=>a.name.localeCompare(b.name)).map(({app,name,copies})=>{
  copies.sort(newestBuild)
  const latest=copies[0]
  const builds=new Map()
  for(const item of copies){
   const key=item.version+' · Build '+item.number
   if(!builds.has(key))builds.set(key,[])
   builds.get(key).push(item)
  }
  return row(name,latest.version+' · Build '+latest.number,builds.size+(builds.size===1?' build':' builds'),()=>{
   const rows=[...builds].map(([title,items])=>{
    const kinds=[...new Set(items.map(x=>x.kind))].join(' · ')
    return row(title,kinds,'Details',()=>{
     const info=[note(name+' · '+machineName(m)+' · '+machineSeen(m))]
     for(const item of items)info.push(heading(item.kind),...(item.tool?[note('Xcode '+item.tool)]:[]),code(item.path))
     show(title,...info)
     if(app&&items.some(item=>item.kind.startsWith('Simulator')))offerLab(info[0],app,items[0].number,items[0].version)
    })
   })
   show(name,note(machineName(m)+' · '+machineSeen(m)),...rows)
  },app)
 })
}
function machineRow(m){
 const name=machineName(m)
 const target=row(name,machineSummary(m),m.online?'Online':'Offline',()=>{
  const builds=machineCopies(m)
  const identity=['local','Studio'].includes(m.label)||m.host?.toLowerCase()===m.label.toLowerCase()?'':m.host?m.host+' · Rex '+m.label:''
  const check=button('Check repositories',async()=>{
   const result=await api('sources',{label:m.label})
   if(!check.isConnected||!dialog.open)return
   show(name,heading('Projects'),note('Compared with cached branches'),...machineProjectList(result))
  })
  const tools=button('Tools',()=>machineTools(m))
  const availability=m.online?'Online':'Offline'
  const banner=note([availability,machineSeen(m),identity].filter(Boolean).join(' · '))
  banner.className='machine-identity'
  show(name,banner,group(...(db.inventoryOnly?[]:[check]),tools),
   heading('Builds'),...(builds.length?builds:[note(m.at?'No local builds':'No inventory yet')]),
   heading('Projects'),...machineProjectList(m))
 },{symbol:'Machines'})
 target.classList.add('machine-row')
 target.title=[m.host,m.label,m.at?time(m.at):''].filter(Boolean).join(' · ')
 return target
}
function renderMachines(){
 const count=db.machines.filter(m=>m.online).length
 const line=el('div',null,'machine-sync'),state=el('small',count+' of '+db.machines.length+' online')
 const sync=button('Sync Macs',async()=>{
  const before=new Map(db.machines.map(m=>[m.label,m.at]))
  state.textContent='Syncing…'
  try{
   const r=await fetch('/work',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({action:'sync'})})
   if(!r.ok)throw Error()
   for(let attempt=0;attempt<12;attempt++){
    await new Promise(resolve=>setTimeout(resolve,2500))
    if(!line.isConnected)return
    const latest=await api('overview')
    if(!line.isConnected)return
    if(latest.machines.some(m=>m.at!==before.get(m.label))){
     if(dialog.open){state.textContent='Updated · Refresh view';return}
     return go('Machines')
    }
   }
   state.textContent='No new data yet · Refresh view'
  }catch{state.textContent='Couldn’t sync · Try again'}
 })
 line.append(state,sync)
 add(line,...db.machines.map(machineRow))
 if(!db.machines.length)add(note('No Macs synced yet'))
}

// The worker product is separate from the reviewed Lab catalog. Check the
// catalog on demand, never substitute the latest build from the same app.
async function offerLab(anchor,app,build,version){
 const link=note('Checking Lab…')
 anchor.after(link)
 try{
  const lab=await api('lab')
  const matches=lab.apps.filter(a=>a.bundle===app.bundle&&String(a.build)===String(build))
  if(matches.length===1&&version&&matches[0].version===version){
   const target={number:String(build),version}
   link.replaceWith(primary('Open build '+build+' in Lab',()=>go('Lab',app.id,null,target)))
  }else link.textContent='Register this simulator build on your Mac to test it in Lab.'
 }catch{link.textContent='Lab unavailable · Check your Mac'}
}
function jobRow(j){
 const app=byID(j.appId)
 const machine=db.machines.find(m=>j.machine&&(m.label===j.machine||m.host===j.machine))
 const host=machine?machineName(machine):j.machine||'Workspace Mac'
 const simulator=j.name?.startsWith('Simulator build')
 const title=simulator?'Simulator build':j.name
 const name=app?.name||j.appId
 const build=j.build?[(j.version||''),'Build '+j.build].filter(Boolean).join(' · '):''
 const label=simulator?[name,build||title].join(' · '):title
 const sub=[simulator?null:name,host,time(j.scheduledAt||j.at)].filter(Boolean).join(' · ')
 return row(label,sub,j.status,()=>{
  const facts=machineFacts([['App',name],['Build',j.build],['Version',j.version],['Machine',host],['Status',j.status],
   [j.status==='Queued'?'Scheduled':'Created',time(j.scheduledAt||j.at)]])
  const nodes=[facts]
  if(j.brief)nodes.push(heading('Brief'),el('p',j.brief))
  if(simulator&&j.status==='Built'&&!j.build)nodes.push(note('Sync Macs to locate this build.'),button('Machines',()=>go('Machines')))
  if(simulator&&['Blocked','Unknown'].includes(j.status))nodes.push(note(j.result?.split(' · ~/')[0]||'Check the selected Mac.'))
  if(j.result&&!simulator)nodes.push(heading('Result'),el('p',j.result,'machine-output'))
  const info=[...(j.base?[heading('Commit'),code(j.base)]:[])]
  if(simulator&&j.result)info.push(heading('Worker result'),code(j.result))
  if(!simulator||!j.result?.includes(j.id))info.push(heading('Job ID'),code(j.id))
  nodes.push(button('Technical details',()=>show(title,...info)))
  if(j.status==='Queued')nodes.push(button('Cancel job',async()=>{
   await api('cancel',{id:j.appId,job:j.id})
   await go('Agents',j.appId)
  }))
  show(title,...nodes)
  if(simulator&&app&&j.status==='Built'&&j.build)offerLab(facts,app,j.build,j.version)
 },app||{symbol:'Agents'})
}
