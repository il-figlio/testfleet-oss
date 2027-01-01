import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {createContext,runInContext} from 'node:vm'

const script=readFileSync(new URL('./suite-lab.js',import.meta.url),'utf8')
const sample={id:'sample',bundle:'com.example.sample',name:'Sample'}
const other={id:'other',bundle:'com.example.other',name:'Sample'}
const older={bundle:sample.bundle,build:'4',version:'0.9'}
const newer={bundle:sample.bundle,build:'5',version:'1.0'}
const selected={number:'5',version:'1.0'}
// Exercise the actual Lab page, user actions, and device picker with no
// browser, simulator, user data, network requests or Apple credentials.
function fixture(){
 const db={apps:[other,sample],reports:[]}
 const lab={apps:[older,newer],runs:[],types:['iPhone 17 Pro'],runtime:'iOS',devices:[]}
 const page=[],runs=[]
 const el=(_,textContent)=>({
  textContent,children:[],append(...items){this.children.push(...items)},
  replaceChildren(...items){this.children=items},setAttribute(){},querySelectorAll(){return []}
 })
 const button=(label,click)=>({...el('button',label),click})
 const context=createContext({
  db,generation:0,byID:id=>db.apps.find(a=>a.id===id),
  el,button,primary:button,$:()=>({}),note:t=>el('p',t),heading:t=>el('h2',t),time:()=>'',group:(...children)=>({...el(),children}),
  add:(...items)=>page.push(...items),row:(label,sub,tag,click)=>({...button(label,click),tag}),
  api:async(op,data)=>{
   if(op==='lab')return lab
   assert.equal(op,'run')
   runs.push(JSON.parse(JSON.stringify(data)))
   return {started:true}
  },
  go:(view,id,report,build)=>{assert.equal(view,'Lab');return open(id,report,build)}
 })
 runInContext(script,context)
 async function open(id=sample.id,report=null,build=selected){
  page.length=0
  context.selected=id
  context.selectedBuild=build
  await context.lab(++context.generation,report)
 }
 const plans=()=>page.filter(r=>r.tag==='Test')
 return {db,lab,page,runs,open,plans,context}
}

test('Lab confirms device selection before upgrading an installed version',async()=>{
 const f=fixture()
 await f.open()
 assert.deepEqual(f.plans().map(r=>r.textContent),['Clean install · Build 5','Upgrade · Build 4 → 5'])
 const picker=f.plans()[1]
 assert.equal(!!picker.disabled,false)
 let panel
 f.context.show=(_, ...items)=>{panel=items.at(-1)}
 picker.click()
 const confirm=panel.children.at(-1).children.at(-1)
 assert.equal(confirm.textContent,'Run on iPhone 17 Pro')
 assert.deepEqual(f.runs,[])
 await confirm.click()
 assert.deepEqual(f.runs,[{id:sample.id,build:'5',version:'1.0',previous:'4',
  devices:['iPhone 17 Pro'],confirmed:true}])
})

test('Lab omits ambiguous baselines and mismatched version targets',async()=>{
 const f=fixture()
 f.lab.apps.push(older)
 await f.open()
 assert.equal(f.plans().length,1)
 await f.open(sample.id,null,{number:'5',version:'9'})
 assert.equal(f.plans().length,0)
})
test('Peach links are global only and wait for a click',async()=>{
 const f=fixture()
 let opened
 const url='https://peachsim.com/sim/demo'
 f.context.window={location:{assign:u=>{opened=u}}}
 f.lab.peach={recent:[{status:'Ready',event:'main',sha:'a'.repeat(40),url}],reused:0,estimated:0}
 await f.open()
 assert.equal(f.page.some(r=>r.tag==='Open'),false)
 await f.open(null,null,null)
 assert.equal(opened,undefined)
 f.page.find(r=>r.tag==='Open').click()
 assert.equal(opened,url)
})
