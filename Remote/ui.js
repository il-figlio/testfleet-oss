const el=id=>document.getElementById(id)
const text=(id,value)=>{el(id).textContent=value}
const item=(tag,value)=>{const node=document.createElement(tag);node.textContent=value;return node}
async function api(route,data){
 const response=await fetch('/'+route,data?{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(data)}:{})
 if(!response.ok)throw Error(String(response.status))
 return response.json()
}
function viewCard(title,...nodes){
 text('viewerTitle',title)
 el('viewerBody').replaceChildren(...nodes)
 el('viewer').showModal()
 el('viewer').scrollTop=0
}
el('closeViewer').onclick=()=>el('viewer').close()
let active=true,working=false,approval=null,verified='',pending='',lastCheck=0
function controls(){el('ship').disabled=el('dry').disabled=working||active}
function time(value){return new Date(value).toLocaleString(undefined,{month:'short',day:'numeric',hour:'numeric',minute:'2-digit'})}
async function refresh(force=false){
 try{
  const s=await api('status')
  active=s.active
  text('connection','this Mac online');el('connection').className='online'
  if(s.error)text('notice','The remote run stopped. Check TestFleet on this Mac before retrying.')
  const latest=s.records.find(r=>r.mode!=='dry-run'&&r.status==='succeeded')
  el('runs').replaceChildren(...s.records.map(r=>{
    const row=item('button',''),left=item('span',''),dry=r.mode==='dry-run'
    row.className='row'
    left.append(item('strong',(dry?'Dry run':'Ship')+(r.number?' · '+r.version+' ('+r.number+')':'')),item('small',time(r.start)))
    const status=item('span',r.status==='running'?((dry&&r.phase==='upload'?'export':r.phase)+(r.tests&&r.phase==='tests'?' · '+r.tests:'')):r.status==='succeeded'?'Completed':r.status+' · '+r.phase)
    if(!['running','succeeded'].includes(r.status))status.className='bad'
    row.append(left,status)
    row.onclick=()=>viewCard(left.firstChild.textContent,item('p',time(r.start)),item('strong',status.textContent),
     item('p',[r.version,r.commit,r.phase].filter(Boolean).join(' · ')))
    return row
  }))
  if(!latest){text('audience','No verified build');text('check','Review a release to check the owner.');return}
  if((force||verified!==latest.id||Date.now()-lastCheck>120000)&&!pending){
   pending=latest.id;verified=latest.id;lastCheck=Date.now()
   text('audience','Checking access');text('check','Checking TestFlight…');el('check').className=''
   try{
    const result=await api('verify',{})
    if(result.id!==latest.id)throw Error()
    text('audience','Owner only');text('check','1 internal tester · Verified '+time(result.time));el('check').className='ok'
   }catch{text('audience','Unverified');text('check','Could not confirm access with Apple. Refresh to retry.')}
   finally{pending=''}
  }
 }catch{active=true;text('connection','this Mac offline');el('connection').className='';text('audience','Offline');verified='';text('check','Check Tailscale and refresh.')}
 finally{controls()}
}
async function review(action){
 working=true;controls();text('notice','Checking the release with Apple…')
 try{
  const p=await api('review',{action})
  const ship=action==='ship'
  text('title',ship?'Ship build '+p.number+'?':'Test build '+p.number+'?')
  el('facts').replaceChildren(...Object.entries({App:p.name,Version:p.version,Branch:p.branch,Commit:p.commit.slice(0,12),Group:p.group}).map(([key,value])=>{
    const row=item('div','');row.append(item('dt',key),item('dd',value));return row
  }))
  text('effect',ship?'this Mac will run tests, sign the app and upload it to TestFlight for you only. The upload cannot be undone.':'this Mac will run tests, sign the app and export a local IPA without uploading.')
  text('confirm',ship?'Ship to me only':'Start dry run')
  approval={action,token:p.token}
  text('notice','');el('sheet').showModal()
 }catch{text('notice','Review blocked. Check the owner group, tests and source on this Mac.')}
 finally{working=false;controls()}
}
el('confirm').onclick=async()=>{
 const data=approval;approval=null;el('sheet').close();working=true;controls()
 try{await api('confirm',data);text('notice','')}
 catch{text('notice','Could not confirm the run. Refresh before trying again.')}
 finally{working=false;await refresh()}
}
el('cancel').onclick=()=>el('sheet').close()
el('sheet').onclose=()=>{approval=null}
el('ship').onclick=()=>review('ship')
el('dry').onclick=()=>review('dry-run')
el('refresh').onclick=()=>refresh(true)
document.addEventListener('visibilitychange',()=>{if(!document.hidden)refresh(true)})
async function loop(){if(!document.hidden)await refresh();setTimeout(loop,active?3000:15000)}
loop()

let lastInbox=''
async function feedback(){
 try{
  const {reports,apple}=await api('feedback')
  text('count',reports.length)
  text('sources',apple)
  if(lastInbox===JSON.stringify(reports))return
  lastInbox=JSON.stringify(reports)
  const cards=reports.map(r=>{
   const card=item('button',''),copy=item('span','')
   const title=r.app+' · Build '+r.build
   copy.append(item('strong',title),item('small',r.source+' · '+time(r.date)),item('span',r.note||'Screenshot'))
   card.append(copy)
   if(r.save)card.append(item('b','Save'))
   card.onclick=()=>{
    const content=item('div','')
    content.append(item('small',r.device+' · '+time(r.date)+' · '+r.id.slice(0,8).toUpperCase()),item('p',r.note))
    showReport(r,content)
    viewCard(title,content)
   }
   return card
  })
  el('feedback').replaceChildren(...(cards.length?cards:[item('p','No feedback yet')]))
 }catch{text('sources','Inbox unavailable')}
}
function showReport(r,card){
   for(const name of r.images){
    const img=document.createElement('img')
    img.alt='Reported screen'
    img.loading='lazy'
    img.src='/photo/'+encodeURIComponent(name)
    card.append(img)
   }
 }
el('sync').onclick=feedback
feedback()
setInterval(feedback,30000)

const main=document.querySelector('main')
let portfolio=[], current=null, list=[]
function pane(name){
 main.dataset.pane=name
 el('messages').hidden=name!=='feedback'
 el('feedbackTab').classList.toggle('selected',name==='feedback')
}
function setDetail(b,index){
 for(const [i,row] of [...el('builds').children].entries())row.classList.toggle('chosen',i===index)
 const app=b.app
 el("editApp").onclick=()=>openWork(app.id)
 text('releaseTitle',app.name)
 const live=!b.expired&&[b.internalState,b.externalState].includes('IN_BETA_TESTING')
 const status=b.expired?'Expired':live?'Live on TestFlight':b.state
 const card=item('button',''),title=item('span','Build '+b.number),badge=item('span',status)
 const manage=action=>location.assign('/suite.html?'+new URLSearchParams({view:'releases',manage:action,app:app.id,build:b.number,version:b.version,date:b.date,platform:b.platform}))
 title.className='headline';card.onclick=()=>manage('build')
 badge.className=live?'live':'badge'
 title.append(badge)
 const facts=item('dl','')
 for(const [key,value] of Object.entries({Uploaded:time(b.date),Processing:b.expired?'Expired':b.state,Internal:b.internalState,External:b.externalState})){
  const line=item('div','')
  line.append(item('dt',key),item('dd',({IN_BETA_TESTING:'Live',VALID:'Valid'})[value]||value.replaceAll('_',' ')))
  facts.append(line)
 }
 card.append(title,item('p',app.name+'  ·  '+b.version+'  ·  '+b.platform),facts,item('strong','Manage build'))
 el('summary').replaceChildren(card)
 for(const [label,action] of [['What to Test','notes'],['Testers & groups','groups'],['Updates','updates'],['Feature flags','flags'],['Manage app','app'],['Local builds','locations'],['Expire build…','expire']]){
  if(['expire','flags'].includes(action)&&(b.expired||b.state!=='VALID'))continue
  const control=item('button',label)
  control.onclick=()=>action==='locations'?openWork(app.id,action):manage(action)
  control.className='beta-link '+action
  el('summary').append(control)
 }
 el('owner').hidden=!app.connected

 pane('detail')
}
function show(app,open=false){
 current=app
 el("editApp").onclick=()=>openWork(app?.id)
 const apps=app?[app]:portfolio
 list=apps.flatMap(a=>a.builds.map(b=>({...b,app:a}))).filter(b=>app||(!b.expired&&[b.internalState,b.externalState].includes('IN_BETA_TESTING'))).sort((a,b)=>Date.parse(b.date)-Date.parse(a.date))
 text('appTitle',app?.name||'Active')
 const rows=list.map((b,i)=>{
  const row=item('button',''),date=item('small',new Date(b.date).toLocaleDateString(undefined,{month:'short',day:'numeric'}))
  row.append(date,item('strong',app?'Build '+b.number:b.app.name),item('div',b.version+' · '+(app?b.platform:'Build '+b.number)),item('div',b.expired?'Expired':[b.internalState,b.externalState].includes('IN_BETA_TESTING')?'Live':'TestFlight'))
  row.onclick=()=>setDetail(b,i)
  return row
 })
 el('builds').replaceChildren(...rows)
 if(list.length)setDetail(list[0],0)
 else{
  text('releaseTitle',app?.name||'Active')
  text('builds',app?.error?'Apple build lookup unavailable':'No builds yet')
  text('summary','No builds available')
  el('owner').hidden=true
 }
 renderApps()
 pane(open?'history':'apps')
}
function renderApps(){
 const q=el('search').value.trim().toLowerCase()
 const filtered=[...portfolio].sort((a,b)=>Number(b.connected)-Number(a.connected)).filter(a=>a.name.toLowerCase().includes(q)||a.builds.some(b=>(b.version+' '+b.number).includes(q)))
 text('appTotal','Apps · '+filtered.length)
 el('apps').replaceChildren(...filtered.map(a=>{
  const row=item('button',''),icon=item('i',a.name.slice(0,1).toUpperCase())

  if(a.icon){const img=item('img','');img.src='/icon/'+a.icon;img.alt='';icon.replaceChildren(img)}
  row.append(icon,item('span',a.name))
  row.classList.toggle('selected',a.id===current?.id)
  row.onclick=()=>show(a,true)
  return row
 }))
}
el('search').oninput=renderApps
el('activeTab').onclick=()=>show(null,true)
el('feedbackTab').onclick=()=>{pane('feedback');feedback()}
el('backApps').onclick=el('backInbox').onclick=()=>pane('apps')
el('backBuilds').onclick=()=>pane('history')
async function catalog(){
 try{
  const apps=await api('apps')
  if(JSON.stringify(apps)!==JSON.stringify(portfolio)){
   const prior=main.dataset.pane,first=!portfolio.length
   portfolio=apps
   show(first?apps.find(a=>a.connected):apps.find(a=>a.id===current?.id))
   pane(prior)
  }
 }catch{text('appTotal','Apps · Sync pending')}
}
catalog()
setInterval(catalog,60000)

function openWork(id,view='edit'){location.href='/work.html?'+new URLSearchParams({app:id||'',view})}
el('workTab').onclick=()=>openWork()

el('overviewTab').onclick=()=>location.assign('/suite.html')
document.addEventListener('keydown',e=>{
 if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==='k'&&!document.querySelector('dialog[open]')){
  e.preventDefault();location.assign('/suite.html?search=1')
 }
})
