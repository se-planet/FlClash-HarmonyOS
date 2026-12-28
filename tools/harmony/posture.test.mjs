import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { bent, Panes, placeFold } from '../../ohos/entry/src/main/ets/ui/FoldLayout.ts'
import { dockFrame, frameFor } from '../../ohos/entry/src/main/ets/ui/WindowLayout.ts'
import { noticePages } from '../../ohos/entry/src/main/ets/ui/NoticePages.ts'

const box = (width, height, left = 0, top = 0) => ({ left, top, width, height })
const inset = options => Object.assign(new Panes(), options)
const full = box(2340, 2424)
const hinge = box(373, 2424, 983)
const safe = inset({ top: 120, bottom: 80 })

test('a flat screen, an outer screen, or a missed fold signal does not create a second view', () => {
  for (const state of [0, 1, 2, 11, 12, 999]) {
    assert.equal(placeFold(full, safe, 3.125, state, [hinge]), safe)
  }
  for (const state of [3, 13, 21, 22, 23]) assert.ok(bent(state))
  for (const list of [[], [box(98, 1222, 580)], [box(22, 2424, 2900)], [box(22, 2424, -88)]]) {
    assert.equal(placeFold(full, safe, 3.125, 3, list), safe)
  }
  assert.equal(placeFold(full, safe, NaN, 3, [hinge]), safe)
  assert.equal(placeFold(full, safe, 4, 3, [hinge]), safe)
})

test('Mate X8 half-open uses separate clear areas in both orientations', () => {
  const upright = placeFold(full, safe, 3.125, 3, [hinge])
  assert.equal(upright.left, 1369)
  assert.ok(upright.dialogWidth > 0 && upright.dialogWidth <= full.width - upright.left - 24 * 3.125)
  assert.equal(upright.summary.left + upright.summary.width, 970)
  assert.equal(upright.top, safe.top)
  assert.equal(upright.bottom, safe.bottom)
  assert.equal(frameFor((full.width - upright.left) / 3.125, 'phone').split, false)
  const desk = placeFold(box(2424, 2340), safe, 3.125, 3, [box(2424, 373, 0, 983)])
  assert.equal(desk.top, 1369)
  assert.equal(desk.dialogOnTop, false)
  const shallow = placeFold(box(2424, 1890), safe, 3.125, 3, [box(2424, 373, 0, 983)])
  assert.equal(shallow.top, safe.top)
  assert.equal(shallow.bottom, 920)
  assert.equal(shallow.dialogOnTop, true)
  assert.equal(desk.summary.top + desk.summary.height, 970)
  assert.equal(desk.bottom, safe.bottom)
  assert.equal(desk.left, 0)
  assert.equal(desk.right, 0)
})

test('a moved window uses its local coordinates, and a window beside the crease stays intact', () => {
  const moved = box(1730, 1400, 240, 210)
  const edges = inset({ top: 120, bottom: 80, left: 32, right: 30 })
  const fit = placeFold(moved, edges, 2, 3, [hinge])
  assert.equal(fit.left + moved.left, 1364)
  assert.equal(fit.right, 30)
  assert.equal(fit.summary.left, 32)
  assert.equal(fit.summary.width + fit.summary.left + moved.left, 975)
  assert.equal(placeFold(box(890, 1300, 1370, 180), edges, 2, 3, [hinge]), edges)
  const atRight = placeFold(full, edges, 3, 3, [box(120, 2424, 2190)])
  assert.equal(atRight.right, 30 + 120 + 12)
  assert.equal(atRight.summary.width, 0)
})

test('cropped or edge-aligned creases do not eat the usable side of a floating window', () => {
  for (const x of [970, 983, 1000]) {
    const panes = placeFold(box(2340 - x, 1600, x, 200), new Panes(), 3.125, 3, [hinge])
    assert.equal(panes.left + x, 1369)
    assert.equal(panes.right, 0)
    assert.equal(panes.summary.width, 0)
  }
  const lower = placeFold(box(1900, 1340, 0, 1000), new Panes(), 3.125, 3, [box(2424, 373, 0, 983)])
  assert.equal(lower.top, 369)
  assert.equal(lower.bottom, 0)
  assert.equal(lower.summary.width, 0)
})

test('multiple parallel hinges are sorted and every visible pane avoids both of them', () => {
  for (const horizontal of [false, true]) {
    for (const state of [13, 21, 22, 23]) {
      for (const reverse of [true, false]) {
        const frame = horizontal ? box(2232, 3184) : box(3184, 2232)
        const hinges = [1000, 2070].map(n => horizontal ? box(2232, 140, 0, n) : box(140, 2232, n))
        if (reverse) hinges.reverse()
        const panes = placeFold(frame, safe, 3, state, hinges)
        assert.notEqual(panes, safe)
        assert.ok(panes.summary.width > 0)
        assert.ok((horizontal ? panes.top : panes.left) > 2210)
        assert.ok(panes.route.width && panes.route.height)
        assert.notDeepEqual(panes.route, panes.summary)
        for (const side of [panes.summary, panes.route]) for (const cut of hinges) {
          assert.ok(side.left + side.width <= cut.left || side.left >= cut.left + cut.width ||
            side.top + side.height <= cut.top || side.top >= cut.top + cut.height)
        }
      }
    }
  }
})

test('emulator screen sizes and split windows keep a grid cell and all four tab targets usable', () => {
  // DevEco presets in physical pixels. Check both rotations, including the square cover.
  for (const [w, h, density] of [[2340, 2424, 500], [1132, 2444, 500], [2210, 2416, 500],
    [1080, 2444, 500], [2240, 2440, 500], [2224, 2496, 500], [3184, 2232, 480], [3184, 2232, 460],
    [1140, 2442, 480], [2128, 2232, 480], [2048, 2232, 480], [2584, 1828, 440], [1264, 1848, 440],
    [1320, 2120, 480], [980, 980, 480], [1136, 2690, 500], [1320, 2232, 480]]) {
    for (const px of [w, h]) {
      for (const width of [px * 160 / density, 280, 320, 360, 640]) {
        const frame = frameFor(width, 'phone')
        for (const side of [0, 1, 2, 3]) {
          const bar = dockFrame(width, 4, side)
          assert.ok((bar.width - 24) / 4 >= 48 && bar.width + Math.abs(bar.x) * 2 <= width - 28 + 0.001)
        }
        assert.ok((Math.min(width, 1240) - 40 - (frame.columns - 1) * 12) / frame.columns >= 218)
      }
    }
  }
})

test('fold and window events have matching teardown without a stream of hinge angles', () => {
  const main = new URL('../../ohos/entry/src/main/', import.meta.url)
  const source = readFileSync(new URL('ets/entryability/EntryAbility.ets', main), 'utf8')
  for (const name of ['avoidAreaChange', 'windowRectChange', 'foldStatusChange', 'foldDisplayModeChange', 'change']) {
    const callback = new RegExp("\\.on\\('" + name + "', (this\\.\\w+)\\)").exec(source)
    assert.ok(callback && source.includes(".off('" + name + "', " + callback[1] + ")"))
  }
  const start = source.slice(source.indexOf('onWindowStageCreate('))
  assert.match(start, /this\.foldable = display\.isFoldable\(\)[\s\S]*this\.updateInsets\(\)/)
  assert.doesNotMatch(source, /foldAngleChange/)
  const { module } = JSON.parse(readFileSync(new URL('module.json5', main), 'utf8'))
  assert.equal(module.abilities.find(item => item.name === module.mainElement).orientation, 'auto_rotation_restricted')
})

test('large license files remain lossless across line breaks and Unicode boundaries', () => {
  const input = 'a'.repeat(5999) + '🌊' + '许可\r\n'.repeat(210000) + '注'
  const pages = noticePages(input)
  assert.ok(pages.every(s => s.length <= 6000 && !/[\uD800-\uDBFF]$/.test(s)))
  assert.equal(pages.join(''), input)
  assert.deepEqual(noticePages('版权'), ['版权'])
})

test('a rotated Pura X Max reports a translated full-width horizontal crease', () => {
  const raw = box(1828, 196, 756, 1194)
  const screen = box(1828, 2584)
  const fit = placeFold(screen, safe, 2.75, 3, [raw], 1828, 2584)
  assert.equal(fit.top, 1401)
  assert.equal(fit.summary.height + fit.summary.top, 1183)
  assert.equal(fit.dialogOnTop, false)
  const partial = box(1060, 196, 756, 1194)
  assert.equal(placeFold(screen, safe, 2.75, 3, [partial], 1828, 2584), safe)
})
