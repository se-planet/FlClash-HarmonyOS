import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { TrafficHistory, mergeHistory, historyRank, pruneHistory } from '../../ohos/entry/src/main/ets/domain/TrafficHistory.ts'

const now = new Date(2026, 2, 1, 10).valueOf()
const row = {at: now, app: 'org.example.test', domain: 'ExAmple.org', node: '香港', up: 2, down: 10}
const rank = (book, field) => historyRank(book, '2026-02-01', '2026-03-01', field)
test('日周月跨界，三种排行独立，批次按大整数字符串去重', () => {
  const book = new TrafficHistory()
  const batch = {id:'99999999999999999',entries:[row,{...row,at:now-86400000,direct:true}]}
  assert.ok(mergeHistory(book,'a',batch,now))
  assert.equal(mergeHistory(book,'a',batch,now),false)
  assert.equal(mergeHistory(book,'a',{...batch,id:'2'},now),false)
  assert.ok(mergeHistory(book,'a',{...batch,id:'100000000000000000'},now))
  assert.ok(mergeHistory(book,'b',{...batch,id:'1'},now))
  for (const i of [0,1,2]) assert.equal(rank(book,i).reduce((n,v)=> n+v.up+v.down,0),72)
  assert.equal(historyRank(book,'2026-02-28','2026-02-28',2)[0].name,'直连')
  assert.equal(rank(book,1)[0].name,'example.org')
  assert.equal(pruneHistory(book,now+29*86400000),true)
  assert.equal(book.days.length,1)
})
test('高基数保留余量，明细不写入地址、端口、凭据与流标识', () => {
  const book = new TrafficHistory()
  const entries = Array.from({length:100},(_,i)=>({...row,app:'uid.'+i,flow:'012345678',node:'https://user:pw@host',
    local:'::1', port:45678,domain:'10.23.45.67'}))
  mergeHistory(book,'a',{id:'1',entries},now)
  assert.equal(rank(book,0).length,65)
  assert.equal(rank(book,0)[0].down,360)
  assert.equal(rank(book,2)[0].name,'未知节点')
  assert.equal(rank(book,1)[0].name,'未知域名')
  assert.doesNotMatch(JSON.stringify(book),/012345678|45678|10\.23|::1|user|pw/)
  for (const up of [-1,0.5,Infinity,Number.MAX_SAFE_INTEGER]) {
    assert.throws(()=>mergeHistory(new TrafficHistory(),'a',{id:'2',entries:[{...row,up}]},now))
  }
})

function harness() {
  const source = ['storage/HistoryStore','service/UsageRecorder'].map(file=>
    readFileSync(new URL('../../ohos/entry/src/main/ets/'+file+'.ets',import.meta.url),'utf8')
      .replace(/^import .*$/gm,'').replace(/^export /gm,'')).join('\n')
  const state = {files:{},ops:[],uid:123,query:0,seq:0,fail:false,entry:{...row,at:Date.now(),app:undefined,flow:'42',
    local:'10.0.0.1',port:1234,remote:'10.0.0.2',peer:443,protocol:'TCP'}}
  const vault = {
    async library(){return {privacy:!!state.private}},
    async withStoreLock(scope,fn){assert.equal(scope,'usage');return fn()},
    async read(name,empty){return structuredClone(state.files[name]??empty)},
    async save(name,value,valid){
      if (valid) assert.ok(await valid())
      if (state.fail) throw Error('disk')
      state.files[name]=structuredClone(value)
    }
  }
  const core=async req=>{
    state.ops.push(req.op)
    if (req.op==='usage.ack') assert.equal(state.files['traffic-history'].last,req.target)
    if (req.op==='usage.take') return {id:String(state.seq),entries:state.seq?(state.entries || [state.entry]).map(entry=>({...entry})):[]}
    return true
  }
  const connection={ProtocolType:{PROTO_TYPE_TCP:6,PROTO_TYPE_UDP:17},async getConnectOwnerUid(proto,local,remote){
    state.query++
    assert.equal(proto,6); assert.equal(local.port,1234); assert.equal(remote.port,443)
    if (state.uid===null) throw Error('permission')
    return state.uid
  }}
  const kit = new Function('TrafficHistory','mergeHistory','pruneHistory','id','core','connection','bundleManager',
    stripTypeScriptTypes(source)+'\nreturn {UsageRecorder,changeHistory,recordHistory,readHistory}')(
      TrafficHistory,mergeHistory,pruneHistory,()=>String(++state.serial).padStart(32,'0'),core,connection,
      {async getBundleNameByUid(){throw Error('permission')}})
  state.serial=0
  const recorder = new kit.UsageRecorder()
  return {state,kit,vault,recorder,sample:()=>recorder.sample(vault,'epoch',()=>true)}
}
test('默认关闭，不发请求；持久化失败不确认，重放不重复计费，UID 权限回退',async()=>{
  const {state,kit,vault,sample}=harness()
  await sample()
  assert.deepEqual(state.ops,[])
  await kit.changeHistory(vault,true)
  await sample()
  assert.deepEqual(state.ops,['usage.take'])
  state.seq=1; state.fail=true
  await assert.rejects(sample(),/disk/)
  assert.ok(!state.ops.includes('usage.ack'))
  state.fail=false
  await sample(); await sample()
  assert.equal(state.ops.at(-1),'usage.ack')
  state.entry.local=undefined; state.seq=2
  await sample()
  assert.equal(state.query,1)
  const rows=historyRank((await kit.readHistory(vault)).book,'','9999',0)
  assert.equal(rows[0].name,'UID 123')
  assert.equal(rows[0].down,20)
  await kit.changeHistory(vault,false)
  await sample()
  assert.equal(state.ops.at(-1),'usage.stop')
})
test('清空、再次启用隔绝旧代写入，关闭连接和权限失败不猜测归属',async()=>{
  const {state,kit,vault,sample}=harness()
  await kit.changeHistory(vault,true)
  state.seq=1;state.uid=null
  await sample()
  assert.equal(historyRank((await kit.readHistory(vault)).book,'','9999',0)[0].name,'未知应用')
  const old=state.files['traffic-opt-in']
  await kit.changeHistory(vault,false,true)
  await kit.changeHistory(vault,true)
  assert.equal(await kit.recordHistory(vault,old,'epoch',{id:'3',entries:[state.entry]},()=>true),false)
  assert.deepEqual((await kit.readHistory(vault)).book.days,[])
  state.entry.local=undefined;state.seq=2
  await sample()
  assert.equal(state.query,1)
  assert.deepEqual(state.ops.slice(-3),['usage.stop','usage.take','usage.ack'])
})

import { trafficNames, parseCatalog } from '../../ohos/entry/src/main/ets/domain/AppCatalog.ts'
test('应用名只参考一周内的唯一 UID 映射，旧清单、非法 UID 与共享身份不推定应用',()=>{
  const items = [{uid:13,bundleName:'test.reader',label:'Reader'},{uid:14,bundleName:'test.writer'},
    {uid:14,bundleName:'test.shared'},{uid:-1,bundleName:'test.invalid'},{bundleName:'test.old'}]
  const catalog = parseCatalog(JSON.stringify(items),()=>true,now)
  const names = trafficNames(catalog,now)
  assert.equal(names.get('UID 13'),'Reader')
  assert.equal(names.get('UID 14'),'')
  assert.equal(names.size,2)
  assert.equal(trafficNames(catalog,now-1).size,0)
  assert.equal(trafficNames(catalog,now+7*86400000).size,0)
})

test('隐私模式阻止旧开关恢复采集和重新开启',async()=>{
  const {state,kit,vault,sample}=harness()
  await kit.changeHistory(vault,true)
  state.private=true
  await sample()
  assert.deepEqual(state.ops,[])
  await assert.rejects(kit.changeHistory(vault,true),/privacy/)
  await kit.changeHistory(vault,false)
})

test('跨版本未知归属按流量拆分原因，不记录连接端点，重复消费不增加用量',async()=>{
  const mod = await import('../../ohos/entry/src/main/ets/domain/TrafficHistory.ts')
  const book=new TrafficHistory()
  const legacy={id:'1',entries:[{...row,app:''}]}
  mergeHistory(book,'e',legacy,now)
  delete book.days[0].unknown
  const reasons=['inactive','unmatched','lookup','budget','missing']
  const batch={id:'2',entries:reasons.map(reason=>({...row,app:'',reason}))}
  assert.equal(mergeHistory(book,'e',batch,now),true)
  assert.equal(mergeHistory(book,'e',batch,now),false)
  const rows=mod.unknownTraffic(book,'2026-03-01','2026-03-01')
  assert.equal(rows.length,6)
  assert.equal(rows.reduce((sum,r)=>sum+r.up+r.down,0),72)
  assert.equal(mod.unknownTraffic(book,'2026-03-02','2026-03-03').length,0)
  assert.equal(historyRank(book,'','9999',0)[0].down,60)
})
test('无活动连接、查询失败、系统无匹配、超出查询上限可区分；直接 UID 不占额度',async()=>{
  const {state,kit,vault,sample}=harness()
  await kit.changeHistory(vault,true)
  state.uid=-1; state.seq=1
  state.entries=Array.from({length:33},(_,i)=>({...state.entry,flow:String(i+1)}))
  state.entries.push({...state.entry,flow:'50',local:undefined},{...state.entry,flow:'51',uid:888})
  await sample()
  const day=(await kit.readHistory(vault)).book.days[0]
  assert.equal(state.query,32)
  assert.equal(day.apps.find(r=>r.name==='UID 888').down,10)
  assert.equal(day.unknown.find(r=>r.name==='unmatched').down,320)
  assert.equal(day.unknown.find(r=>r.name==='budget').down,10)
  assert.equal(day.unknown.find(r=>r.name==='inactive').down,10)
  state.uid=null; state.entries=null; state.seq=2
  await sample()
  assert.equal((await kit.readHistory(vault)).book.days[0].unknown.find(r=>r.name==='lookup').down,10)
  assert.doesNotMatch(JSON.stringify(day),/10\.0\.0\.|1234|remote|local|protocol/)
})
test('录制期间在下一个心跳尝试归属，流结束后复用同一流缓存，切换开关后不复用',async()=>{
  const {state,kit,vault,sample,recorder}=harness()
  const tick=async()=>{recorder.tick(vault,'epoch',()=>true);await new Promise(resolve=>setImmediate(resolve))}
  await kit.changeHistory(vault,true)
  await tick()
  assert.ok(recorder.next-Date.now()<=900)
  state.seq=1;await sample()
  state.seq=2;state.entry.local=undefined;await sample()
  await kit.changeHistory(vault,false)
  await kit.changeHistory(vault,true)
  state.seq=3; await sample()
  const d=(await kit.readHistory(vault)).book.days[0]
  assert.equal(d.apps.find(r=>r.name==='UID 123').down,20)
  assert.equal(d.unknown.find(r=>r.name==='inactive').down,10)
})
test('应用排行满额后未知原因仍单列，换会话后相同连接编号重新查询',async()=>{
  const {state,kit,vault,recorder,sample}=harness()
  await kit.changeHistory(vault,true)
  state.seq=1
  await sample()
  state.uid=456
  await recorder.sample(vault,'new',()=>true)
  assert.equal(state.query,2)
  const book=new TrafficHistory()
  const entries=Array.from({length:66},(_,i)=>({...row,app:'UID '+i}))
  entries.push({...row,app:'',reason:'budget'})
  mergeHistory(book,'a',{id:'1',entries},now)
  assert.equal(rank(book,0).length,66)
  assert.equal(book.days[0].unknown[0].down,10)
  assert.equal(rank(book,0).find(v=>v.name==='其他').down,20)
})

test('缺少原始目标与连接已结束分别记账，不使用改写后的地址猜测归属',async()=>{
  const {state,kit,vault,sample}=harness()
  await kit.changeHistory(vault,true)
  state.seq=1
  state.entries=[{...state.entry,remote:undefined,reason:'endpoint'},
    {...state.entry,flow:'43',local:undefined,reason:'inactive',down:21}]
  await sample()
  const {book}=await kit.readHistory(vault)
  assert.equal(state.query,0)
  assert.equal(book.days[0].unknown.find(r=>r.name==='endpoint').down,10)
  assert.equal(book.days[0].unknown.find(r=>r.name==='inactive').down,21)
  assert.doesNotMatch(JSON.stringify(book),/10\.0\.0\.|"peer"|"flow"|"port"/)
})
