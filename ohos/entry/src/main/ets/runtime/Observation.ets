import { DETAIL_TESTED, DetailInbox } from './DetailChannel'
import { ProbeInbox, summaryWatch } from './ProbeChannel'
import { id } from '../platform/Core'
import { Vault } from '../storage/Vault'
import { Receipt, Profile, Group, describe } from '../domain/State'
import { Layout, Watch, ProbeWatch, Snapshot, withoutDetails, ProbeItem, ProbeReply, Trend, accepting, deadline, speeds } from '../domain/Dashboard'

export class EventRow {
  at: number = Date.now()
  level: string = 'Info'
  message: string = ''
}

export class Observation {
  private static readonly empty: Snapshot = new Snapshot()
  view: Snapshot = new Snapshot()
  trend: Trend = new Trend()
  delays: ProbeItem[] = []
  lastDelayAt: number = 0
  websites: ProbeItem[] = []
  services: ProbeItem[] = []
  events: EventRow[] = []
  dropped: number = 0
  progress: string = ''
  message: string = ''
  private watch: Watch = new Watch()
  private detail: DetailInbox = new DetailInbox()
  private probes: ProbeInbox = new ProbeInbox()
  private opening: boolean = false
  private failedDetail: boolean = false
  private serial: number = 0

  get detailUnavailable(): boolean { return this.failedDetail || !DETAIL_TESTED }
  private nodeTimeoutMs: number = Layout.defaultNodeTimeout
  private queue: Set<string> = new Set<string>()
  private delayTargets: Set<string> = new Set<string>()
  private total: number = 0
  private received: string[] = []
  private timedOut: number = 0
  private failed: number = 0
  private writes: Promise<void> = Promise.resolve()
  private queued: boolean = false
  private reading: number = 0
  private vault: Vault
  private changed: () => void

  constructor(vault: Vault, changed: () => void) {
    this.vault = vault
    this.changed = changed
  }

  event(message: string, level: string = 'Info'): void {
    const row: EventRow = { at: Date.now(), message: message, level: level }
    this.events.unshift(row)
    if (this.events.length > 200) { this.events.pop(); this.dropped++ }
  }

  reset(): void {
    this.reading++
    this.stopDetails(false)
    this.probes.close()
    this.watch = new Watch()
    this.view = new Snapshot()
    this.trend = new Trend()
    this.delays = []
    this.lastDelayAt = 0
    this.websites = []
    this.services = []
    this.progress = ''
    this.message = ''
    this.queue.clear()
    this.delayTargets.clear()
    this.received = []
    this.changed()
  }

  private idle(kind: string = ''): void {
    this.probes.close()
    const next = new Watch()
    next.epoch = this.watch.epoch
    next.op = this.watch.op
    next.details = this.watch.details
    next.detailToken = this.watch.detailToken
    next.offset = this.watch.offset
    next.pageVersion = this.watch.pageVersion
    next.kind = kind
    this.watch = next
    this.queue.clear()
    this.delayTargets.clear()
    this.received = []
    this.progress = ''
  }

  private discardReply(sample: Snapshot = this.view): void {
    if (!sample.token) return
    sample.token = ''
    sample.error = ''
    sample.result = new ProbeReply()
  }

  // One durable write plus one waiting slot. Keep only the newest heartbeat,
  // page or command while encryption and fsync of the previous watch finish.
  private send(): void {
    this.watch.at = Date.now()
    this.serial++
    if (this.queued) return
    this.queued = true
    this.writes = this.writes.then(async () => {
      this.queued = false
      const w = this.watch
      const serial = this.serial
      if (!w.epoch || !w.at) return
      // Each batch replaces names, so no deep serialization is needed here.
      const value: ProbeWatch = {
        epoch: w.epoch, op: w.op, at: w.at, details: w.details, detailToken: w.detailToken, offset: w.offset, pageVersion: w.pageVersion, kind: w.kind,
        token: w.token, until: w.until, target: w.target, names: w.names, node: w.node, url: w.url
      }
      if (w.kind === 'delay') value.nodeTimeoutMs = this.nodeTimeoutMs
      const current = (): boolean => this.watch === w && this.serial === serial &&
        w.token === value.token && w.detailToken === value.detailToken
      try {
        if (w.token && !await this.probes.open(this.vault.dir, value)) {
          if (current()) this.cancel('内存通道不可用，未发送检测目标')
          return
        }
        if (!current()) return
        await this.vault.save('watch', summaryWatch(value), async () => current())
      } catch {
        if (!current()) return
        if (this.progress) this.cancel('无法访问监测通道')
        if (this.watch.details) this.stopDetails(false)
        w.at = 0
        this.message = '无法访问监测通道'
        this.changed()
      }
    })
  }

  request(kind: string, names: string[], node: string, url: string, target: string = '',
    nodeTimeoutMs: number = Layout.defaultNodeTimeout): void {
    if (!this.watch.epoch || this.progress || (!names.length && kind !== 'disconnect')) return
    if (!DETAIL_TESTED) {
      this.message = '此版本仅提供汇总，内存通道待验证'
      this.changed()
      return
    }
    this.discardReply()
    this.queue = kind === 'disconnect' ? new Set<string>() : new Set<string>(names)
    if (kind === 'delay') {
      this.delayTargets = new Set<string>(names)
      this.delays = this.delays.filter((v: ProbeItem) => !this.queue.has(v.name))
      if (!this.delays.length) this.lastDelayAt = 0
    }
    if (kind === 'service') this.services = this.services.filter((v: ProbeItem) => !this.queue.has(v.name))
    if (kind === 'site') this.websites = this.websites.filter((v: ProbeItem) => !this.queue.has(v.name))
    this.watch.kind = kind
    this.watch.target = kind === 'disconnect' ? target : ''
    this.watch.node = kind === 'disconnect' ? '' : node
    this.watch.url = kind === 'delay' ? url : ''
    if (kind === 'delay') this.nodeTimeoutMs = nodeTimeoutMs
    this.total = this.queue.size
    this.timedOut = 0
    this.failed = 0
    this.message = ''
    this.event(kind === 'disconnect' ? '提交连接管理请求' : '开始检测 · ' + this.total + ' 项')
    this.next()
    this.changed()
  }

  pending(kind: string, name: string): string {
    if (!this.progress || this.watch.kind !== kind) return ''
    if (this.queue.has(name)) return '排队中'
    return this.watch.names.includes(name) && !this.received.includes(name) ? '检测中' : ''
  }

  private next(): void {
    this.probes.close()
    this.received = []
    this.watch.names = []
    const limit = this.watch.kind === 'delay' ? Layout.nodeBatchSize : 4
    // page_io::MAX_ANSWER is 24 KiB. Reserve 1 KiB for the envelope and
    // bound UTF-8 by three bytes per JSON-escaped UTF-16 code unit.
    let budget = 23 * 1024 - 3 * (JSON.stringify(this.watch.node).length + JSON.stringify(this.watch.url).length)
    for (const name of this.queue) {
      budget -= 3 * JSON.stringify(name).length + 1
      if (budget < 0 && this.watch.names.length) break
      this.watch.names.push(name)
      this.queue.delete(name)
      if (this.watch.names.length === limit) break
    }
    this.watch.token = id()
    this.watch.until = Date.now() + deadline(this.watch.kind)
    this.progress = this.watch.kind === 'disconnect' ? '等待确认' :
      '检测中 ' + (this.total - this.queue.size - this.watch.names.length) + ' / ' + this.total
    this.send()
  }

  // delay.test targets each named leaf directly. Automatic selector updates
  // do not change those requests, but cached route-dependent data is stale.
  keepLeafProbe(old: Receipt, next: Receipt, profile: Profile): boolean {
    if (!this.progress || this.watch.kind !== 'delay' || !this.delayTargets.size ||
      old.phase !== 'active' || next.phase !== 'active' || !old.epoch || !old.op ||
      this.watch.epoch !== old.epoch || this.watch.op !== old.op ||
      old.epoch !== next.epoch || old.op !== next.op || old.netGen <= 0 || old.netGen !== next.netGen ||
      !old.id || !old.revision || old.id !== next.id || old.revision !== next.revision ||
      profile.id !== old.id || profile.info.revision !== old.revision ||
      !old.state.mode || old.state.mode !== next.state.mode) return false
    const nodes = new Set<string>(profile.info.nodes)
    if (profile.info.groups.some((group: Group) => this.delayTargets.has(group.name))) return false
    for (const name of this.delayTargets) {
      if (!nodes.has(name) || ['GLOBAL', 'DIRECT', 'REJECT', 'PASS', 'COMPATIBLE', 'REJECT-DROP'].includes(name)) return false
    }
    this.websites = []
    this.services = []
    this.delays = this.delays.filter((item: ProbeItem) => this.delayTargets.has(item.name))
    if (!this.delays.length) this.lastDelayAt = 0
    this.changed()
    return true
  }

  clearNodeDelays(): void {
    if (this.progress) return
    this.delays = []
    this.lastDelayAt = 0
    this.message = ''
    this.changed()
  }

  invalidate(reason: string = ''): void {
    const hadResults = this.delays.length + this.websites.length + this.services.length > 0
    this.discardReply()
    this.websites = []
    this.services = []
    this.delays = []
    this.lastDelayAt = 0
    if (this.progress && this.watch.kind !== 'disconnect') {
      this.cancel(reason || '检测条件已变化，请重新检测')
      return
    }
    // A background pause may already have stopped the queue before the snapshot expires.
    this.message = hadResults && !this.progress ? reason : ''
    this.changed()
  }

  cancel(reason: string = '已取消'): void {
    if (!this.progress) return
    this.discardReply()
    this.message = this.watch.kind === 'disconnect' ? '连接操作未获确认，请核对列表' : reason
    this.idle('cancel')
    this.event(this.message, 'Warn')
    this.send()
    this.changed()
  }

  // The native batch repeats earlier rows. Count each target once, only under the current token.
  private collect(items: ProbeItem[], missing: string): void {
    const kind = this.watch.kind
    if (kind === 'disconnect') return
    const additions: ProbeItem[] = []
    for (const name of this.watch.names) {
      if (this.received.includes(name)) continue
      let item = items.find((v: ProbeItem) => v.name === name)
      if (!item) {
        if (!missing) continue
        item = new ProbeItem()
        item.name = name
        item.status = missing
        item.delay = missing === 'responseTimeout' ? -1 : -2
      }
      this.received.push(name)
      additions.push(item)
      if (item.status === 'timeout' || item.status === 'deadline' || item.status === 'responseTimeout' ||
        (kind !== 'service' && item.delay === -1)) this.timedOut++
      else if (item.status === 'failed' || item.status === 'reply' || (kind !== 'service' && item.delay <= 0)) this.failed++
    }
    if (!additions.length) return
    if (kind === 'delay') {
      this.delays = additions.concat(this.delays)
      this.lastDelayAt = Date.now()
    }
    if (kind === 'site') this.websites = additions.concat(this.websites)
    if (kind === 'service') this.services = additions.concat(this.services)
    const done = this.total - this.queue.size - this.watch.names.length + this.received.length
    this.progress = '检测中 ' + done + ' / ' + this.total
  }

  private complete(s: Snapshot): void {
    if (!this.progress || s.token !== this.watch.token) return
    const kind = this.watch.kind
    this.collect(s.error ? [] : s.result.items, s.error === 'timeout' ? 'responseTimeout' :
      s.result.done || s.error ? 'reply' : '')
    if (!s.result.done && !s.error) return
    // A timed-out website batch must not starve sites waiting in the queue.
    // Keep completed rows and send the next batch under a fresh token.
    if (this.queue.size && (!s.error || (kind === 'site' && s.error === 'timeout'))) {
      this.next()
      return
    }
    if (kind === 'disconnect') {
      this.message = s.error ? '连接操作未获确认，请核对列表' : '连接操作已处理'
    } else if (s.error) {
      this.message = s.error === 'timeout' ? '等待内核回执超时，请重试' :
        s.error === 'reply' ? '内核回执异常，已停止本次检测' : describe(s.error)
    } else {
      this.message = '检测完成 · ' + this.total + ' 项'
      if (this.timedOut) this.message += ' · 超时 ' + this.timedOut
      if (this.failed) this.message += ' · 失败 ' + this.failed
    }
    this.event(this.message, s.error ? 'Error' : this.failed || this.timedOut ? 'Warn' : 'Info')
    this.idle()
  }

  stopDetails(publish: boolean = true): void {
    const active = this.opening || this.watch.details || this.view.details || this.failedDetail
    this.failedDetail = false
    if (!active) return
    this.reading++
    this.opening = false
    this.detail.close()
    this.watch.details = false
    this.watch.offset = 0
    this.watch.pageVersion = 0
    this.watch.detailToken = ''
    this.view = withoutDetails(this.view)
    this.view.pageId = ''
    this.view.gap = ''
    if (publish) { this.send(); this.changed() }
  }

  pause(lost: boolean = false): void {
    this.reading++
    const detailed = this.watch.details || this.opening || this.failedDetail
    this.stopDetails(false)
    this.probes.close()
    if (lost) {
      this.view = new Snapshot()
      this.trend = new Trend()
      this.delays = []
      this.lastDelayAt = 0
      this.websites = []
      this.services = []
    } else if (this.view.details) {
      this.view = withoutDetails(this.view)
    }
    if (this.progress) {
      this.cancel(lost ? '未能核对会话，检测已停止' : '已取消')
      return
    }
    if (detailed) this.send()
    if (lost || detailed) this.changed()
  }

  private expire(): void {
    if (!this.view.at || accepting(this.view, this.watch.epoch, this.watch.op, Date.now())) return
    this.stopDetails()
    this.view = new Snapshot()
    this.trend = new Trend()
    this.event('监测快照已过期', 'Warn')
    this.invalidate('监测数据过期，请重新检测')
  }

  private checkDeadline(now: number): void {
    if (this.progress && now >= this.watch.until) {
      this.collect([], 'responseTimeout')
      this.cancel('等待检测回执超时，请重试')
    }
  }

  async read(receipt: Receipt, details: boolean, offset: number, pageVersion: number = 0): Promise<void> {
    const now = Date.now()
    if (receipt.phase !== 'active' || !receipt.epoch || !receipt.op) {
      if (this.watch.epoch) this.reset()
      return
    }
    if (receipt.epoch !== this.watch.epoch || receipt.op !== this.watch.op) {
      this.reset()
      this.watch.epoch = receipt.epoch
      this.watch.op = receipt.op
      this.event('会话已核对 · ' + receipt.state.mode + ' · 序号 ' + receipt.state.seq)
    }
    this.checkDeadline(now)
    if (!details) { this.stopDetails(); offset = 0 }
    const read = ++this.reading
    const watch = this.watch
    if (details && !this.detailUnavailable) {
      this.opening = true
      const key = await this.detail.open(this.vault.dir, watch, offset)
      if (read !== this.reading || this.watch !== watch) return
      this.opening = false
      if (!key) {
        this.stopDetails()
        this.failedDetail = true
        this.changed()
        return
      }
      watch.detailToken = key
    }
    details = details && !this.detailUnavailable
    if (!details) offset = 0
    if (!offset) pageVersion = 0
    if (!watch.at || now < watch.at || now - watch.at >= (details ? 1500 : 3000) ||
      details !== watch.details || offset !== watch.offset || pageVersion !== watch.pageVersion) {
      watch.details = details
      watch.offset = offset
      watch.pageVersion = pageVersion
      this.send()
    }
    if (this.view.details && (!details || this.view.offset !== offset || now - this.view.at >= 4000)) {
      this.view = withoutDetails(this.view)
      this.changed()
    }
    const token = watch.token
    let value: Snapshot
    try {
      const raw = await this.vault.read<Snapshot>('monitor', Observation.empty)
      value = withoutDetails(raw)
      value.result = new ProbeReply()
    } catch {
      if (read !== this.reading || watch !== this.watch || token !== watch.token) return
      this.stopDetails()
      this.expire()
      throw new Error('store')
    }
    if (read !== this.reading || watch !== this.watch || token !== watch.token) return
    const received = Date.now()
    this.checkDeadline(received)
    if (!accepting(value, receipt.epoch, receipt.op, received)) {
      this.expire()
      return
    }
    if (value.at <= this.view.at) return
    if (value.token !== this.watch.token) this.discardReply(value)
    if (value.token && !value.error && !await this.probes.merge(value, this.watch)) {
      if (value.replyId) this.discardReply(value)
      else value.error = 'channel'
    }
    if (read !== this.reading || watch !== this.watch || token !== watch.token) return
    const merged = details && !!value.pageId && await this.detail.merge(value, this.watch)
    if (read !== this.reading || watch !== this.watch || token !== watch.token) return
    this.checkDeadline(Date.now())
    if (!accepting(value, receipt.epoch, receipt.op, Date.now())) { this.expire(); return }
    if (merged) {
      if (this.view.flows.length && value.flows.length) speeds(value, this.view)
    } else if (details && value.gap === 'channel' && value.at >= watch.at) {
      this.stopDetails()
      this.failedDetail = true
    }
    this.complete(value)
    value.result = new ProbeReply()
    this.trend.add(value)
    this.view = value
    this.changed()
  }
}
