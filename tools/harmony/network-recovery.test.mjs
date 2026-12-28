import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'

const source = readFileSync(new URL('../../ohos/entry/src/main/ets/runtime/NetworkRecovery.ets', import.meta.url), 'utf8')
const code = stripTypeScriptTypes(source.replace(/^import .*$/gm, '').replace('export class NetworkRecovery', 'class NetworkRecovery'))

function fixture() {
  const f = { starts: 0, closed: 0, claims: 0, physical: 101, current: true, changed: undefined,
    pending: true, allow: true, claim: true, saved: true, available: true, stable: true }
  const connection = {
    NetBearType: { BEARER_WIFI: 1, BEARER_VPN: 2 },
    getAllNets: async () => [{ netId: 111 }, { netId: 100 }],
    getNetCapabilities: async n => ({ bearerTypes: [n.netId === 111 ? 2 : 1] })
  }
  class Recovery {
    async arm() {}
    async cancel() {}
    async pending() { return f.pending }
    async eligible(c, r, p, changed) { f.changed = changed; return f.allow }
    async claim() { f.claims++; return f.claim }
  }
  class RestartPlan {
    async arm() { f.onArm?.() }
    async verify() {}
    matches(lib) { return !!lib.ok }
    ready() { return f.stable }
    close() { f.closed++ }
  }
  const checked = async expected => {
    if (!f.available) throw Error('conflict')
    if (expected && expected !== f.physical) throw Error('physicalSwitch')
    return { netId: f.physical }
  }
  const Class = Function('connection', 'Recovery', 'RestartPlan', 'checkedPhysical', 'validNetId', 'setTimeout',
    code + '\nreturn NetworkRecovery')(connection, Recovery, RestartPlan, checked, n => n >= 100, resolve => resolve())
  f.subject = new Class({})
  f.c = { epoch: 'mock', action: 'start' }
  f.run = () => f.subject.resume(f.c, {}, {}, { ok: true }, () => f.current, async () => ({ ok: f.saved }),
    async valid => { if (valid()) f.starts++ })
  return f
}

test('recover exactly once under competing refreshes and a changed physical bearer', async () => {
  const f = fixture()
  await f.subject.arm(f.c, { netGen: 1 }, {})
  await Promise.all([f.run(), f.run(), f.run()])
  await f.run()
  assert.equal(f.changed, true)
  assert.equal(f.starts, 1)
  assert.equal(f.claims, 1)
  assert.equal(f.closed, 1)
})

test('a cold launch or a VPN default alone is not a network change', async () => {
  const f = fixture()
  f.allow = false
  await f.run()
  assert.equal(f.changed, false)
  const g = fixture()
  await g.subject.arm(g.c, { netGen: 1 }, {})
  g.physical = 100
  await g.run()
  assert.equal(g.changed, false)
})

for (const key of ['available','current','pending','allow','claim','stable','saved']) {
  test('unsafe network recovery is rejected when ' + key + ' is false', async () => {
    const f = fixture()
    f[key] = false
    await f.run()
    assert.equal(f.starts, 0)
  })
}
test('manual stop or a network transition while verifying defeats late reconnect', async () => {
  for (const kind of ['stop', 'hide', 'switch']) {
    const f = fixture()
    f.onArm = () => {
      if (kind === 'stop') f.subject.cancel()
      if (kind === 'hide') f.current = false
      if (kind === 'switch') f.physical++
    }
    await f.run()
    assert.equal(f.starts, 0)
    assert.equal(f.claims, 0)
    assert.equal(f.closed, 1)
  }
})

test('a returning Wi-Fi handle can precede complete route evidence without spending a retry', async () => {
  const f = fixture()
  let polls = 0
  f.onArm = () => { if (++polls === 1) throw Error('networkRead') }
  await f.run()
  assert.deepEqual([polls, f.starts, f.claims, f.closed], [2,1,1,2])
})

function hidden(){
  const f=fixture()
  const c={epoch:'e',op:'start',seq:1,action:'start',id:'p',revision:'v'}
  const active={...c,phase:'active',netGen:1,state:{running:true}}
  const released={...c,phase:'failed',primaryCause:'physicalGone',reason:'physicalGone',
    resourcesClosed:true,serviceSettled:true,state:{running:false},at:Date.now()}
  const profile={id:'p',info:{revision:'v'}}
  f.raw={...released}
  f.result='failed'
  f.session={command:c,receipt:released,read:async()=>f.result,issue:async(action,p,m,g,n,safe)=>{
    assert.ok(safe());assert.equal(action,'start');assert.equal(p,profile);f.starts++
  }}
  f.background=()=>f.subject.background(active,f.raw,f.session,profile,{ok:true},()=>f.current,async()=>({ok:f.saved}))
  return f
}

test('后台仅在原活动连接已核实释放且网络稳定时重建一次',async()=>{
  const f=hidden()
  await Promise.all([f.background(),f.background()])
  assert.equal(f.starts,1)
  assert.equal(f.claims,1)
})
test('后台等待真实释放证据，不把回收中当成已经断开',async()=>{
  const f=hidden()
  Object.assign(f.raw,{phase:'stopping',reason:'drained',serviceSettled:false})
  let reads=0
  f.session.read=async()=>++reads===1?'unknown':'failed'
  await f.background()
  assert.equal(reads,2)
  assert.equal(f.starts,1)
})
test('后台不重启已停止、已撤销、已切换、有冲突、过时或资源未释放的连接',async()=>{
  for(const scenario of ['stop','revoked','epoch','manual','old','release','unknown','network','profile','late','busy']){
    const f=hidden()
    if(scenario==='stop')f.session.command.action='stop'
    if(scenario==='revoked')f.session.receipt.reason='revoked'
    if(scenario==='epoch')f.raw.epoch='other'
    if(scenario==='manual')f.raw.primaryCause=''
    if(scenario==='old')f.raw.at-=300001
    if(scenario==='release')f.session.receipt.resourcesClosed=false
    if(scenario==='unknown')f.result='unknown'
    if(scenario==='network')f.available=false
    if(scenario==='profile')f.saved=false
    if(scenario==='late')f.onArm=()=>{f.current=false}
    if(scenario==='busy')f.current=false
    await f.background()
    assert.equal(f.starts,0,scenario)
  }
})

test('后台网络读取异常仍需原有物理网络变化证据，拒绝时不启动',async()=>{
  for(const cause of ['network','networkRead']){
    const f=hidden()
    f.allow=false
    for(const r of [f.raw,f.session.receipt]) Object.assign(r,{primaryCause:cause,reason:cause})
    await f.background()
    assert.equal(f.changed,false)
    assert.equal(f.claims,0)
    assert.equal(f.starts,0)
  }
})

test('实际页面退后台后监听回执，停止、页面返回和版本变更均取消恢复',async()=>{
  const read=p=>readFileSync(new URL('../../ohos/entry/src/main/ets/'+p,import.meta.url),'utf8')
  const page=read('pages/Index.ets')
  const watch=page.slice(page.indexOf('  private watchHiddenSession('),page.indexOf('  onPageShow():'))
  const feed=read('platform/ChangeFeed.ets').replace(/^import .*$/gm,'').replace('export class','class')
  const make=Function('fs',stripTypeScriptTypes(feed+'\nclass Page {\n'+watch+'}\n')+'return {Page,ChangeFeed}')
  for(const scenario of ['normal','visible','stop','revision','cooling','candidate']){
    let moved, count=0
    const fs={async lstat(){return {isFile:()=>true,ino:1,mtimeNs:2}},
      createWatcher(dir,mode,fn){moved=fn;return {start(){},stop(){moved=null}}}}
    const {Page,ChangeFeed}=make(fs)
    const p={id:'p',info:{revision:'v'}}
    const active={epoch:'a',op:'op',id:'p',revision:'v',ipv6:false}
    const session={command:{epoch:'a',op:'op',action:'start'}}
    const ui=Object.assign(new Page(),{mounted:true,ready:true,visit:1,phase:'active',session,
      lib:{},receipt:active,selected:()=>p,receiptFeed:new ChangeFeed(),vault:{dir:'/demo',receipt:async()=>active},
      protection:scenario==='cooling'?'pause':'',kernel:scenario==='candidate'?3:2,
      networkRecovery:{background:async(a,b,c,d,e,valid)=>{if(valid()) count++}}})
    ui.watchHiddenSession()
    await new Promise(resolve=>setImmediate(resolve))
    count=0
    if(scenario==='visible')ui.visible=true
    if(scenario==='stop')session.command.action='stop'
    if(scenario==='revision')p.info.revision='w'
    moved?.({fileName:'receipt',event:128})
    await new Promise(resolve=>setImmediate(resolve))
    assert.equal(count,scenario==='normal'?1:0,scenario)
    ui.receiptFeed.stop()
    assert.ok(!moved)
  }
})
