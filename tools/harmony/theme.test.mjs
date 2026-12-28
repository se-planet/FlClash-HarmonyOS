import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, readdirSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { Layout, upgradeLayout } from '../../ohos/entry/src/main/ets/domain/Dashboard.ts'

const main = new URL('../../ohos/entry/src/main/', import.meta.url)
const read = file => readFileSync(new URL(file, main), 'utf8')
const load = source => import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source)))

test('the V3 palette has matching light and dark resources, including launch and floating navigation', () => {
  const [light, dark] = ['base', 'dark'].map(mode => {
    const { color } = JSON.parse(read('resources/' + mode + '/element/color.json'))
    const values = new Map(color.map(({ name, value }) => [name, value.toUpperCase()]))
    assert.equal(values.size, color.length, 'Duplicate color name in ' + mode)
    return values
  })
  assert.deepEqual(new Set(light.keys()), new Set(dark.keys()))
  // V3 (533d15d0) intentionally retains warm colors for favorites, warnings and secondary highlights.
  const pairs = {
    surface: ['#FFFFFF', '#12121C'], card: ['#F6F7F9', '#20202C'], hair: ['#E8E9EE', '#353040'],
    ink: ['#221E31', '#F7F3FF'], muted: ['#676278', '#C1BBD1'], start_window_background: ['#FFFFFF', '#121117'],
    accent: ['#6649CD', '#C8B9FF'], primary: ['#714BC4', '#8153D3'], tint: ['#EBE7FD', '#3E365A'],
    dock_glass: ['#6AFFFFFF', '#58292939'], dock_selected: ['#6342BE', '#C4B2FF'],
    dock_text: ['#65687A', '#BDBDD0'], dock_pill: ['#EFEAFC', '#3B335C'],
    hero_start: ['#513999', '#382768'], hero_mid: ['#864496', '#673574'],
    hero_end: ['#BC4F76', '#984565'], hero_edge: ['#F78D78', '#D8796C'],
    good: ['#096D58', '#7DE3BE'], favorite: ['#AC5315', '#FFBF75'],
    fast: ['#087856', '#69D4A7'], moderate: ['#775008', '#FFCF85'], slow: ['#D33C34', '#FF948F'],
    danger: ['#B12645', '#FFA2B1'], danger_bg: ['#FFE7EA', '#4A2533'],
    dialog_action: ['#005CEF', '#80AEFF'], dialog_destructive: ['#C63222', '#FF8471']
  }
  for (const [name, expected] of Object.entries(pairs)) assert.deepEqual([light.get(name), dark.get(name)], expected, name)
})

test('ArkUI gradients, shadows and chart fills cannot reintroduce the old orange theme at any opacity', () => {
  const old = new Set(['CF4415', 'D6400B', 'C43C0E', 'FFAC86', 'C94514', 'FFECE3', '553223',
    'FF8546', 'F83806', 'FC6B26', 'FFBB92', 'E44915', 'FF9150', 'FFAB83', 'F5986B',
    'E04619', 'F89549', '42362E', '2F1508', '0D0806'])
  const found = []
  for (const file of readdirSync(new URL('ets/', main), { recursive: true })) {
    if (!/\.(ets|ts)$/.test(file)) continue
    for (const [literal, rgb] of read('ets/' + file).matchAll(/(?:#|0x)(?:[\da-f]{2})?([\da-f]{6})\b/gi)) {
      if (old.has(rgb.toUpperCase())) found.push(file + ' ' + literal)
    }
  }
  assert.deepEqual(found, [])
})

test('the theme preference applies the actual system, dark and light modes and persists the selection', async () => {
  const page = read('ets/pages/Index.ets')
  const { Page } = await load([
    page.match(/^function copy<.*$/m)[0],
    'const ForEach = (items, render) => items.forEach(render)',
    'export class Page {',
    ...page.match(/^  private (?:appearance|persist|prefer)\([\s\S]*?^  }/gm),
    'options() {',
    page.match(/ForEach\(\['跟随系统'[\s\S]*?^\s*}\)/m)[0],
    '} }'
  ].join('\n'))
  const applied = [], saved = [], choices = new Map()
  const app = { setColorMode: value => applied.push(value) }
  const view = Object.assign(new Page(), {
    layout: new Layout(), layoutQueue: Promise.resolve(), validateMeasurements() {},
    pill: (name, selected, tap) => choices.set(name, { selected, tap }),
    getUIContext: () => ({ getHostContext: () => ({ getApplicationContext: () => app }) }),
    vault: { save: (key, layout) => saved.push([key, layout.theme]) }
  })
  view.options()
  assert.ok(choices.get('跟随系统').selected())
  for (const name of ['深色', '浅色', '跟随系统']) {
    choices.get(name).tap()
    await view.layoutQueue
    assert.deepEqual([...choices.keys()].filter(key => choices.get(key).selected()), [name])
  }
  assert.deepEqual(applied, [0, 1, -1])
  assert.deepEqual(saved, [['dashboard', 0], ['dashboard', 1], ['dashboard', -1]])
})

test('dialog pairs use blue and red text with no fill and focus on cancel; notices use blue', async () => {
  const { AppDialog } = await load([
    "const $r = name => name, AppStorage = {get: key => key === 'windowWidthPx' ? 960 : undefined}, Color = {White: '#FFF', Transparent: 'transparent'}",
    'const DialogButtonStyle = { DEFAULT: 0, HIGHLIGHT: 1 }, DialogAlignment = {}, HoverModeAreaType = {}, BlurStyle = {}',
    read('ets/ui/AppDialog.ets').replace(/^import .*$/gm, '')
  ].join('\n'))
  let shown
  const context = { px2vp: value => value / 2, showAlertDialog: options => { shown = options } }
  const action = () => {}
  AppDialog.show(context, { message: '', primaryButton: { action }, secondaryButton: { action } })
  assert.equal(shown.width, 392)
  assert.equal(shown.backgroundColor, undefined)
  assert.equal(shown.backgroundBlurStyle, undefined)
  assert.equal(shown.primaryButton.defaultFocus, true)
  assert.equal(shown.primaryButton.backgroundColor, 'transparent')
  assert.equal(shown.primaryButton.fontColor, 'app.color.dialog_action')
  assert.equal(shown.primaryButton.style, 0)
  assert.equal(shown.secondaryButton.style, 0)
  assert.equal(shown.autoCancel, undefined)
  assert.equal(shown.secondaryButton.defaultFocus, false)
  assert.equal(shown.secondaryButton.backgroundColor, 'transparent')
  assert.equal(shown.secondaryButton.fontColor, 'app.color.dialog_destructive')
  assert.equal(shown.secondaryButton.action, action)
  AppDialog.confirmRemoval(context, '清空记录', '', '清空', action)
  assert.equal(shown.autoCancel, false)
  assert.equal(shown.primaryButton.fontColor, 'app.color.dialog_action')
  assert.equal(shown.secondaryButton.fontColor, 'app.color.dialog_destructive')
  assert.equal(shown.secondaryButton.backgroundColor, 'transparent')
  assert.equal(shown.secondaryButton.action, action)
  AppDialog.notice(context, { message: '', confirm: { action } })
  assert.equal(shown.backgroundColor, undefined)
  assert.equal(shown.confirm.backgroundColor, 'transparent')
  assert.equal(shown.confirm.fontColor, 'app.color.dialog_action')
  assert.equal(shown.confirm.defaultFocus, true)
  assert.equal(shown.confirm.action, action)
})

test('short feedback reserves dock space and gives longer messages more reading time', async () => {
  const { AppFeedback } = await load([
    'const $r = name => name, AppStorage = {get: () => undefined}, BlurStyle = {}, HoverModeAreaType = {}',
    'const dockClearance = short => short ? 76 : 79',
    read('ets/ui/Feedback.ets').split('@Component')[0].replace(/^import .*$/gm, '')
  ].join('\n'))
  const shown = []
  const context = { getPromptAction: () => ({ showToast: options => shown.push(options) }) }
  AppFeedback.toast(context, '  ')
  AppFeedback.toast(context, ' 已保存 ', true)
  AppFeedback.toast(context, '请检查地址和网络状态，确认没有发起其他备份操作，然后回到当前页面重试。')
  assert.equal(shown.length, 2)
  assert.equal(shown[0].message, '已保存')
  assert.equal(shown[0].bottom, 84)
  assert.equal(shown[1].bottom, 87)
  assert.equal(shown[0].textColor, 'app.color.surface')
  assert.ok(shown[1].duration > shown[0].duration)
})

test('older layouts adopt the prior light and hand settings without resetting V5 cards', () => {
  const old = { layoutVersion: 5, hidden: ['内存信息'], websiteVersion: 2, theme: 1 }
  const recovered = upgradeLayout({ ...old }, 0, 3)
  assert.deepEqual([recovered.dockStrength, recovered.dockPosition], [0, 3])
  assert.deepEqual(recovered.hidden, old.hidden)
  for (const value of [-1, 1.5, '1', null, undefined, 4]) {
    const restored = upgradeLayout({ ...old, dockPosition: value, dockStrength: value }, 1, 2)
    assert.deepEqual([restored.dockStrength, restored.dockPosition], [1, 2])
  }
  for (const dockStrength of [0, 1, 2, 3]) {
    for (const dockPosition of [0, 1, 2, 3]) {
      const previous = { ...old, dockStrength, dockPosition }
      const fresh = upgradeLayout(JSON.parse(JSON.stringify(previous)))
      assert.deepEqual([fresh.dockStrength, fresh.dockPosition], [dockStrength, dockPosition])
    }
  }
})

test('the native dock maps strength to styles, uses hand tracking only in auto, and respects reduced motion', async () => {
  const page = read('ets/pages/Index.ets')
  const { Screen, sdk } = await load([
    'export const sdk = { isImmersiveMaterialSupported: () => true, getMaterialInfo: () => ({state: 0}),',
    'MaterialState: {DISABLE: 2}, ImmersiveStyle: {THIN: 1, REGULAR: 2, THICK: 3},',
    'ImmersiveMaterial: class { constructor(options) { Object.assign(this, options) } } }',
    'const uiMaterial = sdk, $r = name => name, Color = {Transparent: 0}, dockMargin = () => 9',
    'export class Screen {',
    ...page.match(/^  private (?:updateMaterial|floatingStyle)\([\s\S]*?^  }/gm),
    '}'
  ].join('\n'))
  const screen = Object.assign(new Screen(), { layout: new Layout(), reduceMotion: false })
  for (const level of [0, 1, 2, 3, 0, 1]) {
    screen.layout.dockStrength = level
    screen.updateMaterial()
    assert.equal(screen.floatingStyle().systemMaterial?.style, level || undefined)
    screen.layout.dockPosition = level
    assert.equal(screen.floatingStyle().adaptToHandedness, level === 3)
  }
  screen.reduceMotion = true
  screen.updateMaterial()
  assert.equal(screen.material.lightEffect, null)
  assert.equal(screen.material.interactive, false)
  sdk.getMaterialInfo = () => ({state: 2})
  screen.updateMaterial()
  assert.equal(screen.floatingStyle().systemMaterial, undefined)
  sdk.getMaterialInfo = () => { throw Error('unsupported') }
  screen.updateMaterial()
  assert.equal(screen.glassAvailable, false)
})

test('all native confirmations share one renderer, custom action pairs keep a divider and no fill', () => {
  for (const file of readdirSync(new URL('ets/', main), { recursive: true })) {
    if (!file.endsWith('.ets') || file === 'ui/AppDialog.ets') continue
    assert.doesNotMatch(read('ets/' + file), /\b(?:showAlertDialog|showDialog)\s*\(|AlertDialog\.show\s*\(/, file)
  }
  for (const [file, start] of [['home/FirstUse', "Button('退出')"], ['profiles/ProfileSort', "Button('取消')"],
    ['profiles/ProfileList', "Button('完成')"]]) {
    const code = read('ets/features/' + file + '.ets')
    assert.ok(code.includes(start))
    const pair = code.slice(code.indexOf(start)).split("}.width('100%')")[0]
    assert.match(pair, /dialog_action[\s\S]*Divider\(\)\.vertical\(true\)[\s\S]*dialog_destructive/, file)
    assert.equal(pair.match(/backgroundColor\(Color.Transparent\)/g)?.length, 2, file)
  }
})

test('both dialog labels maintain contrast against light and dark surfaces', () => {
  function luminance(hex) {
    return hex.slice(1).match(/../g).reduce((sum, v, i) => {
      const c = parseInt(v, 16) / 255
      return sum + [0.2126, 0.7152, 0.0722][i] * (c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4)
    }, 0)
  }
  for (const mode of ['base', 'dark']) {
    const palette = JSON.parse(read('resources/' + mode + '/element/color.json')).color
    const l = key => luminance(palette.find(item => item.name === key).value)
    for (const label of ['dialog_action','dialog_destructive']) {
      for (const bg of ['card','surface']) {
        assert.ok((Math.max(l(label),l(bg)) + 0.05) / (Math.min(l(label),l(bg)) + 0.05) >= 4.5, mode + label)
      }
    }
  }
})
