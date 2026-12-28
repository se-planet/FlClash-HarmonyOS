import type { Profile } from './State'

export class ProfileChanges {
  added: number = 0
  removed: number = 0
  protocols: number = 0
  addedGroups: number = 0
  removedGroups: number = 0
  changedGroups: number = 0
  newMembers: number = 0
  lostMembers: number = 0
  reorderedGroups: number = 0
  kinds: number = 0
  lostPicks: number = 0
  lostFavorites: number = 0
  summary: string = ''
  names: string[] = []

  record(kind: string, name: string, hidden: boolean): void {
    if (hidden || !name || this.names.length >= 8) return
    const safe = /[:@/?#=&\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]|token|password|secret|[a-z0-9_-]{24}/i.test(name)
      ? '已隐藏' : name.slice(0, 40)
    this.names.push(kind + ' · ' + safe)
  }
}

export function profileChanges(before: Profile, after: Profile, hidden: boolean = true): ProfileChanges {
  const d = new ProfileChanges()
  const old = new Set<string>(before.info.nodes)
  const next = new Set<string>(after.info.nodes)
  next.forEach((name: string) => {
    if (!old.has(name)) { d.added++; d.record('新增节点', name, hidden) }
    else if (before.info.protocols?.[name] !== after.info.protocols?.[name]) {
      d.protocols++
      d.record('协议改变', name, hidden)
    }
  })
  old.forEach((name: string) => {
    if (!next.has(name)) { d.removed++; d.record('移除节点', name, hidden) }
  })
  const groups = new Map<string, number>()
  before.info.groups.forEach((g, index: number) => groups.set(g.name, index))
  for (const g of after.info.groups) {
    if (!groups.has(g.name)) { d.addedGroups++; d.record('新增组', g.name, hidden) }
    else {
      const prior = before.info.groups[groups.get(g.name)!]
      const a = prior.nodes || []
      const b = g.nodes || []
      if (prior.kind !== g.kind || JSON.stringify(a) !== JSON.stringify(b)) {
        d.changedGroups++
        if (prior.kind !== g.kind) d.kinds++
        const positions = new Map<string, number>()
        a.forEach((name: string, index: number) => positions.set(name, index))
        let last = -1
        let reordered = false
        for (const name of b) {
          const position = positions.get(name)
          if (position === undefined) d.newMembers++
          else {
            if (position < last) reordered = true
            last = position
            positions.delete(name)
          }
        }
        d.lostMembers += positions.size
        if (reordered) d.reorderedGroups++
        d.record('组设置改变', g.name, hidden)
      }
    }
    groups.delete(g.name)
  }
  d.removedGroups = groups.size
  groups.forEach((value: number, name: string) => d.record('移除组', name, hidden))
  for (const key of Object.keys(before.picks)) {
    if (before.picks[key] !== after.picks[key]) { d.lostPicks++; d.record('选择失效', key, hidden) }
  }
  const retained = new Set<string>(after.favorites || [])
  for (const key of before.favorites || []) {
    if (!retained.has(key)) { d.lostFavorites++; d.record('收藏失效', key, hidden) }
  }
  d.summary = '按名称对比 · 新增 ' + d.added + ' 个节点，移除 ' + d.removed + ' 个，同名协议变化 ' + d.protocols +
    ' 个。策略组 ' + before.info.groups.length + ' → ' + after.info.groups.length + '，新增 ' + d.addedGroups +
    '，移除 ' + d.removedGroups + '，类型、成员或顺序变化 ' + d.changedGroups +
    '。规则 ' + before.info.rules + ' → ' + after.info.rules + '。'
  if (d.changedGroups) d.summary += '同名组内新增成员 ' + d.newMembers + ' 项，移除 ' + d.lostMembers +
    ' 项，保留成员顺序变化 ' + d.reorderedGroups + ' 组，类型变化 ' + d.kinds + ' 组。'
  if (d.lostPicks || d.lostFavorites) d.summary += '无法保留 ' + d.lostPicks + ' 项选择、' + d.lostFavorites + ' 项收藏。'
  return d
}
