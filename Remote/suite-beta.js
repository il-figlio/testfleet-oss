// Each Apple write needs a fresh, owner-reviewed server ticket.
async function betaRequest(data){
 const res=await fetch('/beta',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(data)})
 if(!res.ok)throw Error(res.status===409?'Selection changed or unavailable. Reopen the review.':'Apple unavailable. Check the build before retrying.')
 return res.json()
}
function betaIdentity(a){return note(a.bundle+' · Apple ID '+a.id)}
function betaLabel(b){return (b.platform==='IOS'?'iOS':b.platform)+' · '+b.version+' · Build '+b.number}
function betaEligible(b){return b.state==='VALID'&&!b.expired}
function betaMatch(x,b){
 return x.number===b.number&&x.version===b.version&&x.platform===b.platform&&x.date===b.date
}
function betaStop(a){
 return button('Stop all current builds…',()=>betaReview(a,'all'),'beta-danger')
}
function buildAction(label,key,fn){
 const b=button(label,fn)
 b.prepend(symbol(key))
 return b
}
function betaBuild(a,b){
 const editable=betaEligible(b)
 const actions=[buildAction('Testers & groups','People',()=>manageAudience(a,b)),
  ...(editable?[buildAction('Invite by email','Mail',()=>audienceInvites(a,b))]:[]),
  buildAction(editable?'Edit What to Test':'What to Test','Notes',()=>betaInfo(a,b)),
  ...(editable&&b.platform==='IOS'?[buildAction('Feature flags','Flags',()=>flagsPanel(a,b))]:[])]
 show('Build '+b.number,row(a.name,betaLabel(b),'Manage app',()=>details(a),a),
  audienceBadges(a,b),actionsGrid(...actions),...productionRows(a,b),updateCard(a),
  group(button('Simulator lab',()=>go('Lab',a.id,null,b)),button('Local builds',()=>work(a,'locations')),button('Releases',()=>go('Releases',a.id))),
  betaIdentity(a),...(editable?[button('Expire build '+b.number+'…',()=>betaReview(a,'expire',b),'beta-danger')]:[]))
}
async function betaLoad(a,b,fn,fetchList=true){
 const loading=note('Checking App Store Connect…')
 show(a.name,loading)
 try{
  const app=fetchList?await betaRequest({id:a.id,action:'list'}):a
  if(!loading.isConnected)return
  const matches=!b?[]:fetchList?app.builds.filter(x=>betaMatch(x,b)):[b]
  if(b&&matches.length!==1)throw Error('Build changed. Check all builds.')
  const nodes=await fn(app,matches[0])
  if(loading.isConnected)loading.replaceWith(...nodes)
 }catch(e){if(loading.isConnected)loading.replaceWith(note(e.message),button('Back',back))}
}
function betaHistory(a){
 return betaLoad(a,null,app=>[betaIdentity(app),...app.builds.map(b=>buildRow(a,b)),betaStop(a)])
}
function betaInfo(a,b){
 return betaLoad(a,b,async(app,x)=>{
  const data=await betaRequest({id:a.id,action:'detail',build:x.appleID})
  const nodes=[note(betaLabel(x)),betaIdentity(app)]
  nodes.push(heading('What to Test'))
  for(const {locale,text} of data.notes.length?data.notes:[{locale:'en-US',text:''}]){
   const field=el('textarea')
   field.value=text;field.maxLength=4000;field.rows=6;field.readOnly=!betaEligible(x)
   field.setAttribute('aria-label','What to Test · '+locale)
   nodes.push(note(locale),field)
   if(field.readOnly)continue
   const review=primary('Review changes',()=>betaReview(a,'notes',x,{locale,previous:text,note:field.value}))
   field.oninput=()=>review.disabled=!field.value.trim()||field.value.trim()===text
   field.oninput();nodes.push(review)
  }
  return nodes
 },!b.appleID)
}
function betaReview(a,action,b,edits={}){
 return betaLoad(a,b,async(app,x)=>{
  const ticket=await betaRequest({id:a.id,action,build:x?.appleID,...edits})
  const edit=action==='notes'
  const nodes=[heading((edit?"Save notes for ":"Stop testing · ")+ticket.name),betaIdentity(ticket),...ticket.targets.map(t=>el('div',betaLabel(t),'beta-target'))]
  const field=el('input')
  if(edit)nodes.push(heading('What to Test · '+ticket.locale),code(ticket.note))
  else{
   if(ticket.skipped.length)nodes.push(note('Excluded · '+ticket.skipped.map(t=>betaLabel(t)+' ('+t.state+')').join(', ')))
   nodes.push(note('Permanently stop new installs for all testers on the listed builds. Existing installs, the app record and future uploads stay in place.'))
   if(action==='expire')nodes.push(note('Other builds remain unchanged.'))
   const label=el('label','Type '+ticket.phrase+' to confirm')
   field.autocomplete='off';field.spellcheck=false;field.autocapitalize='off'
   label.append(field);nodes.push(label)
  }
  const cancel=button('Cancel',back)
  const submit=button(edit?'Save to TestFlight':action==='all'?'Expire '+ticket.targets.length+ (ticket.targets.length===1?' build':' builds'):'Expire build '+x.number,async()=>{
   field.disabled=submit.disabled=cancel.disabled=true
   let result
   try{result=await betaRequest({id:a.id,action,token:ticket.token,phrase:field.value})}
   catch(e){if(submit.isConnected)warn(e.message+' Refresh to verify.');return}
   if(!submit.isConnected)return
   await go('Releases',a.id)
   show(result.verified?'Verified with Apple':'Check TestFlight',heading(ticket.name),
    note(edit?(result.verified?'What to Test saved':'Notes unverified'):result.count+' of '+ticket.targets.length+' confirmed expired'),
    ...(result.remaining||[]).map(t=>note('Unconfirmed · '+betaLabel(t))),
    button('Check all builds',()=>betaHistory(a)))
  },edit?'primary':'beta-danger')
  field.oninput=()=>submit.disabled=field.value!==ticket.phrase
  field.oninput()
  nodes.push(group(cancel,submit))
  return nodes
 },!!b&&!b.appleID)
}
async function betaRoute(q){
 if(native)document.documentElement.classList.add('native-action')
 if(q.get('manage')==='updateList')return updatesList()
 if(q.get('manage')==='productionList')return productionList()
 const a=byID(q.get('app'))
 const action=q.get('manage')
 if(action==='production'){
  if(!a)return show('App Store',notice('App unavailable.'),button('Choose app',productionList))
  if(!['build','date','platform','version'].some(k=>q.has(k)))return productionPanel(a)
  return productionPanel(a,{number:q.get('build'),date:q.get('date'),version:q.get('version'),platform:q.get('platform')})
 }
 if(!a)return
 if(action==='updates')return updatePanel(a)
 if(action==='testers')return manageAudience(a)
 if(action==='app'||action==='all'){
  details(a)
  if(action==='all')await betaReview(a,'all')
  return
 }
 const b=a.builds.find(x=>betaMatch(x,{...Object.fromEntries(q),number:q.get('build')}))
 if(!b)return show(a.name,note('Build unavailable'),button('Check all builds',()=>betaHistory(a)))
 if(!native||!['groups','invite','flags','notes','expire'].includes(action))betaBuild(a,b)
 if(action==='expire')await betaReview(a,action,b)
 if(action==='groups')await manageAudience(a,b)
 if(action==='invite')await audienceInvites(a,b)
 if(action==='notes')await betaInfo(a,b)
 if(action==='flags')await flagsPanel(a,b)
}
