import type { Flow, Snapshot } from '../../domain/Dashboard'

export const states: string[] = ['全部', '活动', '失败', '已关闭']
export const orders: string[] = ['时间', '总流量', '下载量', '上传量', '下载速率', '上传速率']
export const fields: string[] = ['主机', '出口', '规则', '协议', 'IP', '策略链', '来源', '端口']
export const comparisons: string[] = ['包含', '不包含', '等于', '不等于']

export class Condition {
  field: number
  comparison: number
  value: string

  constructor(field: number, comparison: number, value: string) {
    this.field = field
    this.comparison = comparison
    this.value = value.trim()
  }

  label(): string {
    return fields[this.field] + ' ' + comparisons[this.comparison] + ' ' + this.value
  }
}

export class Listing {
  search: string = ''
  dns: boolean = false
  state: number = 0
  sort: number = 0
  offset: number = 0
  pageVersion: number = 0
  previous: number[] = []
  limit: number = 24
  filters: Condition[] = []
  grouped: boolean = false
  expandedHost: string = ''
}

export function resetPages(list: Listing): void {
  list.offset = 0
  list.pageVersion = 0
  list.previous = []
  list.expandedHost = ''
  list.limit = 24
}

export function advancePage(list: Listing, view: Snapshot, next: number): boolean {
  if (!view.details || !Number.isSafeInteger(view.pageVersion) || view.pageVersion <= 0 ||
    (list.offset > 0 && list.pageVersion !== view.pageVersion) || list.offset !== view.offset ||
    !Number.isSafeInteger(next) || next <= list.offset || next >= view.tracked + view.historyCount ||
    next >= 1120 || (next !== view.nextOffset && (list.state !== 3 || next !== view.tracked))) return false
  list.previous = list.previous.concat([list.offset])
  list.offset = next
  list.pageVersion = view.pageVersion
  list.expandedHost = ''
  list.limit = 24
  return true
}

export function previousPage(list: Listing): void {
  const index = list.previous.length - 1
  if (index < 0 || list.previous[index] <= 0) { resetPages(list); return }
  list.offset = list.previous[index]
  list.previous = list.previous.slice(0, index)
  list.expandedHost = ''
  list.limit = 24
}

export function flowField(f: Flow, field: number): string {
  if (field === 0) return f.host
  if (field === 1) {
    if (f.exit !== undefined) return f.exit.trim()
    const separator = ' → '
    const index = f.chain.lastIndexOf(separator)
    return (index < 0 ? f.chain : f.chain.slice(index + separator.length)).trim()
  }
  if (field === 2) return f.rule
  if (field === 3) return f.network
  if (field === 4) return f.ip
  if (field === 5) return f.chain
  if (field === 6) return f.source
  return f.port.toString()
}

function matches(f: Flow, alternatives: Condition[]): boolean {
  const actual = flowField(f, alternatives[0].field).toLowerCase()
  if (!actual) return false
  return alternatives.some((item: Condition) => {
    const expected = item.value.toLowerCase()
    if (!expected) return false
    if (item.comparison === 0) return actual.includes(expected)
    if (item.comparison === 1) return !actual.includes(expected)
    return item.comparison === 2 ? actual === expected : actual !== expected
  })
}

function metric(f: Flow, order: number): number {
  if (order === 1) return f.upload + f.download
  if (order === 2) return f.download
  if (order === 3) return f.upload
  if (order === 4) return f.end ? -1 : f.down
  if (order === 5) return f.end ? -1 : f.up
  return f.start
}

function canInspect(view: Snapshot, list: Listing, privacy: boolean): boolean {
  return !privacy && !list.dns && view.details && list.offset === view.offset &&
    (list.offset === 0 || list.pageVersion === view.pageVersion)
}

function filtered(view: Snapshot, list: Listing, privacy: boolean, filters: Condition[]): Flow[] {
  if (!canInspect(view, list, privacy)) return []
  const query = list.search.trim().toLowerCase()
  const groups = new Map<number, Condition[]>()
  for (const item of filters) {
    const group = groups.get(item.field)
    if (group) group.push(item)
    else groups.set(item.field, [item])
  }
  const checks = Array.from(groups.values())
  // The host reads the connection list before the close queue. A newer final record wins.
  const closed = new Set<string>(view.history.map((flow: Flow) => flow.id))
  const current = view.flows.filter((flow: Flow) => !closed.has(flow.id))
  const source = list.state === 3 ? view.history : list.state === 1 || (list.offset > 0 && !view.pageVersion) ?
    current : current.concat(view.history)
  const seen = new Set<string>()
  return source.filter((f: Flow) => {
    if (list.state === 1 && f.end) return false
    if (list.state === 2 && !f.failed) return false
    if (query && ![f.host, f.ip, f.source, f.port.toString(), f.network, f.chain, f.rule, f.payload]
      .join(' ').toLowerCase().includes(query)) return false
    if (seen.has(f.id) || !checks.every((group: Condition[]) => matches(f, group))) return false
    seen.add(f.id)
    return true
  })
}

export function requestRows(view: Snapshot, list: Listing, privacy: boolean): Flow[] {
  const rows = filtered(view, list, privacy, list.filters)
  return rows.sort((a: Flow, b: Flow) => metric(b, list.sort) - metric(a, list.sort) || b.start - a.start)
}

// Return -1 when no preview can be given. A genuine zero is useful feedback.
export function previewMatches(view: Snapshot, list: Listing, privacy: boolean, draft: Condition): number {
  if (!draft.value || !canInspect(view, list, privacy)) return -1
  return filtered(view, list, privacy, list.filters.concat([draft])).length
}

export function fieldValues(view: Snapshot, list: Listing, privacy: boolean, field: number): string[] {
  const other = list.filters.filter((item: Condition) => item.field !== field)
  return suggestions(filtered(view, list, privacy, other), field)
}

export class RequestHost {
  host: string
  rows: Flow[] = []
  upload: number = 0
  download: number = 0

  constructor(host: string) {
    this.host = host
  }
}

// This is a view of one filtered batch. Never merge records from different samples or sessions.
export function requestHosts(rows: Flow[]): RequestHost[] {
  const byName = new Map<string, RequestHost>()
  for (const row of rows) {
    const name = row.host.trim().toLowerCase().replace(/\.$/, '')
    const host = name.includes(':') || /^[0-9.]+$/.test(name) ? '' : name
    let group = byName.get(host)
    if (!group) {
      group = new RequestHost(host)
      byName.set(host, group)
    }
    group.rows.push(row)
    group.upload += row.upload
    group.download += row.download
  }
  return Array.from(byName.values())
}

export function requestAddress(flow: Flow): string {
  if (flow.limited) return '内容过长，明细已省略'
  const host = flow.host || flow.ip
  if (!host) return '未知目标'
  return (host.includes(':') && !host.startsWith('[') ? '[' + host + ']' : host) + ':' + flow.port
}

export function suggestions(rows: Flow[], field: number): string[] {
  const values = new Set<string>()
  for (const f of rows) {
    const value = flowField(f, field)
    if (value) values.add(value)
    if (values.size >= 6) break
  }
  return Array.from(values)
}
