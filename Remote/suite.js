const $=s=>document.querySelector(s)
const el=(tag,value,cls)=>{
 const n=document.createElement(tag)
 if(value!=null)n.textContent=value
 if(cls)n.className=cls
 return n
}
function button(label,tap,cls){
 const b=el('button',label,cls)
 b.onclick=async()=>{
  if(b.disabled||b.hasAttribute('aria-busy'))return
  b.setAttribute('aria-busy','true')
  b.focus({preventScroll:true})
  try{await tap()}catch(e){warn(e.message)}finally{b.removeAttribute('aria-busy')}
 }
 return b
}
function group(...items){const n=el('div',null,'group');n.append(...items);return n}
function img(src,alt){const n=el('img');n.src=src;n.alt=alt;return n}
const symbols={
 People:'M15 20v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2 M8.5 3a4 4 0 1 0 0 8 4 4 0 1 0 0-8 M16 4a4 4 0 0 1 0 7 M17 14a5 5 0 0 1 5 5v1',
 Mail:'M3 5h18v14H3z M3 6l9 7 9-7',
 Flags:'M5 22V3c4-4 10 4 15 0v11c-5 4-11-4-15 0',
 Notes:'M14 4H4v16h16V10 M9 15l1-4L19 2l3 3-9 9z',
 Refresh:'M20 11a8 8 0 0 0-14-5L3 9m0-6v6h6 M4 13a8 8 0 0 0 14 5l3-3m0 6v-6h-6',
 Overview:'M3 3h7v7H3z M14 3h7v7h-7z M3 14h7v7H3z M14 14h7v7h-7z',
 Apps:'M6 5h12q3 0 3 3v10q0 3-3 3H6q-3 0-3-3V8q0-3 3-3Z M7 2h10 M8 13h8 M12 9v8',
 Releases:'M12 16V3 M6 9l6-6 6 6 M3 15v4q0 2 2 2h14q2 0 2-2v-4',
 Store:'M3 9l2-6h14l2 6a3 3 0 0 1-6 0 3 3 0 0 1-6 0 3 3 0 0 1-6 0 M5 12v9h14v-9 M10 21v-6h4v6',
 Branch:'M6 5v14 M6 15c0-5 12-2 12-9 M3 5a3 3 0 1 0 6 0 3 3 0 1 0-6 0 M3 19a3 3 0 1 0 6 0 3 3 0 1 0-6 0 M15 5a3 3 0 1 0 6 0 3 3 0 1 0-6 0',
 Feedback:'M5 4h14q2 0 2 2v10q0 2-2 2H9l-5 4v-4q-1 0-1-2V6q0-2 2-2Z M8 9h8 M8 13h5',
 Lab:'M9 3h6 M10 3v7L4 19q-1 2 2 2h12q3 0 2-2l-6-9V3 M8 15h8',
 Agents:'M5 7h14q2 0 2 2v9q0 2-2 2H5q-2 0-2-2V9q0-2 2-2Z M12 7V3 M10 3h4 M8 12v3 M16 12v3',
 Machines:'M4 4h16q2 0 2 2v9q0 2-2 2H4q-2 0-2-2V6q0-2 2-2Z M12 17v4 M7 21h10',
 Channels:'M2 6h4q3 0 5 4l2 4q2 4 5 4h4 M2 18h4q2 0 4-3 M14 9q2-3 4-3h4 M19 3l3 3-3 3 M19 15l3 3-3 3',
 Activity:'M2 12h5l3-9 4 18 3-9h5',
 Active:'M2 12h5l3-9 4 18 3-9h5'
}
function symbol(key){
 const ns='http://www.w3.org/2000/svg'
 const svg=document.createElementNS(ns,'svg'),path=document.createElementNS(ns,'path')
 svg.setAttribute('viewBox','0 0 24 24')
 svg.setAttribute('aria-hidden','true')
 path.setAttribute('d',symbols[key])
 svg.append(path)
 return svg
}
function row(label,sub,tag,fn,app){
 const b=button('',fn,'row'),s=el('span',label)
 if(app){
  if(app.symbol)b.append(symbol(app.symbol))
  else{
   const fallback=el('i',(app.name||label).trim().slice(0,1).toUpperCase())
   fallback.setAttribute('aria-hidden','true')
   if(app.icon){
    const logo=img('/icon/'+app.icon,'')
    logo.onerror=()=>logo.replaceWith(fallback)
    b.append(logo)
   }else b.append(fallback)
  }
 }
 if(sub)s.append(el('small',sub))
 b.append(s)
 if(tag)b.append(el('b',tag,/^(Live|Online|Verified|Released|prepared|Captured|Match|Checked|Confirmed)$/.test(tag)?'good':/failed|blocked|offline|missing|review|reported|check/i.test(tag)?'warn':''))
 return b
}
let timeout
function warn(message){
 $('#problem').hidden=$('#message').hidden=true
 const t=$(dialog.open?'#problem':'#message')
 t.textContent=message;t.hidden=false;clearTimeout(timeout)
 timeout=setTimeout(()=>t.hidden=true,4300)
}
async function api(op,data={}){
 const r=await fetch('/suite',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({op,...data})})
 if(!r.ok)throw Error(r.status===409?'Unavailable or changed. Refresh and retry.':'Check your Mac and the project configuration.')
 return r.json()
}
const dialog=$('dialog'),page=$('#page'),panel=$('#panel')
const stack=[]
let opener
function close(){
 document.documentElement.classList.remove('native-action')
 stack.length=0
 if(dialog.open)dialog.close()
 if(opener?.isConnected)opener.focus({preventScroll:true})
 opener=null
}
$('#close').onclick=close
function back(){
 if(!stack.length)return close()
 const prev=stack.pop()
 $('#title').textContent=prev.title
 $('#close').textContent=prev.close
 $('#problem').hidden=true
 $('#back').hidden=!stack.length
 panel.replaceChildren(...prev.nodes)
 dialog.scrollTop=prev.scroll
 const field=panel.querySelector('input[role=combobox]')
 ;(field||prev.focus||$('#close')).focus({preventScroll:true})
}
$('#back').onclick=back
dialog.oncancel=e=>{e.preventDefault();if(!$('#back').disabled)back()}
function show(title,...nodes){
 if(dialog.open){
  stack.push({title:$('#title').textContent,close:$('#close').textContent,nodes:[...panel.childNodes],scroll:dialog.scrollTop,focus:document.activeElement})
 }else opener=document.activeElement
 $('#title').textContent=title
 $('#back').hidden=!stack.length
 $('#close').textContent=native&&section==='Releases'?'Releases':'Done'
 $('#problem').hidden=true
 panel.replaceChildren(...nodes)
 if(!dialog.open)dialog.showModal()
 dialog.scrollTop=0
 const focus=document.documentElement.classList.contains('native-action')?$('#title'):$('#close')
 if(focus.id==='title')focus.tabIndex=-1
 focus.focus({preventScroll:true})
}
const params=new URLSearchParams(location.search)
const native=params.has('native')
const sections=[...destinations,'Releases','Lab','Agents','Channels']
let section='Overview',db,selected=params.get('app'),selectedBuild=null,generation=0
const time=at=>at?new Date(at).toLocaleString([], {month:'short',day:'numeric',hour:'numeric',minute:'2-digit'}):'Unknown'
const byID=id=>db.apps.find(a=>a.id===id)
const reports=()=>db.reports.filter(r=>r.triage?.stage!=='Released')
const enabled=()=>db.apps.filter(a=>a.linked)
const add=(...nodes)=>page.append(...nodes)
const heading=t=>el('h2',t)
const note=t=>el('p',t)
const code=t=>el('pre',t)
const primary=(label,fn)=>button(label,fn,'primary')
const work=(a,view='edit')=>location.assign('/work.html?'+new URLSearchParams({app:a?.id||'',view}))
const status=b=>b.expired?'Expired':[b.internalState,b.externalState].includes('IN_BETA_TESTING')?'Live':b.state==='VALID'?'Processed':b.state?.toLowerCase()
function appRow(a,fn=()=>details(a)){
 const b=a.builds[0]
 const u=updateFor(a)
 return row(a.name,b?'Build '+b.number+' · '+b.version+(status(b)==='Live'?' · Live':''):a.bundle,updateNeeded(u)?updateSummary(a):b?audienceText(b):'No builds',fn,a)
}
function choose(list,fn){
 const field=el('input'),results=el('div')
 field.type='search';field.placeholder='Find an app'
 field.oninput=()=>results.replaceChildren(...list.filter(a=>a.name.toLowerCase().includes(field.value.toLowerCase())).map(a=>appRow(a,()=>fn(a))))
 field.oninput();show('Apps',field,results);field.focus()
}
function details(a){
 show(a.name,updateCard(a),...productionRows(a),group(button('Testers & groups',()=>manageAudience(a)),button('Releases',()=>go('Releases',a.id)),
  ...locationLink(a),button('Edit app',()=>work(a)),button('Local builds',()=>work(a,'locations')),...(a.linked?[button('Agents',()=>go('Agents',a.id))]:[])),
  heading('TestFlight'),...a.builds.map(b=>buildRow(a,b)),betaIdentity(a),group(button('Check all builds',()=>betaHistory(a)),betaStop(a)))
}
function buildRow(a,b){
 return row(a.name+' · Build '+b.number,'v'+b.version+' · '+time(b.date)+(status(b)==='Live'?' · Live':''),audienceText(b),()=>betaBuild(a,b),a)
}
function reportRow(r){
  const a=db.apps.find(a=>a.original===r.app||a.name===r.app)
 const t=r.triage||{stage:'Reported',revision:0}
 const title=(a?.name||r.app)+' · Build '+r.build
 return row(title,r.note?.trim().slice(0,95)||'Screenshot · '+time(r.date),t.stage,()=>{
  const text=el('textarea',t.note||'');text.placeholder='Developer note';text.maxLength=4000
  let stage=t.stage
  const options=group()
  function refresh(){
   options.replaceChildren(...['Reported','Reproduced','Fixed','Verified','Released'].map(s=>{
    const b=button(s,()=>{stage=s;refresh()});b.setAttribute('aria-pressed',stage===s);return b
   }))
  }
  refresh()

  show(title,note(r.device+' · '+time(r.date)),el('p',r.note),options,text,
   primary('Save status',async()=>{await api('triage',{id:r.id,stage,note:text.value,revision:t.revision});await go(section)}),
   group(...(a?.linked?[button('Investigate',async()=>{
    const list=await api('actions',{id:a.id})
    task(a,list,list.actions.find(x=>x.id==='investigate'),'Report '+r.id+' · '+r.device+' · Build '+r.build+'\n'+(r.note||'').slice(0,2400))
   })]:[])),
   ...r.images.map(i=>img('/photo/'+i,'Report screenshot')),
   ...(t.history||[]).slice().reverse().map(h=>note(time(h.at)+' · '+h.stage+' '+h.note)))
 },a||{symbol:'Feedback'})
}
function overview(){
 const pending=db.jobs.filter(j=>['Blocked','Failed','Interrupted','Ready for review'].includes(j.status))
 const running=db.jobs.filter(j=>['Queued','Running'].includes(j.status))
 const cards=el('div',null,'metrics')
 const active=()=>{
  const jobs=running.map(jobRow)
  if(db.running)jobs.push(row('Simulator test','Workspace Mac','Running',()=>go('Lab',null),{symbol:'Lab'}))
  if(db.active)jobs.push(row('Release workflow','Workspace Mac','Running',()=>go('Releases',db.apps.find(a=>a.connected)?.id),{symbol:'Releases'}))
  show('Active',...(jobs.length?jobs:[note('No jobs running or queued.')]))
 }
 const online=[...db.machines,...paired()].filter(m=>m.online)
 const metrics=[
  [db.apps.length+localApps().length,'Apps','Apps',()=>go('Apps')],
  [running.length+Number(db.running)+Number(db.active),'Active','Active',active],
  [reports().length,'Reports','Feedback',()=>show('Open reports',...(reports().length?reports().map(reportRow):[note('Inbox clear')]))],
  [online.length+'/'+(db.machines.length+paired().length),'Online','Machines',()=>go('Machines')]
 ]
 for(const [n,label,key,tap] of metrics){
  const b=button(n,tap)
  b.prepend(symbol(key));b.append(el('small',label));cards.append(b)
 }
 add(cards)
 const alerts=[...pending.slice(0,2).map(jobRow),...reports().slice(0,3).map(reportRow)]
 const studio=db.machines.find(m=>['Studio','local'].includes(m.label))
 for(const p of studio?.projects||[]){
  const a=byID(p.id)
  if(!a||!(p.dirty||p.behind||p.ahead))continue
  const counts=[p.dirty&&p.dirty+' edits',p.ahead&&p.ahead+' ahead',p.behind&&p.behind+' behind'].filter(Boolean)
  const info=counts.join(' · ')+' · '+(p.upstream?'cached '+p.upstream:'local')
  alerts.unshift(row(a.name,info,'Compare',()=>compareApp(a,{mode:'upstream'}),a))
 }
 alerts.unshift(...updateAlerts())
 for(const e of inventory().filter(e=>new Set(e.copies.map(c=>c.id)).size>1&&new Set(e.copies.flatMap(c=>c.projects.map(p=>p.head).filter(Boolean))).size>1).slice(0,3)){
  alerts.push(row(e.name,'Different commits across Macs','Compare',()=>copyDetail(e),e))
 }
 page.className='overview'
 const left=el('section'),right=el('section')
 if(alerts.length)left.append(heading('Needs attention'),...alerts)
 if(running.length)left.append(heading('In progress'),...running.map(jobRow))
 const latest=db.apps.flatMap(a=>a.builds.slice(0,1).map(b=>({a,b}))).sort((x,y)=>Date.parse(y.b.date)-Date.parse(x.b.date))
 if(!latest.length)right.append(heading('On your Macs'),...localApps().slice(0,5).map(copyRow),button('View all apps',()=>go('Apps')))
 else right.append(heading('Recent TestFlight builds'),...latest.slice(0,5).map(({a,b})=>buildRow(a,b)))
 const fleet=el('section')
 if(!db.apps.length)left.append(heading('Get started'),row('Find apps on this Mac','Projects, archives and simulator builds','Scan',async()=>{await api('discover');await go('Apps')},{symbol:'Apps'}),row('Connect another Mac','Sync inventory on your private network','Pair',inviteMac,{symbol:'Machines'}))
 for(const m of db.machines){
  if(m.online&&m.freeGB!=null&&m.freeGB<20)left.append(row(machineName(m)+' · Low storage',m.freeGB+' GB free','Inspect',()=>go('Machines')))
 }
 fleet.append(heading('Machines'),...db.machines.map(machineRow),...paired().map(peerRow),button('Manage connections',()=>go('Machines')))
 add(left,right,fleet)
}
function tasksFor(a,list){
 return list.actions.map(t=>button(t.name,()=>task(a,list,t)))
}
function task(a,list,t,brief=''){
 if(!t)return warn('Refresh actions and try again.')
 if(!t.trusted)return show(t.name,note('Review on the workspace Mac to enable'),code('node Remote/actions.mjs trust '+a.id+' '+t.id+' '+list.head))
 const text=el('textarea',brief),schedule=el('input')
 const prompts={investigate:'What should we investigate?',fix:'What needs fixing?',review:'What should we review?',verify:'What should we verify?',rename:'What is the new display name?',rebrand:'Which branding should change?',compare:'Which revisions should we compare?',optimize:'What should we measure?',prepare:'What should this release include?'}
 const script=t.kind==='script'
 text.placeholder=prompts[t.id]||'What should change?'
 text.setAttribute('aria-label',text.placeholder)
 text.rows=4;text.maxLength=3000
 schedule.type='datetime-local';schedule.setAttribute('aria-label','Schedule')
 const run=primary('Run now',async()=>{
  if(!script&&!text.value.trim())return text.focus()
  if(!schedule.validity.valid||schedule.value&&!(Date.parse(schedule.value)>Date.now()))return warn('Choose a future time.')
  await api('queue',{id:a.id,task:t.id,head:list.head,confirmed:true,brief:text.value.trim(),scheduledAt:schedule.value?Date.parse(schedule.value):undefined})
  await go('Agents',a.id)
 })
 function validate(){
  run.textContent=schedule.value?'Schedule':'Run now'
  run.disabled=!script&&!text.value.trim()
 }
 text.oninput=schedule.oninput=validate;validate()
 show(t.name,note(a.name+' · '+list.head.slice(0,9)+' · Workspace Mac'),note(script?'Approved local script':'Codex · Separate checkout'),...(script?[code(t.run)]:[text]),note('Schedule (optional)'),schedule,run)
 $('#close').textContent='Cancel'
}
async function project(a,seq){
 const agents=section==='Agents'
 const list=agents?enabled():db.apps
 if(agents&&a&&!a.linked)return add(row(a.name,'No linked repository','Switch',()=>choose(list,x=>go(section,x.id)),a))
 if(!a||!list.includes(a))a=list[0]
 if(!a)return add(note('No linked repositories'))
 selected=a.id
 add(row(a.name,a.bundle,'Switch',()=>choose(list,x=>go(section,x.id)),a))
 if(agents){
  const tasks=await api('actions',{id:a.id})
  if(seq!==generation)return
  if(tasks.warning)add(note(tasks.warning))
  add(heading('Actions'),group(...tasksFor(a,tasks)),heading('Activity · All apps'),...db.jobs.map(jobRow))
  if(!db.jobs.length)add(note('No jobs yet'))
  return
 }
 add(updateCard(a),...productionRows(a),group(button('Manage app',()=>details(a)),button('Testers & groups',()=>manageAudience(a)),...locationLink(a),button('Check all builds',()=>betaHistory(a))),heading('TestFlight'),...a.builds.slice(0,3).map(b=>buildRow(a,b)))
 if(!a.builds.length)add(note('No builds yet'))
 if(a.builds.length>3)add(button('More builds',()=>betaHistory(a)))
 const workers=db.machines.filter(m=>m.online&&m.projects?.some(p=>p.id===a.id&&p.simulator))
 if(workers.length)add(heading('Simulator build'),group(...workers.map(m=>button(machineName(m),()=>{
  const head=m.projects.find(p=>p.id===a.id).head
  show(a.name,note('Unsigned · '+machineName(m)+' · '+head.slice(0,9)),primary('Build on '+machineName(m),async()=>{
   await api('build',{id:a.id,label:m.label,head,confirmed:true});await go('Agents',a.id)
  }))
 }))))
 if(a.linked)add(heading('Compare'),group(button('Upstream → Local',()=>compareApp(a,{mode:'upstream'})),button('Last commit',()=>compareApp(a,{mode:'previous'}))))
 const {records}=await api('records',{id:a.id})
 if(seq!==generation)return
 const builds=[...new Set(records.filter(r=>r.mode!=='dry-run').map(r=>r.build))].sort((a,b)=>Number(b)-Number(a))
 if(a.linked&&builds.length>1)add(group(...builds.slice(1).map(base=>button(base+' → '+builds[0],()=>compareApp(a,{mode:'builds',base,head:builds[0]})))))
 if(records.length)add(heading('Archive evidence'),...records.map(r=>row('v'+r.version+' · Build '+r.build,(r.mode?r.mode+' · ':'')+r.machine+' · '+r.source+' commit '+r.head.slice(0,8),r.checks.length+' checks',()=>show('Build '+r.build,note('Source · '+r.source),code(r.head),code(r.checks.map(c=>(c.ok?'✓ ':'× ')+c.name).join('\n')),machineFacts([['Product',r.artifact.name],['Size',(r.artifact.bytes/1048576).toFixed(1)+' MB'],['Xcode',r.artifact.xcode],['SDK',r.artifact.sdk]]),button('Executable hash',()=>show('SHA-256',code(r.artifact.binarySHA256))),...(r.notes?[note(r.notes)]:[])))))

}
function route(replace){
 const url=new URL(location.href)
 const q=url.searchParams
 for(const k of ['view','search','app','build','version','manage','date','platform'])q.delete(k)
 q.set('view',section.toLowerCase())
 if(selected)q.set('app',selected)
 if(section==='Lab'&&selectedBuild){
  q.set('build',selectedBuild.number)
  q.set('version',selectedBuild.version)
 }
 if(url.href!==location.href)history[replace?'replaceState':'pushState']({},'',url)
}
async function go(target,id=selected,_reserved=null,build=null,replace=false){
 close();selected=id;selectedBuild=build
 const seq=++generation
 section=sections.includes(target)?target:'Overview'
 $('h1').textContent=workspaceTitle(section)
 document.title='TestFleet · '+section
 for(const b of document.querySelectorAll('nav button'))b.setAttribute('aria-pressed',b.dataset.view===({'Releases':'Apps','Lab':'Activity','Agents':'Activity','Channels':'Activity'}[section]||section))
 page.className='';page.replaceChildren(note('Loading…'))
 try{
  const next=await api('overview')
  if(generation!==seq)return
  db=next;page.replaceChildren()
  if(selected&&!byID(selected)&&['Lab','Releases','Agents'].includes(section)){
   add(note('App unavailable'),button('Show all apps',()=>go('Apps',null)))
   return
  }
  if(!selected&&['Agents','Releases'].includes(section))selected=enabled()[0]?.id
  route(replace)
  if(section==='Overview')overview()
  if(section==='Apps')appList()
  if(section==='Activity')activity()
  if(section==='Feedback'){
   add(...db.reports.map(reportRow))
   if(!db.reports.length)add(note('Inbox clear'))
  }
  if(section==='Machines'){fleetSetup();renderMachines()}
  if(section==='Lab')await lab(seq)
  if(section==='Agents'||section==='Releases')await project(byID(id)||enabled()[0],seq)
  if(section==='Channels'){
   const {targets}=await api('targets')
   if(generation!==seq)return
   add(row('TestFlight',db.apps.length+' apps','Releases',()=>go('Releases')),heading('Local preflight'),
    ...targets.map(t=>row(t.name,t.platform+' · '+t.channel+' · '+t.version,t.status,()=>show(t.name,code(t.detail)))))
   if(!targets.length)add(note('No registered artifacts'))
  }
 }catch(e){if(seq===generation)add(note(e.message))}
}
$('nav').append(...destinations.map(s=>{
 const b=button(workspaceTitle(s),()=>go(s));b.dataset.view=s
 b.prepend(symbol(s))
 return b
}))
$('#home').onclick=()=>go('Overview')
$('#search').onclick=search
const revision=$('meta[name=ui-revision]')?.content
async function checkUpdate(){
 if(!revision||document.hidden||dialog.open)return false
 try{
  const response=await fetch('/suite-version',{cache:'no-store'})
  const current=response.ok&&(await response.json()).revision
  if(current&&current!==revision&&!dialog.open&&!document.hidden){
   location.reload()
   return true
  }
 }catch{}
 return false
}
$('#refresh').onclick=async()=>{
 if(!await checkUpdate()&&!dialog.open)await go(section,selected,null,selectedBuild,true)
}
window.addEventListener('focus',checkUpdate)
document.addEventListener('visibilitychange',checkUpdate)
document.onkeydown=e=>{if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==='k'&&!dialog.open){e.preventDefault();search()}}
function restore(){
 const q=new URLSearchParams(location.search)
 const target=sections.find(s=>s.toLowerCase()===q.get('view'))||'Overview'
 const build=target==='Lab'&&q.get('app')&&q.get('build')?{number:q.get('build'),version:q.get('version')||''}:null
 return go(target,q.get('app'),null,build,true)
}
window.onpopstate=restore
restore().then(()=>{if(params.has('search'))search();else if(db&&params.has('manage'))betaRoute(params).catch(e=>warn(e.message))})
