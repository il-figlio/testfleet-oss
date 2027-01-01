// One view for the Mac, iPhone sheet, and private browser. Opening a link never
// prepares a draft or performs an Apple write.
function productionEntry(){
 return db.inventoryOnly||!db.apps.length?[]:[
  row('App Store','Review and release iOS builds','Open',productionList,{symbol:'Store'})]
}
function productionRows(a,b){
 if(db.inventoryOnly||b&&b.platform!=='IOS')return []
 const sub=b?b.audience==='INTERNAL_ONLY'?'Internal-only upload':betaLabel(b):'Testing, App Review and production'
 return [row('App Store',sub,'Open',()=>productionPanel(a,b),{symbol:'Store'})]
}
function productionList(){
 if(db.inventoryOnly)return show('App Store',note('Connect Apple on the workspace Mac.'))
 const list=el('div'),filter=el('input')
 filter.type='search';filter.placeholder='Find an app';filter.setAttribute('aria-label',filter.placeholder)
 function draw(){
  const apps=db.apps.filter(a=>[a.name,a.original,a.bundle].some(x=>x?.toLowerCase().includes(filter.value.trim().toLowerCase())))
  list.replaceChildren(...apps.map(a=>{
   const b=a.builds.find(x=>x.platform==='IOS')
   const sub=b?'TestFlight · '+versionLabel(b)+(b.audience==='INTERNAL_ONLY'?' · Internal only':''):a.bundle
   return row(a.name,sub,'Review',()=>productionPanel(a),a)
  }))
  if(!apps.length)list.append(note('No matching apps'))
 }
 filter.oninput=draw;draw()
 show('App Store',filter,list)
}
const storeLink=a=>externalLink('App Store Connect ↗','https://appstoreconnect.apple.com/apps/'+a.id+'/distribution')
const storeLabel=v=>!v?'—':v.number?versionLabel(v):v.version
const storeTime=at=>new Date(at).toLocaleString([],{
 weekday:'short',month:'short',day:'numeric',year:'numeric',hour:'numeric',minute:'2-digit',timeZoneName:'short'})
const storeState=d=>!d?'No draft':({
 PREPARE_FOR_SUBMISSION:'Draft',READY_FOR_REVIEW:'Ready for review',IN_REVIEW:'In review',WAITING_FOR_REVIEW:'Waiting for review',
 PENDING_DEVELOPER_RELEASE:'Approved',PENDING_APPLE_RELEASE:'Awaiting release',READY_FOR_DISTRIBUTION:'In production',
 PROCESSING_FOR_APP_STORE:'Processing',PROCESSING_FOR_DISTRIBUTION:'Processing',REJECTED:'Rejected',
 DEVELOPER_REJECTED:'Withdrawn',METADATA_REJECTED:'Listing rejected',INVALID_BINARY:'Invalid build'
})[d.state]||d.state?.toLowerCase().replaceAll('_',' ')||'Check Apple'
function storeTiming(d){
 if(!d)return 'No release set'
 if(d.releaseType==='SCHEDULED'&&d.earliestReleaseDate)return 'No earlier than '+storeTime(d.earliestReleaseDate)
 return d.releaseType==='MANUAL'?'Manual release':d.releaseType==='AFTER_APPROVAL'?'Automatic after approval':'Check timing'
}
function storeProblem(b,s){
 if(!b)return 'Choose an eligible TestFlight build.'
 if(b.audience==='INTERNAL_ONLY')return 'Internal-only upload. A new App Store–eligible upload is required.'
 if(b.expired)return 'This TestFlight build has expired.'
 if(b.state!=='VALID')return 'Apple has not finished processing a valid build.'
 if(![b.internalState,b.externalState].includes('IN_BETA_TESTING'))return 'Start TestFlight testing first.'
 if(s.draft&&b.version!==s.draft.version)return 'Apple’s draft is for '+s.draft.version+'. Choose a matching build.'
 if(b.appleID===s.production?.build)return 'This is the current production build.'
 return 'Check build eligibility, version and export compliance with Apple.'
}
function storeStages(a,s){
 const box=el('div',null,'store-stages')
 const {candidate:b,draft:d,production:p}=s
 const stage=(name,version,detail,key,fn)=>{
  const block=button('',fn,'store-stage')
  const title=el('span',name)
  title.prepend(symbol(key))
  block.append(title,el('strong',version),el('small',detail))
  return block
 }
 const current=updateFor(a)?.best
 box.append(
  stage('Development',current?versionLabel(current):'Check Macs','View builds','Machines',()=>updatePanel(a)),
  stage('TestFlight',b?versionLabel(b):'Choose build',b?.eligible?'Selected':b?'Check eligibility':countLabel(s.builds.length,'upload'),'Releases',()=>storePicker(a,s)),
  stage('App Review',storeLabel(d),storeState(d),'Notes',()=>storeMetadata(a,s)),
  stage('Production',p?versionLabel(p):'No release',p?'App Store':'Release history','Store',()=>storeLive(a,s)))
 return box
}
function storePicker(a,s){
 const choices=s.builds.filter(b=>b.platform==='IOS')
 const items=choices.map(b=>row(versionLabel(b),time(b.date)+(b.appleID===s.draft?.build?' · Attached to draft':''),
   b.appleID===s.production?.build?'In production':b.audience==='INTERNAL_ONLY'?'Internal only':b.eligible?'Eligible':b.expired?'Expired':'Check',
   ()=>productionPanel(a,b),a))
 show('Choose a build',...(items.length?items:[note('No iOS uploads yet.')]),button('Check for updates',()=>updatePanel(a)))
}
function storePrimary(a,s){
 const {candidate:b,draft:d,qa}=s
 if(s.releaseRequested){
  if(s.retryReceipt)return [notice('Release unconfirmed. Check Apple before trying again.'),storeLink(a),
    ...(qa?.ready?[button('Review another release request',()=>storeReview(a,s,'release',{retryReceipt:s.retryReceipt}))]:[])]
  return [notice('Release requested. Check Apple for availability.'),storeLink(a)]
 }
 if(s.canRelease&&qa?.ready)return [primary('Review public release',()=>storeReview(a,s,'release'))]
 if(s.canRelease)return [primary('Review testing',()=>storeQA(a,s))]
 if(s.canSubmit&&qa?.ready)return [primary('Review submission',()=>storeReview(a,s,'submit'))]
 if(d?.build&&d.build!==b?.appleID&&!s.canPrepare){
  const attached=s.builds.find(x=>x.appleID===d.build)
  if(attached)return [primary('View attached build '+attached.number,()=>productionPanel(a,attached))]
 }
 if(s.reviews.length&&!s.canSubmit)return [row('App Review',storeState(s.reviews[0]),'View',()=>storeMetadata(a,s),{symbol:'Notes'}),storeLink(a)]
 if(!b?.eligible){
  const other=s.builds.find(x=>x.eligible)
  return [notice(storeProblem(b||s.builds[0],s)),other?primary('Select build '+other.number,()=>productionPanel(a,other)):
   button('View TestFlight builds',()=>storePicker(a,s))]
 }
 if(s.canPrepare&&(!d||d.build!==b.appleID||d.releaseType==='AFTER_APPROVAL')){
  return [primary(d?.build&&d.build!==b.appleID?'Review replacing build '+d.number:'Prepare App Store draft',()=>storeSchedule(a,s))]
 }
 if(!s.canPrepare&&!s.canSubmit&&!s.canRelease)return [row(storeState(d),storeTiming(d),'Status',()=>storeMetadata(a,s),{symbol:'Notes'})]
 if(s.canPrepare&&d.releaseType==='SCHEDULED'&&!(Date.parse(d.earliestReleaseDate)>Date.now()))
  return [primary('Choose a new release time',()=>storeSchedule(a,s))]
 if(!qa.ready)return [primary('Review testing',()=>storeQA(a,s))]
 return [primary('Complete App Store details',()=>storeMetadata(a,s))]
}
function storeContents(a,s){
 const {candidate:b,draft:d,qa}=s
 const missing=s.checks.filter(x=>x.state!=='pass')
 const issues=missing.filter(x=>!['version','timing','build'].includes(x.key))
 const title=row(s.name,s.bundle,'Refresh',()=>productionPanel(a,b,true),a)
 const nodes=[title,storeStages(a,s),...storePrimary(a,s)]
 if(s.builds[0]&&b&&b.appleID!==s.builds[0].appleID)
  nodes.push(row('Newer TestFlight build',versionLabel(s.builds[0])+' · Selected '+versionLabel(b),'Choose',()=>storePicker(a,s),{symbol:'Releases'}))
 if(qa){
  const left=qa.checks.filter(c=>c.state!=='pass').length
  nodes.push(row('Testing',qa.stale?'Recheck changes':qa.value.game?playLabel(qa.value.minutes):qa.at?'Saved '+time(qa.at):'Devices, crashes and data',
   qa.ready?'Confirmed':left+' left',()=>storeQA(a,s),{symbol:'Lab'}))
 }
 nodes.push(row('App Store details',issues.length?issues.slice(0,2).map(x=>x.label).join(' · '):storeState(d),
  missing.length?missing.length+' left':'Checked',()=>storeMetadata(a,s),{symbol:'Notes'}))
 if(s.canPrepare||d)nodes.push(row('Release timing',storeTiming(d),s.canPrepare?'Edit':'View',
  ()=>s.canPrepare?storeSchedule(a,s):storeMetadata(a,s),{symbol:'Channels'}))
 if(b){
  const proof=s.source
  const archive=s.evidence?.archives?.[0]
  nodes.push(row('Source and tests',proof?.commit?proof.commit.slice(0,10):archive?'Archive · '+archive.head.slice(0,10):'Build '+b.number,
    proof?.verified?'Verified':proof?.linked?'Linked':'Inspect',()=>storeSource(a,s,false),{symbol:'Branch'}))
  nodes.push(actionsGrid(buildAction('TestFlight','People',()=>betaBuild(a,b)),
    buildAction('Replay saves','Lab',()=>go('Lab',a.id,null,b)),
    ...(betaEligible(b)?[buildAction('Feature flags','Flags',()=>flagsPanel(a,b))]:[]),
    buildAction('History','Activity',()=>storeLive(a,s))))
 }else nodes.push(...s.builds.slice(0,1).map(x=>row('Build '+x.number,'TestFlight · '+x.version,'View',()=>betaBuild(a,x),a)))
 nodes.push(storeLink(a))
 return nodes
}
async function productionPanel(a,b,replace=false,receipt=null){
 if(db.inventoryOnly)return show('App Store',note('Connect Apple on the workspace Mac.'))
 const selection=b?{number:b.number,version:b.version,platform:b.platform,date:b.date}:undefined
 const loading=el('div',null,'store-loading')
 loading.append(symbol('Refresh'),el('span','Checking Apple…'))
 loading.setAttribute('role','status')
 if(replace&&dialog.open){
  panel.replaceChildren(loading);dialog.scrollTop=0
  $('#title').textContent='App Store';$('#problem').hidden=true
 }else show('App Store',loading)
 try{
  const s=await ownerRequest('production',{op:'load',id:a.id,build:b?.appleID,selection})
  if(!loading.isConnected)return
  s.builds=s.builds.filter(item=>item.platform==='IOS')
  const nodes=storeContents(a,s)
  if(receipt)nodes.unshift(receipt.verified?factBlock(receipt.status,receipt.detail):
   notice('Apple hasn’t confirmed the change. Check App Store Connect before trying again.'))
  loading.replaceWith(...nodes)
 }catch(e){
  if(loading.isConnected)loading.replaceWith(notice(e.message),button('Refresh',()=>productionPanel(a,b,true)),
   button('Choose app',productionList),storeLink(a))
 }
}
function storeMetadata(a,s){
 const d=s.draft,b=s.candidate
 const nodes=[factBlock(d?'Version '+storeLabel(d)+' · '+storeState(d):'No App Store draft',storeTiming(d))]
 if(b&&s.canPrepare)nodes.push(primary('Build and release timing',()=>storeSchedule(a,s)))
 if(s.reviews.length)nodes.push(...s.reviews.map(x=>factBlock('Apple review',storeState(x))))
 if(!s.canSubmit&&s.reviews.some(x=>x.state==='READY_FOR_REVIEW'))
  nodes.push(notice('Check the items in your existing review on App Store Connect.'),storeLink(a))
 for(const pass of [false,true]){
  const rows=s.checks.filter(c=>(c.state==='pass')===pass)
  if(rows.length)nodes.push(heading(pass?'Checked':'Needs attention'))
  for(const c of rows){
   const tag=pass?'Checked':c.state==='unknown'?'Verify':'Missing'
   const open=c.key==='build'?()=>storePicker(a,s):
    ['version','timing'].includes(c.key)&&s.canPrepare?()=>storeSchedule(a,s):null
   if(open)nodes.push(row(c.label,c.detail,tag,open))
   else{
    const link=externalLink('','https://appstoreconnect.apple.com/apps/'+a.id+'/distribution')
    link.className='row store-check'
    const text=el('span',c.label);if(c.detail)text.append(el('small',c.detail))
    link.append(text,el('b',tag+' ↗',pass?'good':'warn'))
    nodes.push(link)
   }
  }
 }
 nodes.push(note('Apple makes the final decision on your submission.'),storeLink(a))
 show('App Store details',...nodes)
}
function storeSchedule(a,s){
 const b=s.candidate,d=s.draft
 const schedule=el('div',null,'store-schedule'),summary=el('div')
 const when=el('input')
 when.type='datetime-local';when.step='60';when.setAttribute('aria-label','Earliest local release time')
 const actions=group()
 const review=primary('Review draft',()=>storeReview(a,s,'prepare',{createVersion:s.canCreate,releaseAt:auto?new Date(when.value).toISOString():null}))
 let auto=false,custom=false
 const local=date=>new Date(date.getTime()-date.getTimezoneOffset()*60000).toISOString().slice(0,16)
 function render(){
  when.hidden=!auto
  actions.children[0].setAttribute('aria-pressed',!auto)
  actions.children[1].setAttribute('aria-pressed',auto&&!custom)
  actions.children[2].setAttribute('aria-pressed',auto&&custom)
  const start=Date.parse(when.value)
  const valid=!auto||start>Date.now()&&local(new Date(start))===when.value&&
    ![30,60,90,120].some(minutes=>local(new Date(start+minutes*60000))===when.value)
  const noChange=d?.build===b.appleID&&(auto?d.releaseType==='SCHEDULED'&&Date.parse(d.earliestReleaseDate)===Date.parse(when.value):d.releaseType==='MANUAL')
  review.disabled=!valid||noChange
  summary.replaceChildren(!auto?note('After approval, you choose when to release.'):valid?
   notice('Public after approval, no earlier than '+storeTime(when.value)+'.'):notice('Choose a future time outside a clock change.'))
  if(noChange)summary.append(note('Already saved for build '+b.number+'.'))
 }
 function nextFriday(){
  const time=new Date()
  time.setDate(time.getDate()+(5-time.getDay()+7)%7)
  time.setHours(10,0,0,0)
  if(time.getTime()<=Date.now())time.setDate(time.getDate()+7)
  return time
 }
 const target=nextFriday()
 actions.append(button('Manual',()=>{auto=false;render()}),
  button(target.toLocaleDateString([],{weekday:'short',month:'short',day:'numeric'}),()=>{auto=true;custom=false;when.value=local(target);render()}),
  button('Custom',()=>{auto=true;custom=true;if(!when.value)when.value=local(target);render()}))
 when.oninput=()=>{custom=true;render()}
 schedule.append(actions,when,summary)
 render()
 const existing=d?.build&&d.build!==b.appleID?'Replaces build '+d.number+' on this draft.':s.canCreate?'Creates version '+b.version+'.':'Same upload. Testers keep access.'
 show('Release timing',reviewIdentity(s,b),note(existing),heading('After Apple approves'),schedule,review)
}
function playLabel(min){
 return Math.floor(min/60)+'h '+min%60+'m · '+(min<600?'10h goal':'Goal met')
}
function crashLabel(s){
 return s.crashes?.available?countLabel(s.crashes.count,'TestFlight crash report'):'Check crash reports in App Store Connect'
}
function storeQA(a,s){
 const {candidate:b,qa}=s,v={...qa.value,devices:[...qa.value.devices]}
 const nodes=[reviewIdentity(s,b)]
 if(qa.stale)nodes.push(notice('Flags, crash reports or requirements changed. Recheck before saving.'))
 const save=primary('Review testing',()=>storeReview(a,s,'evidence',{value:v}))
 const game=el('div'),notes=el('textarea'),saves=group()
 const hours=el('input'),minutes=el('input'),play=el('div')
 const mode=group(),clock=el('div',null,'store-clock')
 function numberField(field,name,limit,value){
  const label=el('label',name)
  field.type='number';field.min='0';field.max=String(limit);field.inputMode='numeric';field.value=String(value)
  field.oninput=drawGame
  label.append(field);clock.append(label)
 }
 numberField(hours,'Hours',10000,Math.floor(v.minutes/60))
 numberField(minutes,'Minutes',59,v.minutes%60)
 function drawGame(){
  for(const [i,node] of [...mode.children].entries())node.setAttribute('aria-pressed',v.game===!!i)
  const total=Number(hours.value)*60+Number(minutes.value)
  const valid=!v.game||[hours,minutes].every(f=>f.value!==''&&f.checkValidity())&&total<=600000
  v.minutes=v.game&&valid?total:0;save.disabled=!valid
  play.replaceChildren(valid?note(playLabel(v.minutes)):notice('Use whole hours and 0 to 59 minutes.'))
  if(v.game&&!game.contains(clock))game.replaceChildren(heading('Gameplay'),clock,play)
  if(!v.game)game.replaceChildren()
 }
 function drawSaves(){
  saves.replaceChildren()
  const choices=[['pending','Pending'],['pass','Passed'],['failed','Failed'],...(!v.game?[['none','No saved data']]:[])]
  for(const [key,label] of choices){
   const item=button(label,()=>{v.saves=key;drawSaves();saves.children[choices.findIndex(x=>x[0]===key)].focus({preventScroll:true})})
   item.setAttribute('aria-pressed',v.saves===key);saves.append(item)
  }
 }
 function toggle(c){
  const device=c.key.startsWith('device/')?c.key.slice(7):null
  const checked=()=>device?v.devices.includes(device):v[c.key]
  const item=row(c.label,c.key==='crashes'?crashLabel(s):'','Pending',()=>{
   if(device)v.devices=checked()?v.devices.filter(x=>x!==device):[...v.devices,device]
   else v[c.key]=!v[c.key]
   update()
  })
  function update(){
   item.setAttribute('aria-pressed',checked())
   item.lastChild.className=checked()?'good':''
   item.lastChild.textContent=checked()?'Passed':'Pending'
  }
  update()
  return item
 }
 if(!qa.settings.game){
  mode.append(button('App',()=>{v.game=false;drawGame();drawSaves()}),button('Game',()=>{v.game=true;if(v.saves==='none')v.saves='pending';drawGame();drawSaves()}))
  nodes.push(mode)
 }
 nodes.push(game,heading('Save compatibility'),saves)
 const tests=storeEvidence(a,s)
 nodes.push(...tests,heading('Confirm for this build'))
 for(const c of qa.checks)if(!['saves','play','changed'].includes(c.key))nodes.push(toggle(c))
 const f=qa.settings
 if(f.revision)nodes.push(row('Feature flags · Revision '+f.revision,Object.keys(f.flags).filter(k=>f.flags[k]).join(', ')||'All off','View',()=>flagsPanel(a,b),{symbol:'Flags'}))
 notes.maxLength=500;notes.rows=2;notes.placeholder='Optional testing note';notes.value=v.note
 notes.setAttribute('aria-label',notes.placeholder);notes.oninput=()=>{v.note=notes.value}
 drawGame();drawSaves()
 nodes.push(heading('Notes'),notes,save,storeLink(a))
 show('Testing',...nodes)
}
function storeEvidence(a,s){
 const b=s.candidate,ev=s.evidence||{}
 const lab=()=>go('Lab',a.id,null,b)
 const nodes=[]
 if(ev.labUnavailable)nodes.push(note('Lab results unavailable.'))
 const latest=new Set()
 for(const r of ev.lab||[]){
  const pair=JSON.stringify([r.previous,r.device])
  if(latest.has(pair))continue
  latest.add(pair)
  const result=r.status!=='Captured'?r.status:r.total?r.passed+'/'+r.total+' passed':'Capture only'
  nodes.push(row(labTitle(b.number,r.previous),r.device+' · '+time(r.at),result,lab,{symbol:'Lab'}))
 }
 nodes.push(row('Simulator lab','Clean install, upgrade or shared save','Open',lab,{symbol:'Lab'}))
 return nodes
}
function storeLive(a,s){
 const p=s.production
 const nodes=[factBlock(p?'Production · '+storeLabel(p):'No public release',s.name)]
 if(p?.build)nodes.push(row('Production source',s.liveSource?.commit?.slice(0,10)||'Link the released commit','Open',()=>storeSource(a,s,true),{symbol:'Branch'}))
 if(s.history?.length){
  nodes.push(heading('Release history'))
  for(const e of s.history)nodes.push(row(e.action+' · '+versionLabel(e),time(e.at),e.status,()=>{
   show(e.action,factBlock(versionLabel(e),e.status+' · '+time(e.at)),...(e.commit?[code(e.commit)]:[]),...(e.ref?[code(e.ref)]:[]))
  }))
 }
 if(p)nodes.push(externalLink('Request expedited review ↗','https://developer.apple.com/help/app-review/after-submitting-for-review/request-expedited-review/'))
 nodes.push(storeLink(a))
 show('Production',...nodes)
}
function storeSource(a,s,live){
 const proof=live?s.liveSource:s.source,x=live?s.production:s.candidate
 const scope=live?'production':'candidate'
 const nodes=[factBlock(s.name+' · '+versionLabel(x),live?'App Store production':'Selected TestFlight upload')]
 if(proof?.commit){
  nodes.push(heading(proof.verified?'Verified shipping commit':'Manually linked commit'),code(proof.commit))
  if(!proof.verified)nodes.push(note('The commit exists locally. The uploaded binary has no matching TestFleet shipping record.'))
  if(proof.github){
   const gh=proof.github
   nodes.push(factBlock(gh.repo,gh.tracked?'In a cached GitHub branch':gh.tracked===false?'Outside cached GitHub branches':'GitHub tracking unavailable'))
   if(gh.tracked&&(!native||params.get('links')==='2'))nodes.push(externalLink('Open commit ↗','https://github.com/'+gh.repo+'/commit/'+proof.commit))
  }
  if(live){
   if(proof.tagged)nodes.push(heading('Release tag'),code(proof.tag))
   else nodes.push(row('Tag this release','Local Git tag','Review',()=>storeReview(a,s,'tag',{scope}),{symbol:'Branch'}))
   if(proof.branched)nodes.push(heading('Hotfix branch'),code(proof.hotfix))
   else nodes.push(row('Start a hotfix','Branch from the released commit','Review',()=>storeReview(a,s,'hotfix',{scope}),{symbol:'Branch'}))
  }
 }else if(proof?.available){
  const field=el('input')
  field.placeholder='Full Git commit SHA';field.setAttribute('aria-label',field.placeholder)
  field.autocapitalize='off';field.autocomplete='off';field.spellcheck=false
  const next=primary('Review link',()=>storeReview(a,s,'link',{scope,commit:field.value.trim()}))
  field.oninput=()=>next.disabled=!/^(?:[0-9a-f]{40}|[0-9a-f]{64})$/i.test(field.value.trim())
  field.oninput()
  nodes.push(note('No automatic match. Link the exact commit used to archive this upload.'),field)
  const shas=live?[]:[...new Set((s.evidence?.archives||[]).map(x=>x.head))]
  if(shas.length===1)nodes.push(button('Use archive commit '+shas[0].slice(0,10),()=>{field.value=shas[0];field.oninput()}))
  nodes.push(next)
 }else nodes.push(note(proof?.reason||'Link the project on your Mac to see Git history.'))
 if(!live){
  nodes.push(heading('Archive evidence'))
  const data=s.evidence||{}
  if(!data.archives?.length)nodes.push(note(data.archivesUnavailable?'Archive evidence unavailable.':'No matching archive recorded.'))
  for(const r of data.archives||[]){
   nodes.push(row(r.machine+' · '+r.source,r.head.slice(0,10),r.passed+'/'+r.checks+' checks',
    ()=>show('Local archive',heading('Source commit'),code(r.head),heading('Executable SHA-256'),code(r.hash))))
  }
  nodes.push(...storeEvidence(a,s))
 }
 if(a.linked)nodes.push(button('Compare with upstream',()=>compareApp(a,{mode:'upstream'})))
 show(live?'Production source':'Source and tests',...nodes)
}
function storeApproval(t,s){
 const v=t.value,b=t.number
 if(t.action==='evidence')return ['Save testing',[
  factBlock('Save compatibility',({pending:'Pending',none:'No saved data',failed:'Failed',pass:'Passed'})[v.saves]),
  ...(v.game?[factBlock('Gameplay',playLabel(v.minutes))]:[]),
  ...s.qa.checks.filter(c=>!['saves','changed','play'].includes(c.key)).map(c=>{
   const ok=c.key.startsWith('device/')?v.devices.includes(c.key.slice(7)):v[c.key]
   return note((ok?'✓ ':'○ ')+c.label)
  }),...(v.note?[code(v.note)]:[]),note('Saved privately for this upload. No information goes to Apple.')]]
 const proof=t.source?.commit?[heading(t.source.verified?'Shipping commit':'Linked commit'),code(t.source.commit)]:
  [notice('No linked commit. Confirm the source of this upload before continuing.')]
 if(t.action==='link')return ['Link commit',[code(t.source.commit),notice('Records your manual link. Verify it against your archive first.')]]
 if(['tag','hotfix'].includes(t.action))return [t.action==='tag'?'Create tag':'Create branch',[
  heading(t.source.verified?'Production commit':'Manually linked production commit'),code(t.source.commit),heading('Local Git reference'),code(t.source.ref),
  note('Your working branch stays in place. Nothing is pushed.')]]
 const common=[factBlock('Same TestFlight upload','Build '+b+' · '+t.build),...proof]
 if(t.action==='prepare'){
  const change=t.createVersion?'Create version '+t.version:t.previous?.build&&t.previous.build!==t.build?
   'Replace build '+t.previous.number+' with '+b:'Save build '+b
  return ['Save App Store draft',[factBlock(change,'Testers keep access. Submission is a separate step.'),
   t.releaseAt?notice('After submission and approval, Apple can publish automatically from '+storeTime(t.releaseAt)+'.'):
   note('Hold for manual release after approval.'),...common]]
 }
 if(t.action==='submit')return ['Submit for review',[
  t.previous.releaseType==='MANUAL'?factBlock('Manual release','Approval will hold this build for your release.'):
   notice('Automatic public release after approval. '+storeTiming(t.previous)+'.'),
  ...common,note('Testing complete · Flags revision '+t.flags)]]
 return ['Release on App Store',[...(t.retry?[notice('Only retry after confirming Apple did not accept the earlier release request.')]:[]),
  notice('Make this approved build public in the selected App Store regions. This cannot be undone.'),...common]]
}
async function storeReview(a,s,action,options={}){
 const live=options.scope==='production'
 const build=live?s.production.build:s.candidate.appleID
 const data={op:'review',id:a.id,build,action,revision:s.revision,qaKey:s.qa?.key,candidate:s.candidate?.appleID,...options}
 const pending=el('div',null,'store-loading')
 pending.append(symbol('Refresh'),el('span','Verifying the selected build…'))
 pending.setAttribute('role','status')
 show('Review',pending)
 try{
  const t=await ownerRequest('production',data)
  if(!pending.isConnected)return
  const [title,items]=storeApproval(t,s)
  back()
  ownerConfirm(t,title,[reviewIdentity(t,{platform:'IOS',number:t.number,version:t.version}),...items],title,async(phrase,visible)=>{
   const pageID=generation
   const result=await ownerRequest('production',{op:'confirm',token:t.token,build,scope:t.scope,id:a.id,action,phrase})
   if(!visible()||generation!==pageID||!dialog.open)return
   stack.length=0;$('#back').hidden=true
   await productionPanel(a,s.candidate,true,{...result,detail:t.name+' · '+versionLabel(t)})
  })
 }catch(e){
  if(pending.isConnected)pending.replaceWith(notice(e.message),button('Refresh build',()=>productionPanel(a,s.candidate)))
 }
}
