const updateNames={
 localAhead:'Newer in Xcode',appleAhead:'Newer on TestFlight',different:'Different local versions',
 same:'Version and build match',unreleased:'Upload awaiting distribution',first:'First build',
 compliance:'Export compliance needed',rejected:'Beta review rejected',review:'In Beta App Review',notify:'Ready to notify testers',
 processing:'Apple is processing',expired:'Beta expired',expiring:'Expires soon',failed:'Upload failed',
 unknown:'Check build versions',appleOnly:'No local build found'
}
const updateFor=a=>db.updates?.find(u=>u.id===a.id)
const updateNeeded=u=>u&&['localAhead','appleAhead','different','unreleased','expired','expiring','failed','compliance','rejected','notify'].includes(u.state)
const versionLabel=b=>b?b.version+' ('+b.number+')':'—'
function updateSummary(a){
 const u=updateFor(a)
 if(!u)return 'Check for updates'
 return updateNames[u.state]||'Check for updates'
}
function updateRow(a){
 const u=updateFor(a)
 const target=u.state==='localAhead'?u.best:u.latest
 const label=target?' · '+(u.best&&u.latest&&u.best.version!==u.latest.version?versionLabel(target):'Build '+target.number):''
 return row(a.name,updateSummary(a)+label,'Review',()=>updatePanel(a),a)
}
function shippingEntry(){
 const apps=db.apps.filter(a=>a.canRelease)
 if(!apps.length||db.inventoryOnly)return []
 return [row('Ship to me',countLabel(apps.length,'app')+' · Private TestFlight','Choose',()=>{
  show('Ship to me',...apps.map(a=>{
   const live=updateFor(a)?.live
   return row(a.name,live?'Live · '+versionLabel(live):a.bundle,'Open',()=>updatePanel(a),a)
  }))
 },{symbol:'Releases'})]
}
function updatesList(){
 const apps=db.apps.filter(a=>updateNeeded(updateFor(a)))
 const machines=db.xcodes?.filter(m=>m.behind)||[]
 show('Updates',...shippingEntry(),...(apps.length?[heading('Apps'),...apps.map(updateRow)]:[note('No app updates detected in the current inventory.')]),
  ...(machines.length?[heading('Xcode versions'),...machines.map(xcodeRow)]:[]),
  ...productionEntry(),
  button('Check individual apps',()=>go('Apps')))
}
function updateCard(a){
 const u=updateFor(a)
 const versions=u?.best&&u.latest&&u.best.version===u.latest.version?
  (u.best.number===u.latest.number?'Xcode and TestFlight':'Build '+u.best.number+' vs '+u.latest.number):
  (u?.best?versionLabel(u.best)+' vs '+versionLabel(u.latest):'TestFlight '+versionLabel(u?.latest))
 const card=row(updateSummary(a),versions,updateNeeded(u)?'Review':'Updates',()=>updatePanel(a),{symbol:'Releases'})
 card.classList.add('update-row')
 return card
}
function updatePanel(a,refresh=false){
 return loadCard('Updates',async()=>{
  let app=byID(a.id)||a,u=updateFor(a),issue=db.catalog?.issue
  if(refresh||!u){
   const check=await ownerRequest('update',{op:'refresh',id:a.id,rescan:refresh==='scan'})
   app=check.app;u=check.update;issue=check.issue
   const index=db.apps.findIndex(x=>x.id===app.id)
   if(index>=0)db.apps[index]=app
   if(u)db.updates=[...(db.updates||[]).filter(x=>x.id!==u.id),u]
  }
  const nodes=[reviewIdentity(app),heading(updateNames[u.state]),
   machineFacts([['Xcode',versionLabel(u.best)],['Latest upload',versionLabel(u.latest)],['Live on TestFlight',versionLabel(u.live)],['Expires',u.expires?time(u.expires):null]])]
  if(app.canRelease){
   nodes.push(actionsGrid(primary('Review update',()=>releaseReview(app,'ship')),button('Review dry run',()=>releaseReview(app,'dry-run'))),
    button('Release activity',()=>releaseProgress(app)))
  }
  if(app.checkedAt)nodes.push(note('Apple checked '+time(app.checkedAt)))
  if(issue)nodes.push(notice(issue))
  if(u.conflict)nodes.push(notice('The project and compiled builds differ. Check the release commit before shipping.'))
  if(u.state==='appleAhead')nodes.push(note('On your iPhone, open '+app.name+' in TestFlight and tap Update for '+versionLabel(u.live)+'. Source files stay unchanged.'),externalLink('TestFlight in the App Store ↗','https://apps.apple.com/app/testflight/id899247664'))
  if(u.state==='compliance')nodes.push(notice('Resolve export compliance for this build in App Store Connect before distributing it.'),appleLink(app))
  if(u.state==='rejected')nodes.push(notice('Check Apple’s review notes in App Store Connect before resubmitting.'),appleLink(app))
  if(u.state==='expiring'||u.state==='expired')nodes.push(note('Ship a new build to continue testing.'))
  const latest=app.builds.find(b=>b.platform==='IOS'&&b.version===u.latest?.version&&b.number===u.latest?.number)
  if(latest)nodes.push(row('Build '+latest.number+' · '+latest.version,audienceText(latest),'Manage',()=>betaBuild(app,latest),app))
  nodes.push(...productionRows(app))
  if(latest&&['unreleased','notify'].includes(u.state))nodes.push(primary(u.state==='notify'?'Review notification':'Choose testers & groups',()=>manageAudience(app,latest)))
  if(!app.canRelease){
   nodes.push(heading('Enable updates'),note('On the workspace Mac, open Apps on this Mac. Select the project and choose Set up releases. Then approve release reviews under Machines.'))
  }
  if(app.linked)nodes.push(button('Compare source',()=>compareApp(app,{mode:'upstream'})))
  if(u.sources.length)nodes.push(heading('Xcode projects & builds'))
  for(const s of u.sources){
   const labels=[s.project&&!(s.checkouts?.length>1)?'Project '+versionLabel(s.project):'',s.local?s.kind+' '+versionLabel(s.local):'',
    s.edited?'Local edits':'',s.ahead?'Unpushed commits':'',s.behind?'Behind upstream':''].filter(Boolean)
   nodes.push(factBlock(s.host+(s.online?' · ':' · Offline · ')+time(s.at),labels.join(' · ')))
   if(s.checkouts?.length>1)nodes.push(machineFacts(s.checkouts.map(p=>[p.branch||p.head||'Project',versionLabel(p.project)])))
   if(s.rehearsal)nodes.push(note('Dry run '+versionLabel(s.rehearsal)+' · Excluded from update checks'))
  }
  nodes.push(group(button('Refresh Apple',()=>updatePanel(app,'apple')),button('Rescan Mac',()=>updatePanel(app,'scan'))))
  if(!['compliance','rejected'].includes(u.state))nodes.push(appleLink(app))
  return nodes
 },refresh==='scan'?'Rescanning local projects and archives…':'Checking App Store Connect…')
}
async function releaseReview(a,action){
 const active=panel.firstChild
 const t=await ownerRequest('update',{op:'review',id:a.id,action})
 if(!active?.isConnected)return
 const dry=action==='dry-run'
 const nodes=[reviewIdentity(t),factBlock('Version '+t.version+' · Build '+t.number,t.branch+' · '+t.commit.slice(0,12)),
  machineFacts([['Destination',dry?'Local archive':'Owner only'],['Group',dry?null:t.group],['Tests','Required']]),
  notice(dry?'Test and archive locally. No upload or invitations.':'Upload a new build to Apple for the pinned owner only. Choose additional groups after verification.'),
  note('Local edits stay on your Mac. The reviewed commit must still match when the run starts.')]
 const u=updateFor(a)
 if(u?.best&&(u.best.version!==t.version||Number(u.best.number)>Number(t.number))){
  nodes.splice(2,0,notice('Newest local build '+versionLabel(u.best)+' differs from the release branch. This run uses '+versionLabel(t)+' from '+t.branch+'.'))
 }
 ownerConfirm(t,dry?'Review dry run':'Review update',nodes,dry?'Start dry run':'Ship to me only',async(phrase,visible)=>{
  await ownerRequest('update',{op:'confirm',id:a.id,token:t.token,phrase,action})
  if(!visible())return
  close()
  await releaseProgress(a)
 })
}
async function releaseProgress(a){
 const body=el('div')
 show('Release activity',reviewIdentity(a),body)
 async function refresh(){
  if(!body.isConnected)return
  try{
   const data=await ownerRequest('update',{op:'status',id:a.id})
   if(!body.isConnected)return
   body.replaceChildren(heading(data.active?'In progress':'Recent runs'),...data.records.map(r=>factBlock((r.mode==='dry-run'?'Dry run':'Release')+(r.number?' · Build '+r.number:''),
    [r.status,r.phase,r.commit].filter(Boolean).join(' · '))))
   if(!data.records.length&&!data.active)body.append(note('No runs yet.'))
   if(data.active)setTimeout(refresh,4000)
   else{
    const last=data.records[0]
    if(last?.status==='succeeded'&&last.mode==='ship'&&last.number&&last.version){
     body.append(primary('Choose testers for build '+last.number,async()=>{
      const live=await betaRequest({id:a.id,action:'list'})
      const matches=live.builds.filter(b=>b.platform==='IOS'&&b.version===last.version&&b.number===String(last.number))
      if(matches.length!==1||!betaEligible(matches[0]))throw Error('Build unavailable. Check TestFlight.')
      if(body.isConnected)await manageAudience(a,matches[0])
     }))
    }
    body.append(button('Check TestFlight',()=>updatePanel(a,'apple')))
   }
  }catch(e){body.replaceChildren(notice(e.message),button('Retry',refresh))}
 }
 await refresh()
}
function xcodeRow(m){
 const label=m.update?'App Store '+m.store:'Fleet '+m.latest
 const info=m.update?m.compatible===false?'This release requires macOS '+m.minimum+' or later.':
  'On '+m.host+', open the Mac App Store to check compatibility and update Xcode. Finish any active builds first.':
  'Another Mac uses a newer Xcode. Check the selected toolchain on '+m.host+'.'
 return row(m.host,'Xcode '+m.version+' · '+label,m.update?'Review update':'Compare',()=>show('Xcode on '+m.host,
  machineFacts([['Installed',m.version],['macOS',m.mac],['Newest on your Macs',m.latest],['US Mac App Store',m.store],['Requires macOS',m.minimum]]),
  note(info),externalLink('Open Xcode in the Mac App Store ↗','https://apps.apple.com/app/xcode/id497799835'),
  externalLink('Xcode releases ↗','https://developer.apple.com/xcode/resources/')),{symbol:'Machines'})
}
function updateAlerts(){
 const apps=db.apps.filter(a=>updateNeeded(updateFor(a)))
 const macs=db.xcodes?.filter(x=>x.behind)||[]
 if(!apps.length&&!macs.length)return []
 const summary=[apps.length?countLabel(apps.length,'app'):'',macs.length?countLabel(macs.length,'Mac'):''].filter(Boolean).join(' · ')
 return [row('Updates',summary+' to review','Review',updatesList,{symbol:'Releases'})]
}
