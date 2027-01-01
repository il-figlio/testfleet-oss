import {randomUUID} from 'node:crypto'
import {isDeepStrictEqual as same} from 'node:util'

// A review always targets Apple resources in one verified app. It is never a
// reusable permission to share a new upload or another member of a group.
export class AudienceError extends Error {}
function requireState(ok,message='Access changed. Refresh and review again.'){
 if(!ok)throw new AudienceError(message)
}
const id=value=>typeof value==='string'&&/^[a-zA-Z0-9-]{1,128}$/.test(value)
const order=(a,b)=>a.id.localeCompare(b.id)
const valid=b=>b&&!b.expired&&b.state==='VALID'
const external=b=>valid(b)&&b.audience==='APP_STORE_ELIGIBLE'
const hidden=g=>g.owner||g.automatic
const lower=x=>String(x).trim().toLowerCase()
const actions=['createGroup','renameGroup','addBuild','removeBuild','invite','removeTester','inviteDirect','removeDirect','link','submit','notify','notifyNow']
const single=['addBuild','removeBuild','inviteDirect','removeDirect','submit','notify','notifyNow']
const groupActions=['renameGroup','addBuild','removeBuild','invite','removeTester','link']
function unique(rows,key='id'){
 requireState(Array.isArray(rows)&&rows.every(r=>r&&id(r[key]))&&new Set(rows.map(r=>r[key])).size===rows.length)
 return rows
}
function members(rows){
 unique(rows)
 requireState(rows.every(x=>typeof x.owner==='boolean'&&typeof x.email==='string'))
 return rows.sort(order)
}
function limited(b){
 const {appleID,number,version,platform,date,expired,state,internalState,externalState,audience,autoNotify,expires}=b
 return {appleID,number,version,platform,date,expired,state,internalState,externalState,audience,autoNotify,expires}
}
function validEmail(value){
 return typeof value==='string'&&value.length<=254&&/^[A-Za-z0-9._%+'-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$/.test(value)&&
  !value.includes('..')&&!value.startsWith('.')&&!value.includes('.@')
}
function groupName(name,groups){
 requireState(typeof name==='string'&&name===name.trim()&&name.length>=1&&name.length<=64&&!/[\x00-\x1F\x7F]/.test(name),'Enter a group name of 1–64 characters.')
 requireState(!groups.some(g=>lower(g.name)===lower(name)),'That group name is already in use.')
 return name
}
export function audiences(work,call,{now=Date.now,audit=()=>{}}={}){
 const pending=new Map()
 let writing=false
 const lookup=key=>{
  const apps=work.apps().filter(a=>a.id===key)
  requireState(id(key)&&apps.length===1&&apps[0].bundle,'Unknown app.')
  return apps[0]
 }
 const request=(a,op,params={})=>call({...params,app:a.id,bundle:a.bundle,op})
 async function read(d){
  const a=lookup(d.id)
  requireState((d.build==null||id(d.build))&&(d.group==null||id(d.group)))
  const fresh=await request(a,'audiences',{build:d.build})
  requireState(fresh.id===a.id&&fresh.bundle===a.bundle&&fresh.name)
  const groups=unique(fresh.groups).sort(order)
  requireState(groups.every(g=>g.name&&['owner','internal','public','automatic'].every(k=>typeof g[k]==='boolean')))
  const byGroup=new Map(groups.map(g=>[g.id,g]))
  const builds=new Map(unique(fresh.builds,'appleID').map(b=>[b.appleID,b]))
  const build=builds.get(d.build)
  const group=byGroup.get(d.group)
  requireState((!d.build||build)&&(!d.group||group))
  const assigned=build?fresh.assigned:[]
  requireState(Array.isArray(assigned)&&assigned.every(g=>byGroup.has(g))&&new Set(assigned).size===assigned.length)
  const result={id:a.id,bundle:a.bundle,name:fresh.name,pinned:fresh.pinned===true,groups,assigned:assigned.sort(),
   direct:build?members(fresh.direct):[],build:build?limited(build):null,group:group||null}
  if(group){
   const roster=await request(a,'roster',{group:group.id})
   requireState(Array.isArray(roster.builds)&&roster.builds.every(k=>builds.has(k))&&new Set(roster.builds).size===roster.builds.length,
    'Apple returned an incomplete build list. Check the group before continuing.')
   const people=members(roster.people)
   result.roster={people,builds:roster.builds.sort().map(k=>limited(builds.get(k)))}
   if(build&&!group.automatic)requireState(assigned.includes(group.id)===roster.builds.includes(build.appleID))
   // Owner groups can have an app-specific name, even on the same team.
   result.protected=hidden(group)||(group.internal&&people.length===1&&people[0].owner)
  }
  return {result,fresh}
 }
 async function review(d){
  const action=d.action
  requireState(actions.includes(action))
  requireState(!single.includes(action)||id(d.build),'Select a build first.')
  requireState(groupActions.includes(action)?id(d.group):d.group==null)
  const {result:state}=await read(d)
  const {build,group,groups,assigned,direct,roster}=state
  requireState(state.pinned,'Check the owner pin on the workspace Mac before changing access.')
  if(group)requireState(!state.protected,'The owner group and automatic groups are protected. Create a manual group instead.')
  if(single.includes(action))requireState(valid(build)&&![build.version,build.platform].includes('?'),'Only valid, unexpired builds can be distributed.')
  const params={}
  if(group)Object.assign(params,{group:group.id,expectedGroup:group.name,internalGroup:group.internal})
  if(single.includes(action))Object.assign(params,{build:build.appleID,expectedNumber:build.number,expectedVersion:build.version,expectedPlatform:build.platform,expectedDate:build.date})
  const usesExternal=['inviteDirect','submit','notify','notifyNow'].includes(action)||action==='addBuild'&&!group.internal
  if(usesExternal){
   requireState(external(build),'This upload cannot be shared externally. Upload an App Store eligible build.')
   requireState(['READY_FOR_BETA_SUBMISSION','READY_FOR_BETA_TESTING','IN_BETA_TESTING','BETA_APPROVED','WAITING_FOR_BETA_REVIEW','IN_BETA_REVIEW'].includes(build.externalState),'Check export compliance and Beta App Review before sharing.')
  }
  let phrase=state.name
  const commands=[]
  let people=[]
  let targets=single.includes(action)?[build]:roster?.builds.filter(b=>!b.expired)||[]
  if(action==='createGroup'||action==='renameGroup'){
   params.groupName=groupName(d.groupName,groups)
   if(action==='createGroup'){
    requireState(typeof d.internalGroup==='boolean')
    params.internalGroup=d.internalGroup
    requireState(d.internalGroup||groups.some(g=>g.internal),'Create an internal group before an external one.')
   }
   phrase=params.groupName
  }else if(action==='link'){
   requireState(!group.internal&&typeof d.enabled==='boolean')
   params.enabled=d.enabled
   if(d.enabled){
    requireState(Number.isInteger(d.limit)&&d.limit>=1&&d.limit<=10000,'Set a public link limit from 1 to 10,000.')
    requireState(!group.public||group.limit!==d.limit)
    requireState(targets.some(b=>external(b)&&['IN_BETA_TESTING','READY_FOR_BETA_TESTING','BETA_APPROVED'].includes(b.externalState)),
     'Add an approved external build first.')
    params.limit=d.limit
   }else requireState(group.public)
   people=roster.people
  }else if(action==='addBuild'||action==='removeBuild'){
   requireState(assigned.includes(group.id)===(action==='removeBuild'))
   people=roster.people
   if(action==='addBuild'&&group.internal)requireState(['IN_BETA_TESTING','READY_FOR_BETA_TESTING'].includes(build.internalState),'This build isn’t ready for internal testing.')
  }else if(action==='invite'||action==='inviteDirect'){
   requireState(Array.isArray(d.emails)&&d.emails.length>=1&&d.emails.length<=10&&d.emails.every(validEmail),
    'Enter up to 10 email addresses.')
   const emails=d.emails.map(lower)
   requireState(new Set(emails).size===emails.length,'Each address must appear once.')
   const current=group?roster.people:direct
   for(const email of emails){
    requireState(!current.some(t=>lower(t.email)===email),'One of these testers already has access here.')
    const matches=members((await request(state,'findTester',{email})).people)
    requireState(matches.length<=1&&matches.every(t=>lower(t.email)===email),'Apple could not identify a unique tester.')
    if(group?.internal){
     requireState(matches.length===1,'Internal testers must already have App Store Connect access. Use an external group for other emails.')
     let eligible=false
     for(const g of groups.filter(g=>g.internal&&g.id!==group.id)){
      const other=await request(state,'roster',{group:g.id})
      if(members(other.people).some(t=>t.id===matches[0].id)){eligible=true;break}
     }
     requireState(eligible,'Add this person as an internal tester in App Store Connect first.')
    }
    commands.push({...params,email,tester:matches[0]?.id})
   }
   phrase=emails.length===1?emails[0]:state.name
  }else if(action==='removeTester'||action==='removeDirect'){
   const member=(group?roster.people:direct).find(t=>t.id===d.tester)
   requireState(member&&!member.owner,'The pinned owner cannot be removed.')
   params.tester=member.id
   people=[member]
   phrase=member.email||state.name
  }else if(action==='submit'||action==='notify'||action==='notifyNow'){
   const outside=groups.filter(g=>!g.internal&&assigned.includes(g.id))
   requireState(outside.length||direct.length,'Choose external testers or a group first.')
   if(action==='submit')requireState(build.externalState==='READY_FOR_BETA_SUBMISSION','Apple is not accepting a review submission for this build.')
   else if(action==='notifyNow'){
    requireState(build.autoNotify===false&&['BETA_APPROVED','READY_FOR_BETA_TESTING'].includes(build.externalState),
     'Only approved builds waiting for manual notification can use this action.')
    phrase='NOTIFY '+build.number
   }else {
    requireState(typeof d.enabled==='boolean'&&typeof build.autoNotify==='boolean'&&d.enabled!==build.autoNotify)
    params.enabled=d.enabled
   }
   people=[...direct]
   const audiences=action==='notifyNow'?groups.filter(g=>assigned.includes(g.id)||g.automatic):outside
   for(const g of audiences){
    const r=await request(state,'roster',{group:g.id})
    if(!g.automatic)requireState(r.builds?.includes(build.appleID))
    people.push(...members(r.people))
   }
   people=[...new Map(people.map(p=>[p.id,p])).values()].sort(order)
   if(action==='notifyNow')requireState(people.length>0,'No assigned testers found.')
  }
  if(!commands.length)commands.push(params)
  const affectedGroups=groups.filter(g=>action==='notifyNow'?(assigned.includes(g.id)||g.automatic):assigned.includes(g.id)&&!g.internal)
  const summary={action,id:d.id,name:state.name,bundle:state.bundle,group,targets,people,affectedGroups,
   emails:commands.map(c=>c.email).filter(Boolean),groupName:params.groupName,internalGroup:params.internalGroup,
   enabled:params.enabled,limit:params.limit,phrase}
  return {state,commands,summary}
 }
 async function plan(d){
  if(d.op==='load')return (await read(d)).result
  requireState(d.op==='review')
  const preview=await review(d)
  const token=randomUUID(),until=now()+120000
  for(const [k,t] of pending)if(t.until<=now()||t.d.id===d.id)pending.delete(k)
  pending.set(token,{d:structuredClone(d),preview,until})
  return {...preview.summary,token,until}
 }
 function check(d,state,commands){
  const {groups,group,roster,assigned,direct,build}=state
  switch(d.action){
   case 'addBuild':return assigned.includes(group.id)
   case 'removeBuild':return !assigned.includes(group.id)
   case 'createGroup':return groups.some(g=>g.name===d.groupName&&g.internal===d.internalGroup&&!g.public&&!g.automatic)
   case 'renameGroup':return group.name===d.groupName
   case 'link':return group.public===d.enabled&&(!d.enabled||group.limit===d.limit)
   case 'notify':return build.autoNotify===d.enabled
   case 'submit':return ['WAITING_FOR_BETA_REVIEW','IN_BETA_REVIEW','BETA_APPROVED','IN_BETA_TESTING','READY_FOR_BETA_TESTING'].includes(build.externalState)
   case 'removeTester':case 'removeDirect':return !(group?roster.people:direct).some(t=>t.id===d.tester)
   case 'invite':case 'inviteDirect':return commands.every(c=>(group?roster.people:direct).some(t=>lower(t.email)===c.email&&(!c.tester||t.id===c.tester)))
  }
 }
 async function confirm(d){
  const ticket=pending.get(d.token)
  pending.delete(d.token)
  requireState(!writing&&ticket&&ticket.d.id===d.id&&ticket.d.action===d.action&&ticket.until>now()&&d.phrase===ticket.preview.summary.phrase)
  writing=true
  const {action,id:appID}=ticket.d
  const event={action,appId:appID,build:ticket.preview.state.build?.number,source:'TestFlight',status:'Blocked'}
  try{
   const verified=await review(ticket.d)
   requireState(same(verified,ticket.preview)&&ticket.until>now())
   const {state,commands}=verified
   event.status='Check Apple'
   let attempted=0,accepted=false
   for(const command of commands){
    // A bulk add may partially succeed. Don't retry an ambiguous Apple write.
    if(ticket.until<=now())break
    try{
     if(attempted){
      // Check that the only change since review is the membership we just
      // requested. Stop before the next email if a build or group changed.
      const {result:current}=await read(ticket.d)
      const earlier=commands.slice(0,attempted)
      if(!check(ticket.d,current,earlier))break
      const initial=structuredClone(current)
      const previous=t=>!earlier.some(c=>c.email===lower(t.email))
      if(initial.roster)initial.roster.people=initial.roster.people.filter(previous)
      else initial.direct=initial.direct.filter(previous)
      if(!same(initial,state)||ticket.until<=now())break
     }
     attempted++
     const response=await request(state,action,command)
     if(action==='notifyNow')accepted=response?.accepted===true
    }catch{break}
   }
   const {result,fresh}=await read(ticket.d)
   work.refreshBuilds?.(fresh)
   const ok=action==='notifyNow'?accepted:check(ticket.d,result,commands)
   event.status=ok?(accepted?'Accepted':'Verified'):'Check Apple'
   const people=result.roster?.people||result.direct
   const verifiedEmails=commands.filter(c=>c.email&&people.some(t=>lower(t.email)===c.email&&(!c.tester||t.id===c.tester))).map(c=>c.email)
   return {verified:ok,accepted,attempted,verifiedEmails,build:result.build,group:result.group}
  }finally{
   writing=false
   audit({...event,at:now()})
  }
 }
 return {plan,confirm,busy:()=>writing}
}
