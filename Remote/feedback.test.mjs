import test from 'node:test'
import assert from 'node:assert/strict'
import {appleInbox,imageData} from './feedback.mjs'

test('only Apple reports with collector-generated IDs appear in the inbox',()=>{
 const r={id:'a'.repeat(36),source:'TestFlight',images:[]}
 assert.deepEqual(appleInbox().reports,[])
 assert.deepEqual(appleInbox({apple:'Connected',appleTime:1,extra:true,
  reports:[r,{...r,source:'Other'},{...r,id:'invalid'}]}),{apple:'Connected',appleTime:1,reports:[r]})
})
test('invalid screenshot names are rejected',()=>{
 for(const name of ['../index.json','a'.repeat(36)+'-0.img/other','123-0.img'])assert.throws(()=>imageData(name))
})
