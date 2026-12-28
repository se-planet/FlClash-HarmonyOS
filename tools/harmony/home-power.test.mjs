import { vpnPrompt } from '../../ohos/entry/src/main/ets/domain/UpdateRisk.ts'
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { powerControl } from '../../ohos/entry/src/main/ets/features/home/PowerControl.ts'

function control(phase, configured = true, sample = false) {
  const { icon, label, enabled } = powerControl(phase, configured, sample)
  return [icon, label, enabled]
}

test('the idle and retry controls follow the profile-specific power action', () => {
  assert.deepEqual(control('idle'), ['start', '连接 VPN', true])
  assert.deepEqual(control('failed'), ['start', '重新连接', true])
  for (const phase of ['idle', 'failed']) {
    assert.deepEqual(control(phase, false), ['plus', '添加配置', true])
    assert.deepEqual(control(phase, true, true), ['start', '离线自检', true])
  }
})

test('a pending operation never shows the running square or offers a second start', () => {
  for (const configured of [true, false]) {
    assert.deepEqual(control('starting', configured), ['progress', '停止连接', true])
    assert.deepEqual(control('changing', configured), ['progress', '等待确认', false])
    assert.deepEqual(control('stopping', configured), ['progress', '断开中', false])
  }
})

test('only a confirmed running session shows disconnect, and unknown state permits a stop attempt', () => {
  for (const configured of [true, false]) {
    assert.deepEqual(control('active', configured), ['stop', '断开 VPN', true])
    assert.deepEqual(control('unknown', configured), ['warning', '尝试停止', true])
  }
})


test('cancelling a connection leaves recovery alone and stale confirmation cannot start', () => {
  const page = readFileSync(new URL('../../ohos/entry/src/main/ets/pages/Index.ets', import.meta.url), 'utf8')
  const method = page.match(/^  private power\(\): void \{[\s\S]*?^  }$/m)[0]
  const controller = stripTypeScriptTypes('class Controller { ' + method + ' }')
  let dialog
  const appDialog = { show: (_, options, warning) => { dialog = { ...options, warning } } }
  const ui = Function('AppDialog', 'scopeLabel', 'vpnPrompt', controller + '\nreturn new Controller()')(appDialog, () => '全部应用', vpnPrompt)
  const issued = []
  const notices = []
  const selected = { id: 'test-profile', source: '订阅', info: { revision: 'a1b2c3d4abcd', nodes: ['a'], nodeSkipCount: 1 }, routing: { scope: { mode: "all", bundles: [] } } }
  Object.assign(ui, {
    phase: 'failed', visible: true, mounted: true, visit: 1, lib: { dnsServers: [] },
    selected: () => selected, locked: () => false, nickname: () => '测试配置', getUIContext: () => ({}),
    work: job => job(), issue: action => issued.push(action), toast: text => notices.push(text),
    networkRecovery: { cancel: () => assert.fail('opening or cancelling a dialog changed recovery') }
  })

  ui.power()
  assert.doesNotMatch(dialog.message, /a1b2c3d4|IPv[46]|局域网/)
  assert.match(dialog.message, /所有节点都跳过身份验证/)
  assert.equal(dialog.secondaryButton.value, '仍要连接')
  assert.equal(dialog.warning, true)
  dialog.primaryButton.action()
  dialog.secondaryButton.action()
  assert.deepEqual(issued, [])
  ui.power()
  ui.lib = { dnsServers: [] }
  dialog.secondaryButton.action()
  assert.deepEqual(issued, [])
  assert.equal(notices.length, 1)
  ui.power()
  selected.info.revision = '12345678'
  dialog.secondaryButton.action()
  assert.deepEqual(issued, [])
  selected.info.nodeSkipCount = 0
  ui.power()
  assert.equal(dialog.secondaryButton.value, '连接')
  assert.equal(dialog.warning, false)
  ui.power()
  dialog.secondaryButton.action()
  dialog.secondaryButton.action()
  assert.deepEqual(issued, ['start'])
})
