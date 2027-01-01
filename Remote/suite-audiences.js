// Audience, update and flag writes are explicit reviewed operations. Reads and
// deep links can only navigate, load data or prepare a review.
async function ownerRequest(route,data){
 let res,reply
 try{
  res=await fetch('/'+route,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(data)})
  reply=await res.json()
 }catch{throw Error('Connection lost. Check the current state before retrying.')}
 if(!res.ok)throw Error(reply.message|| (res.status===409?'Selection changed. Refresh and review again.':
  route==='update'?'Check the release branch, tests and owner group on your Mac.':'Apple unavailable. Refresh to check the current state.'))
 return reply
}
function countLabel(n,label){return n+' '+label+(n===1?'':'s')}
function notice(message){return el('p',message,'review-note')}
function externalLink(label,url){
 const link=el('a',label,'external-action')
 link.href=url;link.target='_blank';link.rel='noreferrer noopener'
 return link
}
function appleLink(a){return externalLink('App Store Connect ↗','https://appstoreconnect.apple.com/apps/'+a.id+'/testflight')}
function actionsGrid(...buttons){
 const grid=el('div',null,'action-grid')
 grid.append(...buttons)
 return grid
}
function factBlock(title,sub){
 const box=el('div',null,'summary-block')
 box.append(el('strong',title),el('small',sub))
 return box
}
function reviewIdentity(a,b){
 return factBlock(a.name+(b?' · '+betaLabel(b):''),a.bundle+' · Apple ID '+a.id)
}
async function loadCard(title,fn,label='Checking App Store Connect…'){
 const loader=note(label)
 loader.setAttribute('role','status')
 show(title,loader)
 try{
  const elements=await fn()
  if(loader.isConnected)loader.replaceWith(...elements)
 }catch(e){
  if(loader.isConnected)loader.replaceWith(notice(e.message),button('Back',back))
 }
}
function ownerConfirm(preview,title,contents,submitLabel,fn){
 const field=el('input'),cancel=button('Cancel',back)
 field.autocomplete='off';field.autocapitalize='off';field.spellcheck=false
 if(preview.phrase){
  const label=el('label','Type '+preview.phrase+' to confirm')
  label.append(field)
  contents.push(label)
 }
 const status=note('')
 const submit=button(submitLabel,async()=>{
  submit.disabled=cancel.disabled=field.disabled=true
  $('#back').disabled=$('#close').disabled=true
  status.textContent='Applying changes…'
  try{await fn(field.value,()=>submit.isConnected)}
  catch(e){
   if(!submit.isConnected)return
   status.textContent=e.message
   cancel.disabled=false;cancel.textContent='Back'
  }finally{$('#back').disabled=$('#close').disabled=false}
 },'primary')
 field.oninput=()=>submit.disabled=field.value!==(preview.phrase||'')
 field.oninput()
 show(title,...contents,group(cancel,submit),status)
}
function audienceBadges(a,b,open=()=>manageAudience(a,b)){
 const tags=el('div',null,'audience-tags')
 if(b.expired){tags.append(button('Expired',open,'neutral'));return tags}
 if(b.internalState==='IN_BETA_TESTING')tags.append(button('Internal',open,'inside'))
 if(b.externalState==='IN_BETA_TESTING')tags.append(button('External',open,'outside'))
 if(b.audienceLabels?.includes('Public link'))tags.append(button('Public link',open,'public'))
 if(b.audience==='INTERNAL_ONLY')tags.append(button('Internal-only upload',open,'neutral'))
 if(['WAITING_FOR_BETA_REVIEW','IN_BETA_REVIEW'].includes(b.externalState))tags.append(button('In review',open,'pending'))
 else if(b.externalState==='BETA_REJECTED')tags.append(button('Review rejected',open,'pending'))
 else if(b.externalState==='MISSING_EXPORT_COMPLIANCE')tags.append(button('Export compliance',open,'pending'))
 else if(b.externalState!=='IN_BETA_TESTING'&&b.audienceLabels?.some(t=>['External','Public link'].includes(t)))tags.append(button('External pending',open,'pending'))
 if(!tags.children.length)tags.append(button(status(b)||'Check access',open,'neutral'))
 return tags
}
function audienceText(b){
 const terms=[]
 if(b.expired)return 'Expired'
 if(b.internalState==='IN_BETA_TESTING')terms.push('Internal')
 if(b.externalState==='IN_BETA_TESTING')terms.push('External')
 if(b.audienceLabels?.includes('Public link'))terms.push('Public link')
 if(['WAITING_FOR_BETA_REVIEW','IN_BETA_REVIEW'].includes(b.externalState))terms.push('In review')
 return terms.join(' + ')||status(b)
}
const groupLabel=g=>g.internal?'Internal':g.public?'External · Public link':'External · Private'
const lockedGroup=g=>g.owner||g.automatic
const activeBuild=b=>b&&!b.expired&&b.state==='VALID'
const canExternal=b=>activeBuild(b)&&b.audience==='APP_STORE_ELIGIBLE'
function personLabel(t){return t.email||(t.invite==='PUBLIC_LINK'?'Public tester':'Tester')+' · '+t.id.slice(-6)}
async function liveBuild(a,b){
 if(!b||b.appleID)return b
 const fresh=await betaRequest({id:a.id,action:'list'})
 const match=fresh.builds.filter(x=>betaMatch(x,b))
 if(match.length!==1)throw Error('Build changed. Check all builds.')
 return match[0]
}
function audienceState(a,b,group){
 return ownerRequest('audience',{op:'load',id:a.id,build:b?.appleID,group:group?.id})
}
function manageAudience(a,b,g){
 return loadCard(g?.name||'Testers & groups',async()=>{
  const selected=await liveBuild(a,b)
  const state=await audienceState(a,selected,g)
  const build=state.build
  const nodes=[reviewIdentity(state,build)]
  if(!state.pinned)nodes.push(notice('Read only · Set up the owner on your Mac.'))
  if(g)return [...nodes,...groupControls(a,state)]
  if(build){
   nodes.push(audienceBadges(a,{...build,audienceLabels:state.groups.filter(x=>x.public&&state.assigned.includes(x.id)).map(()=> 'Public link')},()=>betaBuild(a,build)))
   if(build.audience==='INTERNAL_ONLY')nodes.push(notice('This upload is internal only. External testing needs a new eligible upload.'))
   if(activeBuild(build)&&state.pinned)nodes.push(primary('Invite by email',()=>chooseAudience(a,state)))
  }
  const assigned=state.groups.filter(x=>state.assigned.includes(x.id))
  const others=state.groups.filter(x=>!state.assigned.includes(x.id))
  function groupRow(item){
   const sub=groupLabel(item)+(item.automatic?' · All builds':'')
   return row(item.name,sub,item.owner?'Owner':state.assigned.includes(item.id)?'Assigned':'Manage',()=>manageAudience(a,build,item),{symbol:'Channels'})
  }
  if(assigned.length)nodes.push(heading('On this build'),...assigned.map(groupRow))
  if(others.length)nodes.push(heading(build?'Other groups':'Groups'),...others.map(groupRow))
  if(!state.groups.length)nodes.push(note('No groups yet.'))
  if(state.pinned)nodes.push(button('New group',()=>newGroup(a,state)))
  if(build){
   if(state.direct.length)nodes.push(heading('Individual testers'),...state.direct.map(t=>memberRow(a,state,t)))
   const outside=assigned.filter(x=>!x.internal)
   if(canExternal(build)&&(outside.length||state.direct.length)){
    const stage=build.externalState
    nodes.push(heading('External testing'))
    if(stage==='READY_FOR_BETA_SUBMISSION'){
     nodes.push(note('Review test notes before submitting to Apple.'),group(button('What to Test',()=>betaInfo(a,build)),
      button('Submit for Beta App Review…',()=>reviewAudience(a,state,'submit'))))
    }else if(['BETA_APPROVED','READY_FOR_BETA_TESTING'].includes(stage)&&build.autoNotify===false){
     nodes.push(primary('Notify assigned testers…',()=>reviewAudience(a,state,'notifyNow')))
    }else if(stage!=='IN_BETA_TESTING')nodes.push(note(stage.replaceAll('_',' ').toLowerCase()))
    if(typeof build.autoNotify==='boolean'){
     nodes.push(row('Notify testers when ready','External testers for this build',build.autoNotify?'On':'Off',
      ()=>reviewAudience(a,state,'notify',{enabled:!build.autoNotify})))
    }
   }
  }
  nodes.push(appleLink(a))
  return nodes
 })
}
function accessOptions(a,s){
 if(!s.pinned)return [reviewIdentity(s,s.build),notice("Set up the owner on the workspace Mac before inviting testers.")]
 const rows=[]
 if(canExternal(s.build))rows.push(row('This build only',betaLabel(s.build),'Email',()=>inviteForm(a,s)))
 for(const g of s.groups.filter(g=>!lockedGroup(g)&&(!s.build||s.assigned.includes(g.id)))){
  rows.push(row(g.name,groupLabel(g)+' · Group access','Email',async()=>{
   const data=await audienceState(a,s.build,g)
   if(data.protected)throw Error('Owner group is protected.')
   inviteForm(a,data)
  }))
 }
 return [reviewIdentity(s,s.build),...rows,button('New group',()=>newGroup(a,s)),
  ...(!rows.length?[note('Choose a manual group. The owner group stays private.')]:[])]
}
function chooseAudience(a,s){show('Invite by email',...accessOptions(a,s))}
function audienceInvites(a,b){
 return loadCard('Invite by email',async()=>{
  const s=await audienceState(a,await liveBuild(a,b))
  return accessOptions(a,s)
 })
}
function newGroup(a,s){
 const name=el('input')
 name.placeholder='Group name';name.maxLength=64;name.setAttribute('aria-label','Group name')
 let inside=false
 const types=group()
 function choose(value){
  inside=value
  ;[...types.children].forEach((b,i)=>b.setAttribute('aria-pressed',value===(i===0)))
  help.textContent=inside?'For App Store Connect users.':'Private invitations. External testing may need Apple review.'
 }
 const help=note('')
 types.append(button('Internal',()=>choose(true)),button('External',()=>choose(false)))
 choose(!s.groups.some(g=>g.internal))
 show('New group',reviewIdentity(s),name,types,help,note('New groups are empty and receive builds manually.'),
  primary('Review group',()=>reviewAudience(a,s,'createGroup',{groupName:name.value.trim(),internalGroup:inside})))
}
function memberRow(a,s,t){
 return row(personLabel(t),[t.state.replaceAll('_',' ').toLowerCase(),t.invite==='PUBLIC_LINK'?'Public link':''].filter(Boolean).join(' · '),
  t.owner?'Owner':'Details',()=>{
   const scope=s.group?s.group.name:betaLabel(s.build)
   const nodes=[factBlock(personLabel(t),scope),note(t.state.replaceAll('_',' ').toLowerCase())]
   if(!t.owner&&s.pinned&&!s.protected&&(s.group||activeBuild(s.build))){
    nodes.push(button(s.group?'Remove from group…':'Remove from build…',()=>reviewAudience(a,s,s.group?'removeTester':'removeDirect',{tester:t.id}),'beta-danger'))
   }
   show('Tester',...nodes)
  })
}
function inviteForm(a,s){
 const emails=el('textarea')
 emails.rows=3;emails.autocapitalize='off';emails.spellcheck=false;emails.autocomplete='off'
 emails.placeholder='One email per line';emails.setAttribute('aria-label','Email addresses')
 const nodes=[reviewIdentity(s,s.group?null:s.build)]
 if(s.group){
  nodes.push(factBlock(s.group.name,groupLabel(s.group)),note('Includes all assigned builds and future builds added to this group.'))
  if(s.group.internal)nodes.push(note('Use an existing internal tester for this app.'),appleLink(a))
 }else nodes.push(note('External invitation · Only this build.'))
 const review=primary('Review invitations',()=>reviewAudience(a,s,s.group?'invite':'inviteDirect',{emails:emails.value.split(/[\s,;]+/).filter(Boolean)}))
 emails.oninput=()=>review.disabled=!emails.value.trim()
 emails.oninput()
 show('Invite by email',...nodes,emails,note('Up to 10 addresses.'),review)
}
function groupControls(a,s){
 const g=s.group,b=s.build,attached=s.assigned.includes(g.id),people=s.roster.people
 const active=s.roster.builds.filter(x=>!x.expired)
 const nodes=[factBlock(g.name,groupLabel(g)+' · '+countLabel(people.length,'tester')+' · '+countLabel(active.length,'current build'))]
 if(s.protected)nodes.push(notice(g.automatic?'This group receives all builds. Manage automatic distribution in App Store Connect.':'Owner group · Protected'))
 if(s.pinned&&!s.protected){
  if(activeBuild(b)){
   if(attached)nodes.push(button('Remove build '+b.number+' from group…',()=>reviewAudience(a,s,'removeBuild'),'beta-danger'))
   else if(g.internal||canExternal(b))nodes.push(primary('Add build '+b.number+' to group',()=>reviewAudience(a,s,'addBuild')))
   else nodes.push(note('This build cannot go to an external group.'))
  }
  nodes.push(group(button('Invite by email',()=>inviteForm(a,s)),button('Rename',()=>{
   const input=el('input')
   input.value=g.name;input.maxLength=64;input.setAttribute('aria-label','Group name')
   show('Rename group',reviewIdentity(s),input,primary('Review name',()=>reviewAudience(a,s,'renameGroup',{groupName:input.value.trim()})))
  })))
  if(!g.internal){
   nodes.push(row('Public link',g.public?(g.limit?'Up to '+g.limit+' testers':'No custom limit'):'Invitation only',g.public?'On':'Off',()=>linkForm(a,s)))
   if(g.public&&/^https:\/\/testflight\.apple\.com\/join\/[A-Za-z0-9]+$/.test(g.url)){
    nodes.push(code(g.url))
    if(navigator.clipboard?.writeText)nodes.push(button('Copy public link',async()=>{
     try{await navigator.clipboard.writeText(g.url);warn('Link copied.')}
     catch{warn('Select the link above to copy it.')}
    }))
   }
  }
 }
 if(people.length)nodes.push(heading('Testers'),...people.map(t=>memberRow(a,s,t)))
 if(active.length)nodes.push(heading('Assigned builds'),...active.map(x=>row(betaLabel(x),time(x.date),audienceText(x),()=>manageAudience(a,x,g))))
 nodes.push(appleLink(a))
 return nodes
}
function linkForm(a,s){
 const limit=el('input')
 limit.type='number';limit.min='1';limit.max='10000';limit.value=String(s.group.limit||25)
 limit.setAttribute('aria-label','Public tester limit')
 show('Public link',factBlock(s.group.name,'External group'),note('Anyone with the link who meets Apple’s criteria may join this group.'),
  heading('Public tester limit'),limit,primary(s.group.public?'Review limit':'Review public link',()=>reviewAudience(a,s,'link',{enabled:true,limit:limit.valueAsNumber})),
  ...(s.group.public?[button('Disable public link…',()=>reviewAudience(a,s,'link',{enabled:false}),'beta-danger')]:[]))
}
const audienceActions={createGroup:'Create group',renameGroup:'Rename group',addBuild:'Add build',removeBuild:'Remove build',
 invite:'Invite to group',inviteDirect:'Invite to build',removeTester:'Remove from group',removeDirect:'Remove from build',
 link:'Change public link',submit:'Submit for Beta App Review',notify:'Change notifications',notifyNow:'Notify all assigned testers'}
async function reviewAudience(a,s,action,edits={}){
 const request={id:a.id,op:'review',action,build:s.build?.appleID,group:action==='createGroup'?undefined:s.group?.id,...edits}
 const active=panel.firstChild
 const t=await ownerRequest('audience',request)
 if(!active?.isConnected)return
 const title=audienceActions[action],nodes=[reviewIdentity(t)]
 if(t.group)nodes.push(factBlock(t.group.name,groupLabel(t.group)))
 if(t.groupName)nodes.push(factBlock(t.groupName,t.internalGroup?'Internal · Manual':'External · Manual'))
 if(t.emails.length)nodes.push(heading('Invite '+countLabel(t.emails.length,'tester')),...t.emails.map(note))
 if(action==='link')nodes.push(notice(t.enabled?'Public sign-up · Limit '+t.limit+'. Anyone with the link may be eligible for current and future builds.':'Close sign-up. Existing members stay in the group.'))
 if(action==='notify')nodes.push(notice(t.enabled?'Apple can automatically invite external testers when this build becomes available.':'Disable automatic notifications for this build.'))
 if(action==='notifyNow')nodes.push(notice('Apple will notify everyone assigned to this build, including internal groups. Remove groups you want to exclude before continuing.'))
 if(action==='submit'||action==='notify'||action==='notifyNow')nodes.push(...t.affectedGroups.map(g=>factBlock(g.name,groupLabel(g))))
 if(action==='submit')nodes.push(notice('Submit this build to Apple for external beta review. Approval may make it available to the listed groups and testers.'))
 if(action==='invite')nodes.push(notice('Group members receive all assigned builds, including future additions.'))
 if(action==='inviteDirect')nodes.push(note('Only this build. External testing may require Apple review.'))
 if(action==='addBuild')nodes.push(notice(t.group.public?'Public group. Eligible link testers may receive this build.':'This build may become available to everyone in the group.'))
 if(action.startsWith('remove'))nodes.push(note('Other assignments stay unchanged. Installed copies may keep working.'))
 if(t.targets.length)nodes.push(heading('Affected builds'),...t.targets.map(b=>el('div',betaLabel(b),'beta-target')))
 if(t.people.length)nodes.push(heading(countLabel(t.people.length,'tester')),...t.people.map(t=>note(personLabel(t))))
 if(t.targets.some(b=>b.autoNotify)&&['submit','addBuild','invite','inviteDirect'].includes(action))nodes.push(note('Apple notifications are enabled for external testing.'))
 ownerConfirm(t,'Review · '+title,nodes,title,async(phrase,visible)=>{
  const r=await ownerRequest('audience',{op:'confirm',id:a.id,action,token:t.token,phrase})
  if(!visible())return
  await go('Releases',a.id)
  const message=t.emails.length?r.verifiedEmails.length+' of '+t.emails.length+' verified. Check Apple for invitation and acceptance status.':
    action==='notifyNow'&&r.accepted?'Apple accepted the notification. Delivery to each inbox is unconfirmed.':
    action==='submit'&&r.verified?'Submission recorded. Check Apple’s current review state.':title+' · '+(r.verified?'Verified':'Unconfirmed')
  const current=byID(a.id)||a
  show(r.verified?'Verified with Apple':'Check before retrying',reviewIdentity(t),note(message),
   ...t.emails.map(email=>factBlock(email,r.verifiedEmails.includes(email)?'Access verified':'Check access')),
   ...(!r.verified?[notice('Apple did not confirm every change. Check current access before trying again.')]:[]),
   primary('Check access',()=>manageAudience(current,s.build)),appleLink(current))
 })
}
