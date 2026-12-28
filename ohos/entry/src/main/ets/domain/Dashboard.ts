export const modules: string[] = ['网络速度', '出站', '配置', '策略组', 'VPN', '服务状态', '连接统计', '内网 IP', '内存信息',
  '流量统计', '网站测试', 'IP 信息', '内核信息', '系统信息']
export const defaultProbeUrl: string = 'https://www.gstatic.com/generate_204'
const presets: Record<string, string> = {
  'https://www.google.com/': 'Google',
  'https://www.youtube.com/': 'YouTube',
  'https://github.com/': 'GitHub',
  'https://chatgpt.com/': 'ChatGPT',
  'https://gemini.google.com/': 'Gemini',
  'https://claude.ai/': 'Claude',
  'https://www.netflix.com/': 'Netflix',
  'https://www.apple.com/': '苹果官网',
  'https://www.cloudflare.com/': 'Cloudflare'
}
export const sites: string[] = Object.keys(presets).concat([defaultProbeUrl])
const legacySites: string[] = [defaultProbeUrl, 'https://www.cloudflare.com/', 'https://github.com/']
export const siteLimit: number = 32
const siteVersion: number = 2
export const services: string[] = ['youtube', 'chatgpt', 'claude', 'gemini', 'netflix', 'disney-plus', 'prime-video', 'spotify', 'tiktok']
export const serviceTitles: string[] = ['YouTube Premium', 'ChatGPT', 'Claude', 'Gemini', 'Netflix', 'Disney+', 'Prime Video', 'Spotify', 'TikTok']

export class Layout {
  // Keep in sync with the native delay probe limit. Site/service probes stay at four.
  static readonly nodeBatchSize: number = 50
  static readonly nodeTimeouts: number[] = [500, 1000, 2000, 5000, 8000]
  static readonly defaultNodeTimeout: number = 5000
  layoutVersion: number = 5
  showExit: boolean = true
  playButton: boolean = false
  hidden: string[] = modules.slice(4)
  proxyTabs: boolean = false
  proxySpacing: number = 1
  proxySize: number = 1
  proxyIcons: number = 0
  lite: boolean = false
  start: number = 0
  theme: number = -1
  dockStrength: number = 2
  dockPosition: number = 0
  compact: boolean = false
  sort: number = 0
  period: number = 60
  url: string = defaultProbeUrl
  nodeTimeoutMs: number = Layout.defaultNodeTimeout
  websites: string[] = sites.slice()
  websiteVersion: number = siteVersion
  columns: string[] = ['传输', '规则', '策略链']
  table: boolean = false
}

export function upgradeLayout(layout: Layout, strength: number = 2, position: number = 0): Layout {
  if (![0, 1, 2, 3].includes(layout.dockStrength)) layout.dockStrength = strength
  if (![0, 1, 2, 3].includes(layout.dockPosition)) layout.dockPosition = position
  if (!Layout.nodeTimeouts.includes(layout.nodeTimeoutMs)) layout.nodeTimeoutMs = Layout.defaultNodeTimeout
  if (layout.layoutVersion >= 5) return upgradeSites(layout)
  const legacy = layout.hidden || []
  const aliases: Record<string, string> = {
    '网络速度': '流量统计', '配置': '订阅信息', '策略组': '当前节点', 'VPN': '网络设置', '出站': '代理模式'
  }
  const optional = ['服务状态', '连接统计', '内网 IP', '内存信息']
  // The old factory setting showed all nine cards. Only migrate explicit overrides.
  layout.hidden = legacy.length ? modules.filter((name: string) =>
    optional.includes(name) || legacy.includes(aliases[name] || name)) : modules.slice(4)
  layout.proxyTabs = false
  layout.proxySpacing = 1
  layout.proxySize = 1
  layout.proxyIcons = 0
  layout.layoutVersion = 5
  return upgradeSites(layout)
}

export function dashboardTabs(profile: string, mode: string): number[] {
  return profile && mode !== 'direct' ? [0, 1, 2, 3] : [0, 2, 3]
}

export function batchAction(kind: string, phase: string, privacy: boolean, running: string, count: number): string {
  if (kind !== 'site' && kind !== 'service') return ''
  if (running) return running === kind ? 'cancel' : ''
  return phase === 'active' && !privacy && count > 0 ? 'start' : ''
}

export function visible(layout: Layout, name: string): boolean {
  return !layout.hidden.includes(name) && (!layout.lite || modules.indexOf(name) < 4)
}

export function probeUrl(input: string): string {
  const value = input.trim()
  if (value.length > 512 || !/^https:\/\/([a-z0-9-]+\.)+[a-z]{2,63}(\/[\w./~%-]*)?$/i.test(value)) throw new Error('probeUrl')
  const host = value.slice(8).split('/')[0].toLowerCase()
  const labels = host.split('.')
  if (host.length > 253 || labels.some((label: string) => label.length > 63 || label.startsWith('-') || label.endsWith('-')) ||
    /%(?![0-9a-f]{2})/i.test(value)) throw new Error('probeUrl')
  return 'https://' + host + value.slice(host.length + 8)
}

// Only the root's empty path and "/" are equivalent. Path case and trailing
// slashes on non-root paths can select different resources.
export function siteKey(url: string): string {
  const value = probeUrl(url)
  return value.indexOf('/', 8) < 0 ? value + '/' : value
}

export function siteTitle(url: string): string {
  const key = siteKey(url)
  if (key === defaultProbeUrl) return 'Google 连通性检测'
  return presets[key] || key.slice(8).replace(/^([^/]+)\/$/, '$1')
}

export function upgradeSites(layout: Layout): Layout {
  if (layout.websiteVersion >= siteVersion) return layout
  const previous = Array.isArray(layout.websites) ? layout.websites : sites
  const legacy = !layout.websiteVersion && previous.length > 0
  const inputs = legacy ? previous.concat(sites.filter((url: string) => !legacySites.includes(url))) : previous
  const list: string[] = []
  const seen = new Set<string>()
  const slots: number[] = []
  const builtins = new Map<string, string>()
  for (let i = 0; i < inputs.length; i++) {
    try {
      const url = probeUrl(inputs[i])
      const key = siteKey(url)
      if (key === 'https://www.baidu.com/' || seen.has(key)) continue
      seen.add(key)
      // A newer preset already present in an unversioned layout was manually added.
      if (sites.includes(key) && (!legacy || i >= previous.length || legacySites.includes(key))) {
        slots.push(list.length)
        builtins.set(key, url)
      }
      list.push(url)
    } catch {
      // Invalid targets are never submitted to the native client.
    }
  }
  let slot = 0
  for (const key of sites) {
    const value = builtins.get(key)
    if (value) list[slots[slot++]] = value
  }
  if (!layout.url) layout.url = defaultProbeUrl
  layout.websites = list
  layout.websiteVersion = siteVersion
  return layout
}

export class Flow {
  limited?: boolean
  id: string = ''
  start: number = 0
  end: number = 0
  network: string = ''
  host: string = ''
  source: string = ''
  ip: string = ''
  port: number = 0
  chain: string = ''
  exit?: string
  rule: string = ''
  payload: string = ''
  line: number = 0
  failed: boolean = false
  /** A redacted category from the core, never the underlying error text. */
  failureKind: string = ''
  upload: number = 0
  download: number = 0
  up: number = -1
  down: number = -1
}

export class ProbeItem {
  name: string = ''
  delay: number = -2
  status: string = ''
  region: string = ''
}

export class ProbeReply {
  done: boolean = false
  items: ProbeItem[] = []
}

export class Watch {
  detailToken: string = ''
  pageVersion: number = 0
  epoch: string = ''
  op: string = ''
  at: number = 0
  details: boolean = false
  offset: number = 0
  token: string = ''
  until: number = 0
  target: string = ''
  kind: string = ''
  names: string[] = []
  node: string = ''
  url: string = ''
}

// Idle watches round-trip without optional fields. Only a delay request
// carries an override, which also keeps it outside the idle cache policy.
export class ProbeWatch extends Watch {
  nodeTimeoutMs?: number
}

export class TrafficSummary {
  at: number
  up: number
  down: number
  tx: number
  rx: number
  count: number
  rss: number
  rssAt: number

  constructor(sample: Snapshot) {
    this.at = sample.at
    this.up = sample.up
    this.down = sample.down
    this.tx = sample.tx
    this.rx = sample.rx
    this.count = sample.count
    this.rss = sample.rss
    this.rssAt = sample.rssAt
  }
}

export class Snapshot {
  version: number = 0
  epoch: string = ''
  op: string = ''
  at: number = 0
  offset: number = 0
  details: boolean = false
  up: number = -1
  down: number = -1
  tx: number = -1
  rx: number = -1
  proxyTx: number = -1
  proxyRx: number = -1
  count: number = -1
  rss: number = 0
  rssAt: number = 0
  pageId: string = ''
  replyId: string = ''
  gap: string = ''
  pageVersion: number = 0
  historyCount: number = 0
  tracked: number = 0
  omitted: number = 0
  nextOffset: number = -1
  flows: Flow[] = []
  history: Flow[] = []
  token: string = ''
  error: string = ''
  result: ProbeReply = new ProbeReply()
}

export function withoutDetails(sample: Snapshot): Snapshot {
  const next = new Snapshot()
  next.version = sample.version
  next.epoch = sample.epoch
  next.op = sample.op
  next.at = sample.at
  next.up = sample.up
  next.down = sample.down
  next.tx = sample.tx
  next.rx = sample.rx
  next.proxyTx = sample.proxyTx ?? -1
  next.proxyRx = sample.proxyRx ?? -1
  next.count = sample.count
  next.rss = sample.rss
  next.rssAt = sample.rssAt || 0
  next.pageId = sample.pageId || ''
  next.replyId = sample.replyId || ''
  next.gap = sample.gap || ''
  next.token = sample.token
  next.error = sample.error
  return next
}

export function fresh(epoch: string, op: string, at: number, expectedEpoch: string, expectedOp: string, now: number): boolean {
  return !!epoch && !!op && epoch === expectedEpoch && op === expectedOp && now - at >= -1000 && now - at < 6500
}

export function accepting(view: Snapshot, epoch: string, op: string, now: number): boolean {
  return view.version === 1 && fresh(view.epoch, view.op, view.at, epoch, op, now)
}

export function deadline(kind: string): number {
  // A website RPC gets 8 s plus 3 s for the native poller and 3 s for the
  // extension and dashboard to exchange the latest frame.
  return kind === 'service' ? 38000 : kind === 'site' ? 14000 : kind === 'disconnect' ? 8000 : 16000
}

export function bytes(size: number): string {
  if (!Number.isFinite(size) || size < 0) return '—'
  const levels = ['B', 'KB', 'MB', 'GB', 'TB']
  let n = size
  let i = 0
  while (n >= 1024 && i < levels.length - 1) { n /= 1024; i++ }
  return n.toFixed(i === 0 || n >= 100 ? 0 : n >= 10 ? 1 : 2) + ' ' + levels[i]
}

export function duration(ms: number): string {
  const sec = Math.max(0, Math.floor(ms / 1000))
  return [Math.floor(sec / 3600), Math.floor(sec / 60) % 60, sec % 60].map((v: number) => v.toString().padStart(2, '0')).join(':')
}

export function probeLabel(p: ProbeItem, service: boolean): string {
  if (p.status === 'reply') return '回执异常'
  if (p.status === 'deadline') return '检测超时'
  if (p.status === 'responseTimeout') return '回执超时'
  if (!service && p.delay === -2) {
    if (p.status === 'siteTlsName') return '测速站证书域名不符'
    if (p.status === 'siteTlsTrust') return '测速站证书不可信'
    if (p.status === 'siteTlsHandshake') return '测速站握手失败'
    if (p.status === 'tlsName') return '证书域名不符'
    if (p.status === 'tlsTrust') return '证书不可信'
    if (p.status === 'dnsFailure') return '解析失败'
    if (p.status === 'dialDenied') return '连接被拒'
    if (p.status === 'tlsHandshake') return '握手失败'
  }
  if (!service) return p.delay > 0 ? p.delay + ' ms' : p.delay === -1 ? '超时' : '请求失败'
  const labels: Record<string, string> = {
    'available': '支持', 'unavailable': '暂不可用', 'restricted': '受限', 'disallowed-isp': '运营商受限',
    'blocked': '已阻止', 'unsupported-region': '地区受限', 'originals-only': '仅限原创',
    'coming-soon': '尚未开放', 'timeout': '超时', 'failed': '未能判断'
  }
  return (labels[p.status] || '未知') + (/^[A-Z]{2,3}$/.test(p.region) ? ' · ' + p.region : '')
}

export function rank(nodes: string[], sort: number, delays: ProbeItem[]): string[] {
  if (!sort) return nodes
  if (sort === 2) return nodes.slice().sort((a: string, b: string) => a.localeCompare(b))
  if (nodes.length < 2 || !delays.length) return nodes.slice()
  const values = new Map<string, ProbeItem>()
  for (const row of delays) if (row.delay > 0) values.set(row.name, row)
  if (!values.size) return nodes.slice()
  const measured: ProbeItem[] = []
  const pending: string[] = []
  for (const name of nodes) {
    const row = values.get(name)
    if (row && Number.isFinite(row.delay)) measured.push(row)
    else pending.push(name)
  }
  if (!measured.length) return pending
  measured.sort((a: ProbeItem, b: ProbeItem) => a.delay - b.delay)
  const sorted = measured.map((row: ProbeItem) => row.name)
  return pending.length ? sorted.concat(pending) : sorted
}

export function speeds(next: Snapshot, old: Snapshot): void {
  if (next.epoch !== old.epoch || next.op !== old.op || next.at <= old.at || next.at - old.at > 6500) return
  const map = new Map<string, Flow>()
  for (const row of old.flows) map.set(row.id, row)
  for (const row of next.flows) {
    const before = map.get(row.id)
    if (!before || row.start !== before.start) continue
    row.up = Math.max(0, row.upload - before.upload) * 1000 / (next.at - old.at)
    row.down = Math.max(0, row.download - before.download) * 1000 / (next.at - old.at)
  }
}

export class Point {
  at: number = 0
  up: number = 0
  down: number = 0
}

export class Trend {
  private epoch: string = ''
  private recent: Point[] = []
  private hour: Point[] = []
  private samples: number = 0
  add(s: Snapshot): void {
    if (!s.epoch || s.up < 0 || s.down < 0) return
    if (this.epoch !== s.epoch) {
      this.epoch = s.epoch
      this.recent = []
      this.hour = []
    }
    if (this.recent.length && this.recent[this.recent.length - 1].at >= s.at) return
    const point: Point = { at: s.at, up: s.up, down: s.down }
    this.recent.push(point)
    while (this.recent.length > 680 || this.recent[0].at < s.at - 600000) this.recent.shift()
    const last = this.hour[this.hour.length - 1]
    if (!last || Math.floor(last.at / 10000) !== Math.floor(s.at / 10000)) {
      this.hour.push({ at: s.at, up: s.up, down: s.down })
      this.samples = 1
    } else {
      this.samples++
      last.up += (s.up - last.up) / this.samples
      last.down += (s.down - last.down) / this.samples
    }
    while (this.hour.length > 361 || this.hour[0].at < s.at - 3600000) this.hour.shift()
  }
  window(seconds: number, now: number): Point[] {
    return (seconds > 600 ? this.hour : this.recent).filter((v: Point) => v.at >= now - seconds * 1000)
  }
}
