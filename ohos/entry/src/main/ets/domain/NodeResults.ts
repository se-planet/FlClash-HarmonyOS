import type { ProbeItem } from './Dashboard'

export function unreachable(p: ProbeItem): boolean {
  return p.delay <= 0 && p.status !== 'skipped'
}

export function nodeTone(delay: number): string {
  if (delay <= 0) return 'none'
  if (delay <= 180) return 'fast'
  return delay <= 400 ? 'moderate' : 'slow'
}

// Group names are controlled by the subscription and can collide with Object methods.
export function protocolLabel(protocols: Record<string, string> | undefined, name: string): string {
  const value = protocols?.[name]
  return typeof value === 'string' ? value : ''
}

export function searchNodes(nodes: string[], protocols: Record<string, string>, favorites: string[],
  filter: string, onlyStars: boolean, hideFailed: boolean, delays: ProbeItem[], located: string): string[] {
  if (located) return nodes.includes(located) ? [located] : []
  if (onlyStars && !favorites.length) return []
  const q = filter.trim().toLowerCase()
  if (!q && !onlyStars && (!hideFailed || !delays.length)) return nodes.slice()
  const stars = onlyStars ? new Set<string>(favorites) : undefined
  const failed = new Set<string>()
  if (hideFailed) {
    for (const row of delays) if (unreachable(row)) failed.add(row.name)
  }
  return nodes.filter((n: string) => (!stars || stars.has(n)) && (!hideFailed || !failed.has(n)) &&
    (!q || n.toLowerCase().includes(q) || protocolLabel(protocols, n).toLowerCase().includes(q)))
}

export function mergeDelays(current: ProbeItem[], results: ProbeItem[]): ProbeItem[] {
  if (!results.length) return current.slice()
  if (!current.length) return results.slice()
  if (results.length === 1) {
    const incoming = results[0]
    const next = current.filter((p: ProbeItem) => p.name !== incoming.name)
    next.push(incoming)
    return next
  }
  const names = new Set<string>(results.map((p: ProbeItem) => p.name))
  return current.filter((p: ProbeItem) => !names.has(p.name)).concat(results)
}


// An offline result can also be shown on several selectors which share its node.
// Progress counts visible rows. Success and failure count actual network requests.
export class DelaySummary {
  done: number = 0
  checked: number = 0
  ok: number = 0
  timedOut: number = 0
  failed: number = 0
  skipped: number = 0
  reused: number = 0

  add(rows: ProbeItem[]): void {
    const first = rows.find((v: ProbeItem) => v.status !== 'skipped')
    this.addFrame(rows, first ? [first] : [])
  }

  // A UI frame may contain multiple independent probes and aliases of each.
  addFrame(rows: ProbeItem[], probes: ProbeItem[]): void {
    this.done += rows.length
    const skipped = rows.filter((v: ProbeItem) => v.status === 'skipped').length
    this.skipped += skipped
    this.checked += probes.length
    this.reused += rows.length - skipped - probes.length
    for (const probe of probes) {
      if (probe.delay > 0) this.ok++
      else if (probe.delay === -1) this.timedOut++
      else this.failed++
    }
  }

  message(): string {
    return '实测 ' + this.checked + ' · 可用 ' + this.ok + (this.timedOut ? ' · 超时 ' + this.timedOut : '') +
      (this.failed ? ' · 失败 ' + this.failed : '') + (this.reused ? ' · 复用 ' + this.reused : '') +
      (this.skipped ? ' · 跳过 ' + this.skipped : '')
  }
}
