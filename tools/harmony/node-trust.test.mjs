import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import * as risk from '../../ohos/entry/src/main/ets/domain/UpdateRisk.ts'
test('证书提示区分全部和部分，指明配置开关，不把跳过验证说成证书已失效',()=>{
  assert.equal(risk.nodeTrustTitle(0,75),'')
  assert.equal(risk.nodeTrustTitle(75,75),'全部 75 个节点跳过证书校验')
  assert.equal(risk.nodeTrustTitle(3,75),'3 / 75 个节点跳过证书校验')
  assert.doesNotMatch(risk.nodeTrustHelp,/skip[-_]cert/)
  assert.match(risk.nodeTrustHelp,/不代表证书已过期/)
  assert.match(risk.nodeTrustHelp,/服务商/)
  const page=readFileSync(new URL('../../ohos/entry/src/main/ets/pages/Index.ets',import.meta.url),'utf8')
  assert.match(page,/nodeTrustTitle\(p.info.nodeSkipCount, p.info.nodes.length\)/)
  assert.doesNotMatch(page,/个节点的服务器身份无法验证/)
})
test('连接与重连使用目标版本风险提示，正常配置不增加警告',()=>{
  const info={nodes:['a','b'],nodeSkipCount:1}
  assert.match(risk.connectionTrust(info),/1 个节点跳过身份验证.*冒充/)
  assert.equal(risk.connectionTrust({...info,nodeSkipCount:0}),'')
  assert.equal(risk.connectionTrust({nodes:[]}), '')
  const page=readFileSync(new URL('../../ohos/entry/src/main/ets/pages/Index.ets',import.meta.url),'utf8')
  assert.match(page,/vpnPrompt\(this.nickname\(p\), p,/)
  assert.match(page,/vpnPrompt\(this.nickname\(selected\), selected,/)
  assert.match(page,/重连.*回到应用/)
})
test('口语化提示只写应用范围和实际后果，提示与连接权限独立',()=>{
  for(const [mode,range] of [['all','全部应用'],['only','仅限选中的 2 个应用'],['except','已排除 2 个应用']]){
    const profile={routing:{scope:{mode,bundles:['a','b']}},info:{nodes:['a','b'],nodeSkipCount:0,revision:'1234abcd'}}
    const copy=risk.vpnPrompt('示例',profile,false,false)
    assert.ok(copy.includes(range))
    assert.doesNotMatch(copy,/1234abcd|IPv[46]|隧道|双栈|局域网|服务器/)
    assert.match(copy,/不经过 VPN/)
    profile.info.nodeSkipCount=1
    assert.match(risk.vpnPrompt('示例',profile,true,false),/备份.*重连[\s\S]*1 个节点.*冒充/)
    profile.info.nodeSkipCount=2
    assert.match(risk.vpnPrompt('示例',profile,false,true),/所有节点.*冒充/)
  }
})

import { stripTypeScriptTypes } from 'node:module'

async function preview({current=0,past=0,empty=false,recovery=false}={}) {
  const source=readFileSync(new URL('../../ohos/entry/src/main/ets/pages/Index.ets',import.meta.url),'utf8')
  const method=source.slice(source.indexOf('  private async previewCatalog('),source.indexOf('  private acknowledgeRestart('))
  let dialog, writes=0
  const Controller = new Function('AppDialog','restoreTrust','stamp',stripTypeScriptTypes('class Controller {\n'+method+'}\n')+'return Controller')(
    {show(_,options){dialog=options}},risk.restoreTrust,()=> '今天')
  const profile=n=>({info:{nodes:['n'],nodeSkipCount:n},routing:{scope:{mode:'all'}}})
  const copy={library:{profiles:[profile(current)],previous:past?[profile(past)]:[],dnsServers:[]}}
  const write=async data=>{ assert.equal(data,copy); writes++; return data.library }
  const noop=()=>{}
  const page=Object.assign(new Controller(),{
    ready:!recovery,canInspect:true,visible:true,mounted:true,lib:{profiles:empty?[]:[profile(0)]},
    screenLease:{allowed:()=>true},session:{command:{op:'x'}},batch:{},visit:1,locked:()=>false,
    transferred:async()=>copy,getUIContext:noop,vault:{importLibrary:write,recoverLibrary:write},
    work:fn=>page.done=fn(),acknowledgeRestart:noop,syncTabs:noop,validateMeasurements:noop,
    resetGroup:noop,go:noop,toast:noop,loadWorkspace:noop
  })
  await page.previewCatalog('test',()=>true)
  return {page,dialog,writes:()=>writes}
}

test('整库恢复按当前和历史版本合并告警，只有明确确认才能写一次',async()=>{
  for(const [config,action,content] of [
    [{empty:true},'导入',null],
    [{current:1},'仍要替换','配置中'],
    [{past:1},'仍要替换','历史版本中'],
    [{recovery:true,current:1,past:1},'仍要恢复','配置和历史版本中']
  ]){
    const {page,dialog,writes}=await preview(config)
    assert.equal(writes(),0)
    assert.equal(dialog.secondaryButton.value,action)
    assert.equal(dialog.message.split('冒充').length,content?2:1)
    if(content) assert.ok(dialog.message.includes(content))
    if(config.recovery)assert.match(dialog.message,/保留原库/)
    if(action.includes('替换'))assert.match(dialog.message,/先备份.*覆盖/)
    dialog.secondaryButton.action()
    dialog.secondaryButton.action()
    await page.done
    assert.equal(writes(),1)
  }
})
test('恢复取消、离开页面、会话或原库变更后，旧的确认不写盘',async()=>{
  for(const invalidate of [
    (_,d)=>d.primaryButton.action(), p=>p.visit++, p=>p.visible=false,
    p=>p.session.command.op='new',p=>p.lib={...p.lib},p=>p.screenLease.allowed=()=>false
  ]){
    const {page,dialog,writes}=await preview({current:1})
    invalidate(page,dialog)
    dialog.secondaryButton.action()
    await page.done
    assert.equal(writes(),0)
  }
})
