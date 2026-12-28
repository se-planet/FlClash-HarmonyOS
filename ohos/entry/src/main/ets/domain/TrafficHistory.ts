// The three rankings describe the same bytes. Never sum across dimensions.
export class TrafficEntry {
  at: number = 0
  up: number = 0
  down: number = 0
  domain: string = ''
  node: string = ''
  direct: boolean = false
  uid?: number
  flow?: string
  local?: string
  port?: number
  remote?: string
  peer?: number
  protocol?: string
  app?: string
  reason?: string
}

export class TrafficBatch {
  id: string = ''
  entries: TrafficEntry[] = []
}

export class TrafficRow {
  name: string = ''
  up: number = 0
  down: number = 0
}

export class TrafficDay {
  day: string = ''
  apps: TrafficRow[] = []
  unknown?: TrafficRow[]
  domains: TrafficRow[] = []
  nodes: TrafficRow[] = []
}

export class TrafficHistory {
  days: TrafficDay[] = []
  epoch: string = ''
  last: string = ''
}

function dateKey(d: Date): string {
  return d.getFullYear() + '-' + (d.getMonth() + 1).toString().padStart(2, '0') + '-' + d.getDate().toString().padStart(2, '0')
}

export function pruneHistory(book: TrafficHistory, now: number): boolean {
  const date = new Date(now)
  const end = dateKey(date)
  date.setDate(date.getDate() - 29)
  const first = dateKey(date)
  const old = book.days.length
  book.days = book.days.filter((v: TrafficDay) => v.day >= first && v.day <= end)
  return old !== book.days.length
}

function label(value: string, empty: string): string {
  if (!value || value.length > 96 || /[\x00-\x1f\x7f@:/\\?#=\u202a-\u202e\u2066-\u2069]/.test(value) ||
    /\b\d{1,3}(\.\d{1,3}){3}\b/.test(value)) return empty
  return value.trim() || empty
}

function add(rows: TrafficRow[], name: string, up: number, down: number, cap: number, reserveUnknown: boolean = false): void {
  let row = rows.find((item: TrafficRow) => item.name === name)
  const reserved = reserveUnknown && rows.some((item: TrafficRow) => item.name === '未知应用') ? 1 : 0
  if (!row && rows.length - reserved >= cap && !(reserveUnknown && name === '未知应用')) {
    name = '其他'
    row = rows.find((item: TrafficRow) => item.name === name)
  }
  if (!row) {
    row = new TrafficRow()
    row.name = name
    rows.push(row)
  }
  row.up += up
  row.down += down
  if (!Number.isSafeInteger(row.up + row.down)) throw new Error('counter')
}

// Called on an unpublished copy. A failed save must leave the batch unacknowledged.
export function mergeHistory(book: TrafficHistory, epoch: string, batch: TrafficBatch, now: number): boolean {
  if (!epoch || !/^[1-9][0-9]{0,19}$/.test(batch.id) || !batch.entries.length) throw new Error('batch')
  if (book.epoch === epoch && (batch.id.length < book.last.length ||
    (batch.id.length === book.last.length && batch.id <= book.last))) return false
  for (const entry of batch.entries) {
    if (!Number.isSafeInteger(entry.up) || !Number.isSafeInteger(entry.down) || entry.up < 0 || entry.down < 0 ||
      !Number.isSafeInteger(entry.at) || entry.at < 1 || entry.at > 8640000000000000) throw new Error('counter')
    if (!(entry.up + entry.down)) continue
    const key = dateKey(new Date(entry.at))
    let day = book.days.find((v: TrafficDay) => v.day === key)
    if (!day) {
      day = new TrafficDay()
      day.day = key
      book.days.push(day)
    }
    const app = label(entry.app || '', '未知应用')
    add(day.apps, app, entry.up, entry.down, 64, true)
    if (app === '未知应用') {
      if (!day.unknown) day.unknown = []
      const reason = entry.reason || 'missing'
      add(day.unknown, causes.includes(reason) ? reason : 'missing', entry.up, entry.down, causes.length)
    }
    const domain = label(entry.domain, '').toLowerCase()
    add(day.domains, /^[a-z0-9-]+(\.[a-z0-9-]+)+$/.test(domain) ? domain : '未知域名', entry.up, entry.down, 64)
    add(day.nodes, entry.direct ? '直连' : label(entry.node, '未知节点'), entry.up, entry.down, 64)
  }
  pruneHistory(book, now)
  book.epoch = epoch
  book.last = batch.id
  return true
}

export function historyRank(book: TrafficHistory, start: string, end: string, field: number): TrafficRow[] {
  const rows: TrafficRow[] = []
  for (const day of book.days) {
    if (day.day < start || day.day > end) continue
    const items = field === 0 ? day.apps : field === 1 ? day.domains : day.nodes
    for (const item of items) add(rows, item.name, item.up, item.down, 30 * 66)
  }
  return rows.sort((a: TrafficRow, b: TrafficRow) => b.up + b.down - a.up - a.down)
}

const causes: string[] = ['inactive', 'unmatched', 'lookup', 'budget', 'missing', 'endpoint']
const explanations: string[] = ['无活动连接信息', '系统未匹配到应用', '系统查询失败', '本批查询已达上限', '缺少连接标识', '缺少原始目标地址']

export function unknownTraffic(book: TrafficHistory, start: string, end: string): TrafficRow[] {
  const rows: TrafficRow[] = []
  for (const day of book.days) {
    if (day.day < start || day.day > end) continue
    const total = day.apps.find((v: TrafficRow) => v.name === '未知应用')
    if (!total) continue
    let up = total.up
    let down = total.down
    for (const item of day.unknown || []) {
      const idx = causes.indexOf(item.name)
      if (idx < 0 || item.up > up || item.down > down || item.up < 0 || item.down < 0) continue
      add(rows, explanations[idx], item.up, item.down, causes.length + 1)
      up -= item.up
      down -= item.down
    }
    if (up || down) add(rows, '旧版未记录原因', up, down, causes.length + 1)
  }
  return rows.sort((a: TrafficRow, b: TrafficRow) => b.up + b.down - a.up - a.down)
}
