import { test } from 'node:test'
import assert from 'node:assert/strict'
import { Foreground } from '../../ohos/entry/src/main/ets/runtime/Foreground.ts'

test('idle only polls the network, active transitions keep one monitor, and hiding cancels both', t => {
  let network = 0, session = 0
  t.mock.timers.enable({apis:['setInterval']})
  const foreground = new Foreground(() => network++, () => session++)
  foreground.sync(true, false)
  foreground.sync(true, false)
  t.mock.timers.tick(30000)
  assert.deepEqual([network, session], [3, 0])
  foreground.sync(true, true)
  t.mock.timers.tick(500)
  foreground.sync(true, true)
  t.mock.timers.tick(2500)
  assert.equal(session, 3)
  foreground.sync(true, false)
  t.mock.timers.tick(7000)
  assert.deepEqual([network, session], [4, 3])
  foreground.sync(true, true)
  foreground.sync(false, true)
  foreground.sync(false, false)
  t.mock.timers.tick(60000)
  assert.deepEqual([network, session], [4, 3])
  foreground.sync(true, true)
  t.mock.timers.tick(1000)
  assert.equal(session, 4)
})

test('a stop request accelerates release checks, bounded even across repeated sync', t => {
  t.mock.timers.enable({ apis: ['setInterval'] })
  let checks = 0
  const foreground = new Foreground(() => {}, () => checks++)
  foreground.sync(true, true)
  t.mock.timers.tick(300)
  assert.equal(checks, 0)
  for (let i = 0; i < 12; i++) {
    foreground.sync(true, true, true)
    t.mock.timers.tick(150)
    assert.equal(checks, i + 1)
  }
  foreground.sync(true, true, true)
  t.mock.timers.tick(999)
  assert.equal(checks, 12)
  t.mock.timers.tick(1)
  assert.equal(checks, 13)
  foreground.sync(true, true, false)
  foreground.sync(true, true, true)
  t.mock.timers.tick(150)
  assert.equal(checks, 14)
  foreground.sync(false, true, true)
  t.mock.timers.tick(5000)
  assert.equal(checks, 14)
})
