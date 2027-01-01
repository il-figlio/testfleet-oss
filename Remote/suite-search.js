// Keep the search index textual. Build only the visible rows so typing never
// downloads icons for unrelated apps or runs a command.
function paletteTerms(value){
 return String(value).normalize('NFKD').replace(/\p{M}/gu,'').toLowerCase().match(/[\p{L}]+|\d+(?:\.\d+)*/gu)||[]
}
function paletteMatches(query){
 const terms=paletteTerms(query),hits=[]
 if(query.trim()&&!terms.length)return hits
 const numbers=terms.filter(t=>/^\d+$/.test(t))
 const names=a=>[a.name,a.original,a.bundle]
 function offer(rank,fields,draw){
  if(terms.length){
   const words=paletteTerms(fields.filter(Boolean).join(' '))
   if(!terms.every(q=>words.some(w=>/^\d/.test(q)?w===q:w.includes(q))))return
  }
  hits.push({rank,draw})
 }
 for(const s of db.inventoryOnly?destinations:sections)offer(1,[s,workspaceTitle(s)],()=>row(workspaceTitle(s),'','',()=>go(s),{symbol:s}))
 if(terms.length&&!db.inventoryOnly)offer(1,['Updates','TestFlight','Xcode'],()=>row('Updates','Builds and Xcode','Review',updatesList,{symbol:'Releases'}))
 for(const e of inventory())offer(2,[e.name,e.bundle,...e.copies.flatMap(c=>[c.host,...c.builds.map(b=>b.number)])],()=>copyRow(e))
 for(const a of db.apps){
  const exact=terms.length&&names(a).some(name=>name&&paletteTerms(name).join(' ')===terms.join(' '))
  offer(exact?-1:2,names(a),()=>appRow(a))
  if(!terms.length)continue
  offer(4,[...names(a),'testers','groups','invites','emails'],()=>row(a.name,'Testers & groups','Manage',()=>manageAudience(a),a))
  offer(4,[...names(a),'updates','Xcode'],()=>updateRow(a))
  for(const b of a.builds){
   const rank=numbers.includes(String(b.number))?0:3
   offer(rank,[...names(a),'build',b.number,b.version,b.platform,status(b),audienceText(b)],()=>buildRow(a,b))
   if(betaEligible(b)&&b.platform==='IOS')offer(5,[...names(a),b.number,'feature flags'],()=>row(a.name+' · Build '+b.number,'Feature flags','Manage',()=>flagsPanel(a,b),a))
  }
 }
 if(terms.length){
  for(const m of db.machines)offer(2,[m.host,m.label,machineName(m),'Mac',m.online?'online':'offline'],()=>machineRow(m))
  for(const r of db.reports)offer(4,[r.app,r.build,'report',r.device,r.note,r.triage?.stage],()=>reportRow(r))
  for(const j of db.jobs)offer(5,[j.name,j.status,byID(j.appId)?.name,j.machine,j.build,j.version],()=>jobRow(j))
  for(const a of enabled()){
   for(const name of ['Investigate','Fix','Verify','Compare','Rename','Rebrand','Optimize','Prepare release','Review']){
    offer(6,[...names(a),name,'agent'],()=>row(name,a.name,'Agent',async()=>{
     const list=await api('actions',{id:a.id})
     task(a,list,list.actions.find(t=>t.name===name))
    },a))
   }
  }
 }
 return hits.sort((a,b)=>a.rank-b.rank)
}

function search(){
 if(!db)return
 const field=el('input'),results=el('div',null,'palette-results'),empty=note('No matches. Try an app name or build number.')
 field.type='search'
 field.placeholder='Apps, builds, reports, actions'
 field.setAttribute('aria-label','Search TestFleet')
 field.setAttribute('role','combobox')
 field.setAttribute('aria-autocomplete','list')
 field.setAttribute('aria-controls','palette-results')
 results.id='palette-results'
 results.setAttribute('role','listbox')
 results.setAttribute('aria-label','Matches')
 empty.setAttribute('role','status')
 let current=-1
 function activate(index){
  const buttons=results.children
  if(!buttons.length)return
  buttons[current]?.setAttribute('aria-selected','false')
  current=(index+buttons.length)%buttons.length
  const chosen=buttons[current]
  chosen.setAttribute('aria-selected','true')
  field.setAttribute('aria-activedescendant',chosen.id)
  chosen.scrollIntoView({block:'nearest'})
 }
 field.oninput=()=>{
  const matches=paletteMatches(field.value)
  current=-1
  field.removeAttribute('aria-activedescendant')
  field.setAttribute('aria-expanded',String(matches.length>0))
  results.hidden=!matches.length
  empty.hidden=matches.length>0
  results.replaceChildren(...matches.slice(0,50).map(({draw},i)=>{
   const b=draw()
   b.id='palette-match-'+i
   b.tabIndex=-1
   b.setAttribute('role','option')
   b.setAttribute('aria-selected','false')
   return b
  }))
  results.scrollTop=0
 }
 field.onkeydown=e=>{
  if(e.isComposing||!['ArrowDown','ArrowUp','Enter'].includes(e.key))return
  e.preventDefault()
  if(e.key==='Enter'){
   if(!e.repeat)results.children[Math.max(0,current)]?.click()
   return
  }
  activate(e.key==='ArrowDown'?current+1:current<0?-1:current-1)
 }
 field.oninput()
 show('Search',field,results,empty)
 field.focus()
}

async function compareApp(a,opts={}){
 const seq=generation
 const diff=await api('compare',{id:a.id,...opts})
 if(seq!==generation)return
 const builds=opts.mode==='builds',previous=opts.mode==='previous'
 const pair=builds?'Build '+opts.base+' → '+opts.head:previous?'Last commit':'Cached '+(opts.mode==='upstream'?diff.upstream:'origin/main')+' → Local'
 const count=(n,label)=>n+' '+label+(n===1?'':'s')
 const summary=el('div',null,'compare-summary')
 summary.append(note(a.name),heading(count(diff.commitCount,'commit')+' · '+count(diff.fileCount,'file')))
 if(builds){
  summary.append(note('Archive sources · '+(diff.from?.source==='embedded'&&diff.to?.source==='embedded'?'Embedded commits':'Includes declared commits')))
 }else if(!previous){
  summary.append(note(diff.ahead+' ahead · '+diff.behind+' behind origin/main'))
 }
 const nodes=[summary,heading('Draft notes'),code(diff.notes||'No draft notes')]
 if(diff.commitCount>diff.commits.length)nodes.push(note('Based on the latest '+diff.commits.length+' commits'))
 if(diff.files.length){
  nodes.push(heading('Changed files'))
  const labels={A:'Added',M:'Edited',D:'Removed',T:'Type changed'}
  for(const file of diff.files){
   const parts=file.path.split('/'),name=parts.pop()
   nodes.push(row(name,parts.join('/'),labels[file.status]||file.status,()=>show(name,note(pair),code(file.path))))
  }
  if(diff.fileCount>diff.files.length)nodes.push(note('Showing the first '+diff.files.length+' files'))
 }
 nodes.push(row('Source commits',pair,'Details',()=>show('Source commits',note(a.name+' · '+pair),code(diff.base+'\n→ '+diff.head),
  ...diff.commits.map(c=>note(c.sha.slice(0,8)+' · '+c.subject)))))
 // The cached checkout may have moved since release. Never imply these
 // warnings describe the content or testing status of a shipped build.
 if(diff.blockers.length||diff.local.length){
  const branch=diff.upstream?'Cached '+diff.upstream:'Cached upstream'
  nodes.push(row('Current checkout',branch,'Review',()=>show('Current checkout',note(a.name+' · '+branch),
   ...diff.blockers.map(note),...(diff.local.length?[heading('Uncommitted files'),code(diff.local.join('\n'))]:[]))))
 }
 show(pair,...nodes)
}
