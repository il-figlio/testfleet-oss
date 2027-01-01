function flagsPanel(a,b){
 return loadCard('Feature flags',async()=>{
  const selected=await liveBuild(a,b)
  const state=await ownerRequest('flags',{op:'load',id:a.id,build:selected.appleID})
  const keys=Object.keys(state.flags).sort()
  const nodes=[reviewIdentity(state,b),note('Affects this build only, across all groups. The app must read these flags.')]
  if(keys.length)nodes.push(heading('Revision '+state.revision),...keys.map(key=>row(key,'',state.flags[key]?'On':'Off',()=>flagEditor(a,b,state,key))))
  else nodes.push(factBlock('No flags yet','The app uses its built-in defaults.'))
  nodes.push(primary('Add flag',()=>flagEditor(a,b,state)),button('Connect this build',()=>flagConnection(state)))
  return nodes
 })
}
function flagEditor(a,b,s,key){
 const name=el('input')
 name.placeholder='e.g. newLighting';name.setAttribute('aria-label','Flag key')
 name.value=key||'';name.readOnly=!!key
 const buttons=group()
 let value=key?s.flags[key]:false
 const review=primary('Review change',async()=>{
  const t=await ownerRequest('flags',{op:'review',id:s.id,build:s.build,revision:s.revision,key:name.value.trim(),value})
  if(!review.isConnected)return
  const label=v=>v===null?'App default':v?'On':'Off'
  ownerConfirm(t,'Review feature flag',[reviewIdentity(t,b),factBlock(t.key,label(t.before)+' → '+label(t.value)),
   note('Publishes to this private workspace. Connected apps see it on their next fetch.')],'Publish flag',async(_,visible)=>{
   await ownerRequest('flags',{op:'confirm',id:s.id,build:s.build,token:t.token})
   if(!visible())return
   close();await flagsPanel(a,b)
  })
 })
 function select(v){
  value=v
  ;[...buttons.children].forEach((x,i)=>x.setAttribute('aria-pressed',v===[false,true,null][i]))
  review.disabled=!name.value.trim()||(key&&value===s.flags[key])
 }
 buttons.append(button('Off',()=>select(false)),button('On',()=>select(true)))
 if(key)buttons.append(button('Use app default',()=>select(null)))
 name.oninput=()=>select(value)
 select(value)
 show(key?'Edit flag':'New flag',reviewIdentity(s,b),name,buttons,review)
}
function flagConnection(s){
 const endpoint='/features/'+s.bundle+'/IOS/'+s.version+'/'+s.number+'.json'
 const payload={schema:1,bundle:s.bundle,platform:'IOS',version:s.version,number:s.number,revision:s.revision,flags:s.flags}
 const sample=Object.keys(s.flags)[0]||'newLighting'
 show('Connect this build',heading('Private endpoint'),note('Only devices on your owner connection can reach this URL.'),code(location.origin+endpoint),
  heading('Swift integration'),note('Add the TestFleetFlags package product to your iOS target. Check the switch in your app code.'),
  code('import TestFleetFlags\n\nlet config = await TestFleetFlags.load(\n    from: URL(string: "' + location.origin + '")!\n)\nlet enabled = config.enabled("'+sample+'")'),
  ...(s.revision?[heading('Read-only snapshot'),note('For other testers, publish this JSON from your own HTTPS host at the same path and use that host in the app. Keep credentials and private data out of flag names.'),
   code(JSON.stringify(payload,null,2))]:[]))
}
