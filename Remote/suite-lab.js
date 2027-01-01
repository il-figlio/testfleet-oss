// Shared by the Mac sheet and the phone dashboard. Only a confirmed device
// choice submits a run. Never fall back to another app when a build is absent.
function labVerdict(run){
 const checks=run.assertions||[]
 const failed=checks.filter(c=>c.ok!==true).length
 if(run.status==='Running')return ['Running','']
 if(failed)return [failed+' failed','warn']
 if(run.status!=='Captured')return [run.status||'Unknown','warn']
 if(!checks.length)return ['Capture only','neutral']
 return [checks.length+'/'+checks.length+' passed','good']
}
function labTitle(build,previous){
 return previous?'Upgrade · Build '+previous+' → '+build:'Clean install · Build '+build
}
function runDetails(run){
 const app=db.apps.find(a=>a.bundle===run.bundle)
 const items=[heading(labTitle(run.build,run.previous)),note(run.device+' · '+run.runtime+' · '+time(run.at))]
 const [label,tone]=labVerdict(run)
 items.push(el('strong',label,'lab-verdict '+tone))
 if(run.error)items.push(note(run.error))
 if(run.documentsRetained)items.push(note('Documents retained'))
 for(const test of run.assertions||[])items.push(note((test.ok===true?'✓ ':'× ')+test.name))
 if(run.changedPercent!=null)items.push(note(run.changedPercent+'% pixels changed · Compare matching screens'))
 for(const path of run.shots){
  const key=path.split('.')[0],m=run.metrics[key]
  items.push(heading(key==='before'?'Build '+run.previous:key==='after'?'Build '+run.build:'Difference'))
  if(m)items.push(note('Launch command '+m.launchCommandMs+' ms · RSS '+(m.rssKB?Math.round(m.rssKB/1024)+' MB':'unknown')+' · App '+(m.appBytes/1048576).toFixed(1)+' MB'))
  items.push(img('/lab/'+run.id+'/'+path,key))
 }
 if(run.status==='Running'){
  const shot=el('div')
  items.push(button('Refresh preview',async()=>{
   await api('preview',{id:run.id})
   shot.replaceChildren(img('/lab/'+run.id+'/preview.png','Simulator'))
  }),shot)
 }
 show((app?.name||run.bundle)+(run.version?' · '+run.version:''),...items)
}

function labPicker(l,app,x,previous){
 const types=l.types
 const recent=l.runs.map(r=>r.device).filter(d=>types.includes(d))
 const favorites=new Set()
 try{
  const stored=JSON.parse(localStorage.getItem('labFavorites'))
  if(Array.isArray(stored))for(const d of stored)if(types.includes(d))favorites.add(d)
 }catch{} // A private WebView may have storage disabled.
 const quick=[...new Set([...favorites,...recent,'iPhone 17 Pro','iPhone Duo',types.find(t=>t.startsWith('iPad')),...types])].filter(t=>types.includes(t)).slice(0,5)
 const devices=new Set(quick.slice(0,1))
 const picker=el('div',null,'lab-picker'),tabs=group(),grid=el('div',null,'lab-grid')
 const footer=el('div',null,'lab-footer'),message=note('')
 message.setAttribute('role','status')
 const run=primary('',async()=>{
  if(!devices.size||locked)return
  locked=true
  for(const btn of picker.querySelectorAll('button'))btn.disabled=true
  message.textContent='Starting on your Mac…'
  try{
   await api('run',{id:app.id,build:x.build,version:x.version,previous,devices:[...devices],confirmed:true})
   if(picker.isConnected&&dialog.open)await go('Lab',app.id,null,{number:x.build,version:x.version})
  }catch{
   locked=false
   for(const btn of picker.querySelectorAll('button'))btn.disabled=false
   message.textContent='Could not start. Refresh Lab and check your Mac.'
  }
 })
 let locked=false,filter='Quick picks'
 function update(){
  run.disabled=!devices.size||locked
  run.textContent=!devices.size?'Select a device':devices.size===1?'Run on '+[...devices][0]:'Run on '+devices.size+' devices'
  message.textContent=devices.size>1?[...devices].join(' · '):'Workspace Mac · '+l.runtime
 }
 function draw(){
  for(const b of tabs.children)b.setAttribute('aria-pressed',b.textContent===filter)
  const visible=filter==='Quick picks'?quick:types.filter(d=>d.startsWith(filter))
  grid.replaceChildren(...visible.map(d=>{
   const device=button(d,()=>{
    if(devices.has(d))devices.delete(d)
    else if(devices.size<5)devices.add(d)
    else{message.textContent='Select up to five devices.';return}
    device.setAttribute('aria-pressed',devices.has(d))
    update()
   })
   device.setAttribute('aria-pressed',devices.has(d))
   const star=button('',()=>{
    if(favorites.has(d))favorites.delete(d)
    else if(favorites.size<5)favorites.add(d)
    else{message.textContent='Save up to five favorites.';return}
    try{localStorage.setItem('labFavorites',JSON.stringify([...favorites]))}catch{}
    quick.splice(0,quick.length,...[...new Set([...favorites,...quick,...types])].slice(0,5))
    mark()
   })
   function mark(){
    star.textContent=favorites.has(d)?'★':'☆'
    star.setAttribute('aria-label','Favorite '+d)
    star.setAttribute('aria-pressed',favorites.has(d))
   }
   mark()
   return group(device,star)
  }))
 }
 for(const family of ['Quick picks','iPhone','iPad']){
  if(family==='Quick picks'||types.some(t=>t.startsWith(family)))tabs.append(button(family,()=>{filter=family;draw()}))
 }
 draw();update()
 footer.append(message,run)
 picker.append(tabs,grid,footer)
 show(app.name+(x.version?' · '+x.version:''),heading(labTitle(x.build,previous)),picker)
 $('#close').textContent='Cancel'
}

async function lab(seq){
 const l=await api('lab')
 if(seq!==generation)return
 const app=selected?byID(selected):null
 const target=selectedBuild?.number??selectedBuild?.build
 const version=selectedBuild?.version
 const showAll=button('Show all apps',()=>go('Lab',null,null,null))
 if((selected||selectedBuild)&&!app){
  add(note('Selected app unavailable'),showAll)
  return
 }
 if(app){
  const label=[version,target?'Build '+target:'All builds'].filter(Boolean).join(' · ')
  add(row(app.name,label,'Releases',()=>go('Releases',app.id),app),
   group(...(target?[button('All builds',()=>go('Lab',app.id,null,null))]:[]),showAll))
 }
 if(!target&&!app&&l.peach?.recent.length){
  const {recent,reused,estimated}=l.peach
  add(heading('Peach previews'),note(reused+' previews reused · ~'+estimated+'s build time avoided · Cloud cost unknown'))
  for(const r of recent.slice(0,3)){
   const label=r.event.split(' · ')[0]+' · '+r.sha.slice(0,7)
   const detail=r.status==='Ready'?r.seconds+'s · '+r.macCPU+' CPU s · '+(r.uploadBytes==null?'Upload unmeasured':Math.round(r.uploadBytes/1024)+' KiB'):r.stage
   if(r.url)add(row(label,detail+' · '+time(r.at),r.status==='Reused'?'Reused':'Open',()=>window.location.assign(r.url)))
   else add(note(label+' · '+r.status+' · '+detail))
  }
  add(note('UI preview only · Verify device features on hardware'))
 }
 if(l.running)add(note('Running on your Mac…'))
 if(!app&&l.lastError)add(note(l.lastError))
 // Baselines may have older versions. Only the destination must match both
 // the selected build and version. Historical runs may predate version tracking.
 const scope=x=>!app||x.bundle===app.bundle
 const matches=x=>scope(x)&&(!target||String(x.build)===String(target))
 const catalog=l.apps.filter(scope)
 const apps=catalog.filter(x=>catalog.filter(y=>x.bundle===y.bundle&&x.build===y.build).length===1)
  .sort((a,b)=>Number(b.build)-Number(a.build))
 const targets=apps.filter(x=>matches(x)&&(!version||version===x.version))
 const options=[]
 for(const x of targets){
  const a=app||db.apps.find(a=>a.bundle===x.bundle)
  if(!a)continue
  function plan(previous){
   const title=labTitle(x.build,previous)
   const b=row(app?title:a.name,app?(x.version?'Version '+x.version:''):title,'Test',()=>labPicker(l,a,x,previous),app?null:a)
   b.disabled=l.running||!l.types.length||!x.version
   options.push(b)
  }
  plan()
  for(const prev of apps){
   if(prev.bundle===x.bundle&&Number(prev.build)<Number(x.build))plan(prev.build)
  }
 }
 if(options.length){
  add(heading('Tests · '+(l.runtime||'No iOS runtime')),...options)
  if(!l.types.length)add(note('Install an iOS simulator runtime on your Mac.'))
 }else{
  add(heading('No matching simulator build'),button('How to register on your Mac',()=>{
   const number=target?.build||'<build>'
   show('Register a simulator build',note('On your Mac, copy the reviewed iOS Simulator .app into this folder, then refresh Lab.'),
    code('~/Library/Application Support/TestFleet/Remote/Simulators/'+number+'/'),
    ...(app?[note(app.bundle)]:[]),note('TestFlight IPAs run on devices only.'))
  }))
 }
 const runs=l.runs.filter(r=>matches(r)&&(!version||(r.version?r.version===version:targets.length>0))&&!r.report)
 if(runs.length)add(heading('Results'),...runs.map(r=>{
  const a=db.apps.find(a=>a.bundle===r.bundle)
  const [label,tone]=labVerdict(r)
  const title=(app?'':(a?.name||r.bundle)+' · ')+labTitle(r.build,r.previous)
  const b=row(title,r.device+' · '+time(r.at)+(version&&!r.version?' · Version unrecorded':''),label,()=>runDetails(r),app?null:a)
  if(tone)b.querySelector('b').classList.add(tone)
  return b
 }))
 if(!app)add(heading('Simulators'),...l.devices.map(d=>row(d.name,d.runtime,d.state,()=>show(d.name,note(d.state+' · '+d.runtime)))))
}
