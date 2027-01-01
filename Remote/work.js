const el=id=>document.getElementById(id)
const make=(tag,text)=>{const e=document.createElement(tag);e.textContent=text;return e}
const say=text=>el('status').textContent=text
const date=ms=>ms?new Date(ms).toLocaleString():'Never synced'
const params=new URLSearchParams(location.search)
if(params.has('native'))el('back').hidden=true
let db,app,revision=0,dirty=false,pending='',waiting=false
async function api(body){
 const r=await fetch('/work',body?{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(body)}:{})
 if(!r.ok)throw Error(r.status===409?'Busy or changed. Refresh and retry.':'Check your Mac connection.')
 return r.json()
}
const wide=matchMedia('(min-width:701px)')
function view(id){
 if(wide.matches&&id==='edit')id='locations'
 document.querySelector('main').dataset.view=id
 for(const b of document.querySelectorAll('[data-view]:is(button)')){
  b.setAttribute('aria-pressed',String(b.dataset.view===id))
  if(b.dataset.view!=='edit')el(b.dataset.view).hidden=b.dataset.view!==id
 }
}
for(const b of document.querySelectorAll('nav button'))b.onclick=()=>view(b.dataset.view)
wide.onchange=()=>view('edit')
view(['machines','jobs','locations'].includes(params.get('view'))?params.get('view'):'edit')
function panel(title,...nodes){
 el('heading').textContent=title
 el('body').replaceChildren(...nodes)
 if(!el('panel').open)el('panel').showModal()
 el('panel').scrollTop=0
}
function closePanel(){el('panel').close()}
el('done').onclick=closePanel
el('panel').onclose=()=>{pending='';el('done').textContent='Done'}
function card(title,subtitle,tag,activate){
 const row=make('button',''),copy=make('span','')
 row.className='card'
 copy.append(make('strong',title),make('small',subtitle))
 row.append(copy)
 if(tag){
  const badge=make('b',tag)
  if(['Online','Offline'].includes(tag))badge.className=tag.toLowerCase()
  row.append(badge)
 }
 row.onclick=activate
 return row
}
function pair(label,value){
 const row=make('div','')
 row.className='row'
 row.append(make('span',label),make('span',value))
 return row
}
el('switch').onclick=()=>{
 if(!db)return
 const search=document.createElement('input'),list=make('div','')
 search.type='search';search.placeholder='Find an app'
 search.setAttribute('aria-label',search.placeholder)
 function filter(){
  list.replaceChildren(...db.apps.filter(a=>(a.name+' '+a.original+' '+a.bundle).toLowerCase().includes(search.value.trim().toLowerCase())).map(a=>{
   const row=card(a.name,a.bundle,a.id===app.id?'Current':'',()=>{
    if(a.id!==app.id){select(a.id);say('')}
    closePanel()
   })
   if(a.icon){const img=make('img','');img.src='/icon/'+a.icon;img.alt='';row.prepend(img)}
   return row
  }))
  if(!list.children.length)list.append(make('p','No matches'))
 }
 search.oninput=filter;filter()
 panel('Switch app',search,list)
}
function select(id){
 app=db.apps.find(a=>a.id===id)||db.apps[0]
 const change=db.changes[app.id]
 revision=change?.revision||0
 el('name').value=app.name
 el('note').value=change?.note||''
 el('clear').checked=false
 el('upload').value=''
 el('uploadName').textContent='Choose icon'
 el('logo').hidden=!app.icon
 if(app.icon)el('logo').src='/icon/'+app.icon
 el('appName').textContent=app.name
 el('origin').textContent=app.name===app.original?app.bundle:'Apple · '+app.original
 dirty=false;pending=''
 draw()
}
function draw(){
 const busy=db.jobs.some(j=>j.status==='Running')
 const locked=busy||dirty||!revision||waiting
 for(const k of ['inspect','agent','rename'])el(k).disabled=locked||(k==='rename'&&!app.linked)
 el('scope').textContent=busy?'Job running · See History':!revision||dirty?'Save to enable actions.':app.linked?'Separate Git copy · Review before publishing':'No linked project · Plans only'
 el('agent').textContent=app.linked?'Run Codex':'Plan'
 for(const k of ['save','name','note','clear','upload'])el(k).disabled=waiting
 el('discard').hidden=!dirty
 el('discard').disabled=waiting
 el('switch').disabled=waiting||dirty
 el('switch').querySelector('b').textContent=dirty?'Editing':'Switch'
 const jobs=db.jobs.filter(j=>j.appId===app.id)
 el('jobs').replaceChildren(...jobs.map(j=>{
  const title=({edit:'Edit',agent:'Codex',rename:'Rename',inspect:'Build check'})[j.kind]+' · v'+j.request.revision
  return card(title,j.request.name,j.status,()=>{
   const info=[pair('Status',j.status),pair('Saved',date(j.at)),pair('Name',j.request.original+' → '+j.request.name)]
   if(j.request.note)info.push(make('p',j.request.note))
   if(j.result)info.push(make('pre',j.result))
   if(j.base)info.push(pair('Commit',j.base.slice(0,10)),make('pre','~/.local/state/testfleet/feedback/jobs/'+j.id))
   panel(title,...info)
  })
 }))
 if(!jobs.length)el('jobs').append(make('p','No changes yet'))
 const locations=[],machines=[]
 for(const m of db.machines){
  const title=machineName(m)
  const tools=m.tools||{}
  const copies=(m.items||[]).filter(b=>b.appId===app.id||app.bundle&&b.bundle===app.bundle).sort(newestBuild)
  function overview(){
   const latest=copies[0]
   const summary=[pair('Last sync',date(m.at)),pair('Host',m.host||'Unknown'),pair('Rex',m.label)]
   if(latest)summary.push(card(app.name,latest.version+' · Build '+latest.number,'Builds',()=>{
    closePanel();view('locations')
   }))
   else summary.push(make('p',m.at?'No copies of '+app.name:'No inventory yet'))
   if(Object.keys(tools).length)summary.push(card('Tools',[tools.xcodebuild,tools.SimSlim].filter(Boolean).join(' · '),'View',()=>{
    const back=make('button','‹ Back to '+title)
    back.onclick=overview
    panel('Tools',back,...Object.entries(tools).map(([k,v])=>pair(k,v||'Unavailable')))
   }))
   panel(title,...summary)
  }
  machines.push(card(title,machineSummary(m),m.online?'Online':'Offline',overview))
  for(const b of copies){
   const matches=app.builds.some(x=>x.number===b.number&&x.version===b.version)
   const name='Build '+b.number+' · '+title
   locations.push({number:b.number,version:b.version,row:card(name,b.version+(b.tool?' · Xcode '+b.tool:'')+(m.online?'':' · Offline'),b.kind,()=>
    panel(name,pair('Version',b.version),pair('Copy',b.kind),pair('Apple history',matches?'Listed':'No recent match'),pair('Last sync',date(m.at)),make('pre',b.path)))})
  }
 }
 locations.sort(newestBuild)
 el('locations').replaceChildren(...(locations.length?locations.map(x=>x.row):[make('p','No local builds found')]))
 el('machines').replaceChildren(...machines)
}
async function refresh(init=false){
 try{
  const latest=await api()
  if(!latest.apps.length)return say('Waiting for Apple…')
  const changed=JSON.stringify(latest)!==JSON.stringify(db)
  db=latest
  if(init||!app)select(params.get('app'))
  else if(changed){
   if(!dirty&&!pending)select(app.id)
   else draw()
  }
 }catch(e){say(e.message)}
}
for(const k of ['name','note','upload','clear'])el(k).oninput=()=>{
 dirty=true
 el('uploadName').textContent=el('upload').files[0]?.name||'Choose icon'
 if(k==='upload')el('clear').checked=false
 if(k==='clear'&&el('clear').checked){el('upload').value='';el('uploadName').textContent='Choose icon'}
 draw()
 say('')
}
el('discard').onclick=()=>{select(app.id);say('')}
el('save').onclick=async()=>{
 const id=app.id,file=el('upload').files[0]
 if(!el('name').value.trim())return say('Enter a name.')
 if(file&&(file.size>262144||file.type!=='image/png'))return say('Choose a PNG up to 256 KB and 1024 pixels.')
 waiting=true;draw()
 try{
  const data={id,action:'save',name:el('name').value,note:el('note').value,clear:el('clear').checked,revision}
  if(file)data.png=await new Promise((resolve,reject)=>{const r=new FileReader();r.onload=()=>resolve(r.result.split(',')[1]);r.onerror=reject;r.readAsDataURL(file)})
  await api(data)
  db=await api()
  select(id);say('Saved revision '+revision)
 }catch(e){say(e.message)}finally{waiting=false;draw()}
}
async function run(action){
 waiting=true;draw()
 try{await api({action,id:app.id,revision});say(action==='sync'?'Syncing Macs…':'Started on your Mac.');await refresh()}
 catch(e){say(e.message)}finally{waiting=false;draw()}
}
el('sync').onclick=()=>run('sync')
el('inspect').onclick=()=>{run('inspect');view('jobs')}
for(const k of ['agent','rename'])el(k).onclick=()=>{
 pending=k
 const confirm=make('button',k==='agent'?'Run Codex':'Prepare rename')
 confirm.className='primary'
 confirm.onclick=()=>{confirm.disabled=true;closePanel();run(k);view('jobs')}
 el('done').textContent='Cancel'
 panel(app.name+' · v'+revision,make('p',k==='agent'?'Send the saved brief to Codex on your Mac?':'Change the iPhone display name in a separate Git copy?'),make('p',db.changes[app.id].note),confirm)
}
refresh(true)
setInterval(()=>{if(!waiting&&!document.hidden)refresh()},5000)
