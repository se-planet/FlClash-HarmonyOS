import { test } from 'node:test'
import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'
import { categoryExists, toolGroups, notes, searchTools } from '../../ohos/entry/src/main/ets/features/settings/ToolCatalog.ts'
import { customResolvers } from '../../ohos/entry/src/main/ets/domain/Network.ts'
import { resolverDraft } from '../../ohos/entry/src/main/ets/features/settings/ResolverDraft.ts'

const targets = q => searchTools(q).map(item => item.target)
const groups = name => toolGroups(name).map(group => group.items.map(item => item.label))

test('the tools directory keeps the Android order and adds local diagnostics at the end', () => {
  assert.deepEqual(groups('工具'), [
    ['请求', '资源', '流量统计'],
    ['语言', '主题', '访问控制', '备份与恢复', '进阶配置', '常规'],
    ['免责声明', '关于'],
    ['规则', '日志', '测试']
  ])
  assert.deepEqual(toolGroups('工具')[0].items.map(item => item.target), ['连接管理', '资源', '流量统计'])
  assert.deepEqual(groups('进阶配置')[0], ['网络', 'DNS', '附加规则', '脚本'])
  assert.equal(categoryExists('搜索工具'), true)
  assert.equal(categoryExists('关于 FlClash'), false)
  assert.equal(categoryExists('工具'), false)
})

test('all old settings and four shortcuts are reachable from the root and returned once by search', () => {
  const expected = [
    '连接管理', '规则', '运行日志', '网络测试',
    'VPN 与虚拟网卡', '按应用分流', '连接诊断', '连接通知与卡片', '启动页面', '系统代理与开机自启',
    '运行时配置', 'DNS 与 IPv6', '测速设置', '代理集合与链式代理', '端口与外部控制', 'GeoData 与规则集',
    '外观与隐私', '首页布局', '语言、字号与热键', '布局备份与恢复', '操作记录', '诊断预览', '加密备份与 WebDAV', '规则脚本', '使用帮助', '关于 FlClash'
  ]
  const routes = new Set()
  function visit(name, stack = []) {
    assert.ok(!stack.includes(name))
    for (const item of toolGroups(name).flatMap(group => group.items)) {
      routes.add(item.target)
      if (categoryExists(item.target)) visit(item.target, stack.concat(name))
    }
  }
  visit('工具')
  for (const key of expected.concat(Object.keys(notes))) assert.ok(routes.has(key), key)
  const all = targets('  ')
  assert.equal(new Set(all).size, all.length)
  assert.deepEqual(new Set(all), routes)
})

test('settings search matches Android labels, HarmonyOS routes, categories and descriptions', () => {
  for (const [q, target] of [['请求','连接管理'], ['连接管理','连接管理'], ['策略链','连接管理'], ['规则','规则'],
    ['规则试算','规则'], ['运行日志','运行日志'], ['日志','运行日志'], ['网站测速','网络测试'], ['服务检测','网络测试'],
    ['网络测试','网络测试'], ['   dNs ','VPN 与虚拟网卡'], ['   dNs ','DNS 与 IPv6'], ['备份与维护','加密备份与 WebDAV'],
    ['规则','规则脚本'], ['测速','测速设置'], ['连接','连接诊断'], ['访问控制','按应用分流'], ['主题','外观与隐私'],
    ['MMDB','GeoData 与规则集'], ['证书','订阅请求']]) {
    assert.equal(targets(q).filter(x => x === target).length, 1, q)
  }
  assert.deepEqual(targets('zzzz.no.results'), [])
})

test('domain exclusions lead to local DIRECT rules and explain how this differs from VPN app scope', () => {
  const network = toolGroups('网络').flatMap(group => group.items)
  assert.ok(network.some(item => item.target === '排除域名'))
  assert.ok(network.some(item => item.target === '按应用分流'))
  const exclusion = toolGroups('排除域名')
  assert.deepEqual(exclusion.flatMap(group => group.items.map(item => item.target)), ['添加直连域名','规则'])
  assert.match(exclusion.map(group => group.hint).join(' '), /DIRECT.*VPN/)
  assert.ok(targets('主机概览').includes('连接管理'))
  assert.ok(targets('用户代理').includes('订阅请求'))
})

test('resolver drafts locate invalid and equivalent entries without echoing private text', () => {
  const validate = (value,dual=false) => resolverDraft(value,dual,customResolvers)
  assert.deepEqual(validate('192.0.2.1\n2001:0db8::53',true).servers,['192.0.2.1','2001:db8::53'])
  assert.match(validate('192.0.2.1,2001:db8::53').error,/第 2 项.*双栈/)
  assert.match(validate('2001:db8::53；192.0.2.1\n2001:0DB8::53',true).error,/第 3 项.*第 1 项.*重复/)
  const bad=validate('192.0.2.1\nforbidden.example')
  assert.match(bad.error,/第 2 项/)
  assert.doesNotMatch(bad.error,/forbidden/)
  assert.deepEqual(bad.servers,[])
  assert.match(validate('192.0.2.1:53').error,/端口/)
  assert.match(validate('192.0.2.1,192.0.2.2,192.0.2.3,192.0.2.4,192.0.2.5').error,/4/)
  assert.match(validate(' '.repeat(513)).error,/512/)
  assert.match(validate(', ').error,/地址/)
})

test('resource status distinguishes bundled GEOIP from online updates', () => {
  const geo = toolGroups('资源')[0].items[0]
  assert.equal(geo.value, '更新 GEOIP')
  assert.match(notes[geo.target], /清除缓存后使用内置版/)
  assert.match(notes[geo.target], /暂不支持 ASN 和 GEOSITE/)
  assert.ok(targets('GEOIP').includes(geo.target))
})


test('an exact settings match precedes mentions in descriptions and aliases stay searchable', () => {
  assert.equal(targets('dns')[0], 'DNS 与 IPv6')
  assert.equal(targets('测速设置')[0], '测速设置')
  assert.equal(targets('规则试算')[0], '规则')
  assert.ok(targets('规则测试').includes('规则'))
})

import { noticeDocuments } from '../../ohos/entry/src/main/ets/ui/NoticePages.ts'

test('about lists complete bundled notices without displaying file names or a duplicate navigation loop', () => {
  const docs = noticeDocuments(true)
  assert.equal(new Set(docs.map(v => v.file)).size, 8)
  assert.deepEqual(noticeDocuments(false).map(v => v.file).sort(),
    ['HARMONY_NOTICES.md','ICON_NOTICES.txt','LICENSE','RUST_NOTICES.txt','THIRD_PARTY_NOTICES.md'])
  assert.ok(docs.slice(5).every(v => v.file.startsWith('CANDIDATE_')))
  assert.ok(docs.every(v => v.title.length <= 16 && !/\.md|\.txt|_/.test(v.title)))
})

test('首次说明和关于共用完整声明，风险、责任例外和开源权利可查', () => {
  const sections = toolGroups('免责声明')
  assert.equal(sections.length, 11)
  assert.equal(new Set(sections.map(x => x.heading)).size, sections.length)
  assert.ok(sections.every(v => !v.items.length && v.hint.length <= 165))
  const text = sections.map(v => v.hint).join(' ')
  for (const term of ['不提供节点', '商业', '依法', '证书', '不经过 VPN', '订阅链接', 'WebDAV',
    '30 天', '重大过失', '人身损害', '书面', 'GPL', '分发', '本版本']) assert.ok(text.includes(term), term)
  assert.doesNotMatch(text,/概不负责|任何责任|绝对安全/)
  const first = readFileSync(new URL('../../ohos/entry/src/main/ets/features/home/FirstUse.ets',import.meta.url),'utf8')
  const index = readFileSync(new URL('../../ohos/entry/src/main/ets/pages/Index.ets',import.meta.url),'utf8')
  assert.match(first, /this\.disclaimer\(\)/)
  assert.match(index, /FirstUse\(\{ disclaimer: this\.firstDisclaimer/)
  assert.match(index, /ForEach\(toolGroups\('免责声明'\)/)
  assert.match(first, /已阅读，继续/)
  assert.match(first, /Button\('退出'\)/)
})

test('开源仓库的完整声明逐段对应应用，没有额外条款', () => {
  const dev= new URL('../../release/harmony/public/DISCLAIMER.md',import.meta.url)
  let doc
  try { doc=readFileSync(dev,'utf8') } catch (e) {
    if (e.code !== 'ENOENT') throw e
    doc=readFileSync(new URL('../../DISCLAIMER.md',import.meta.url),'utf8')
  }
  assert.equal(doc.trim().split('\n\n').slice(1).join('\n\n'), toolGroups('免责声明')
    .map(v => '## '+v.heading+'\n\n'+v.hint).join('\n\n'))
})
