import { Details, Group, Profile, globalGroup, ruleExit } from './State'
import { ProbeItem, rank } from './Dashboard'
import { protocolLabel, searchNodes, unreachable } from './NodeResults'

interface RankedList {
  order: string[]
  delays?: ProbeItem[]
  sort: number
  rows: string[]
}

interface VisibleList {
  order: string[]
  protocols?: Record<string, string>
  stars?: string[]
  failures?: ProbeItem[]
  query: string
  located: string
  rows: string[]
}

// Array and Details inputs are immutable snapshots. Per-group caches live only for the current profile revision.
export class NodePresentation {
  private info?: Details
  private generation: number = 0

  // ArkUI ForEach retains closures for equal keys. Journal commits can
  // replace all group objects even when the subscription revision is unchanged.
  snapshotKey(p: Profile): number {
    this.prepare(p.info)
    return this.generation
  }
  private regular: Group[] = []
  private global: Group[] = []
  private positions: Map<string, number> = new Map<string, number>()
  private kinds: Map<string, string> = new Map<string, string>()
  private favorites?: string[]
  private starred: Set<string> = new Set<string>()
  private results?: ProbeItem[]
  private byName: Map<string, ProbeItem> = new Map<string, ProbeItem>()
  private failed: Set<string> = new Set<string>()
  private directory: Group[] = []
  private ranked: Map<string[], RankedList> = new Map<string[], RankedList>()
  private visible: Map<string[], VisibleList> = new Map<string[], VisibleList>()
  private frozen?: ProbeItem[]

  private prepare(info: Details): void {
    if (this.info === info) return
    this.generation++
    this.regular = []
    this.global = []
    this.directory = []
    this.ranked.clear()
    this.visible.clear()
    this.frozen = undefined
    this.positions.clear()
    this.kinds.clear()
    for (const g of info.groups) {
      if (!this.kinds.has(g.name)) this.kinds.set(g.name, g.kind)
      if (g.name === 'GLOBAL') continue
      if (!this.positions.has(g.name)) this.positions.set(g.name, this.regular.length)
      this.regular.push(g)
    }
    this.info = info
  }

  groups(p: Profile, mode: string): Group[] {
    this.prepare(p.info)
    if (mode !== 'global' && this.regular.length) return this.regular
    if (!this.global.length) this.global = [globalGroup(p.info)]
    return this.global
  }

  // The directory may show several selectors in global mode. Only GLOBAL drives the dashboard.
  catalog(p: Profile, mode: string): Group[] {
    if (mode === 'direct') return []
    const primary = this.groups(p, mode)
    if (mode !== 'global' || !this.regular.length) return primary
    if (!this.directory.length) this.directory = primary.concat(this.regular)
    return this.directory
  }

  browse(p: Profile, mode: string, name: string, inspected: string): Group {
    const entries = this.catalog(p, mode)
    if (name) {
      const index = this.positions.get(name)
      if (index !== undefined && entries.length) return this.regular[index]
      if (name === 'GLOBAL' && entries[0]?.name === name) return entries[0]
    }
    return this.group(p, mode, inspected)
  }

  contains(p: Profile, mode: string, g: Group): boolean {
    return mode !== 'direct' && this.browse(p, mode, g.name, '') === g
  }

  algorithm(kind: string): string {
    if (kind === 'select') return '手动选择'
    if (kind === 'url-test') return '延迟优选'
    if (kind === 'fallback') return '故障切换'
    if (kind === 'load-balance') return '负载均衡'
    return kind || '自动策略'
  }

  memberKind(p: Profile, name: string): string {
    const label = protocolLabel(p.info.protocols, name)
    if (label) return label
    this.prepare(p.info)
    const kind = this.kinds.get(name)
    if (kind) return this.algorithm(kind)
    return name === 'DIRECT' ? 'Direct' : name === 'REJECT' ? 'Reject' : '内置策略'
  }

  freeze(delays: ProbeItem[]): void {
    this.frozen = delays
  }

  members(order: string[], protocols: Record<string, string>, stars: string[], filter: string,
    onlyStars: boolean, hideFailed: boolean, delays: ProbeItem[], located: string, sort: number, waiting: boolean): string[] {
    // Freeze the inputs, not one group's order. Several open groups can share the same node.
    const snapshot = waiting && this.frozen ? this.frozen : delays
    return this.filtered(order, protocols, stars, filter, onlyStars, hideFailed, snapshot, located, sort, false)
  }

  index(p: Profile, mode: string, inspected: string): number {
    this.prepare(p.info)
    if (mode === 'global' || !this.regular.length) return 0
    return this.positions.get(inspected) ?? this.positions.get(ruleExit(p)) ?? 0
  }

  group(p: Profile, mode: string, inspected: string): Group {
    return this.groups(p, mode)[this.index(p, mode, inspected)]
  }

  kind(p: Profile, name: string, active: boolean): string {
    const protocol = protocolLabel(p.info.protocols, name)
    if (protocol) return protocol
    this.prepare(p.info)
    const kind = this.kinds.get(name)
    if (kind === undefined) return '内置策略'
    if (active) return '策略组'
    return kind === 'select' ? '策略组 · 沿用所选节点' : '自动策略'
  }

  private favoriteNames(stars: string[]): Set<string> {
    if (this.favorites !== stars) {
      this.starred = new Set<string>(stars)
      this.favorites = stars
    }
    return this.starred
  }

  favorite(stars: string[], name: string): boolean {
    return this.favoriteNames(stars).has(name)
  }

  private prepareResults(delays: ProbeItem[]): void {
    if (this.results === delays) return
    this.byName.clear()
    this.failed.clear()
    for (const row of delays) {
      if (!this.byName.has(row.name)) this.byName.set(row.name, row)
      if (unreachable(row)) this.failed.add(row.name)
    }
    this.results = delays
  }

  result(delays: ProbeItem[], name: string): ProbeItem | undefined {
    this.prepareResults(delays)
    return this.byName.get(name)
  }

  private ordered(order: string[], sort: number, delays: ProbeItem[]): string[] {
    const source = sort && sort !== 2 ? delays : undefined
    const prior = this.ranked.get(order)
    if (prior && prior.order === order && prior.sort === sort && prior.delays === source) return prior.rows
    const rows = rank(order, sort, delays)
    this.ranked.set(order, { order: order, sort: sort, delays: source, rows: rows })
    return rows
  }

  filtered(order: string[], protocols: Record<string, string>, stars: string[], filter: string,
    onlyStars: boolean, hideFailed: boolean, delays: ProbeItem[], located: string, sort: number, waiting: boolean): string[] {
    // A running batch keeps its tap targets in place. Ranking a stable order once also serves every search term.
    const ordered = this.ordered(order, waiting || located ? 0 : sort, delays)
    const query = located ? '' : filter.trim().toLowerCase()
    const labels = query ? protocols : undefined
    const favorites = !located && onlyStars ? stars : undefined
    const failures = !located && !waiting && hideFailed ? delays : undefined
    const prior = this.visible.get(order)
    if (prior && prior.order === ordered && prior.protocols === labels && prior.query === query &&
      prior.stars === favorites && prior.failures === failures && prior.located === located) return prior.rows

    let candidates = ordered
    if (favorites || failures) {
      const starred = favorites ? this.favoriteNames(favorites) : undefined
      if (failures) this.prepareResults(failures)
      candidates = ordered.filter((name: string) => (!starred || starred.has(name)) && (!failures || !this.failed.has(name)))
    }
    const rows = candidates !== ordered && !query ? candidates :
      searchNodes(candidates, protocols, stars, query, false, false, delays, located)
    this.visible.set(order, { order: ordered, protocols: labels, stars: favorites, failures: failures,
      query: query, located: located, rows: rows })
    return rows
  }
}
