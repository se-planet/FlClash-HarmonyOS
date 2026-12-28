import type { Library } from '../../domain/State'
import type { CatalogCopy } from '../../storage/CommitJournal'

export class RecoveryRow {
  slot: string
  title: string
  token: string = ''
  at: number = 0
  text: string = '暂无副本'

  constructor(slot: string, title: string) {
    this.slot = slot
    this.title = title
  }
}

export async function recoveryRows(live: Library, files: string[], read: (slot: string) => Promise<CatalogCopy>,
  active: () => boolean): Promise<RecoveryRow[]> {
  const rows = [new RecoveryRow('manual', '手动备份'), new RecoveryRow('undo', '整库替换前'),
    new RecoveryRow('restart', '重连前'), new RecoveryRow('kernel', '内核切换前')]
  if (files.includes('catalog-manualA')) rows.push(new RecoveryRow('manualA', '手动历史 A'))
  if (files.includes('catalog-manualB')) rows.push(new RecoveryRow('manualB', '手动历史 B'))
  const nodes = (lib: Library): number => lib.profiles.reduce((n: number, p) => n + p.info.nodes.length, 0)
  const count = nodes(live)
  for (const row of rows) {
    if (!active()) return []
    if (!files.includes('catalog-' + row.slot)) continue
    try {
      const copy = await read(row.slot)
      const lib = copy.library
      row.text = '当前 → 副本 · 配置 ' + live.profiles.length + ' → ' + lib.profiles.length +
        '，历史 ' + live.previous.length + ' → ' + lib.previous.length + '，节点 ' + count + ' → ' + nodes(lib)
      const currentIds = new Set<string>(live.profiles.map(p => p.id))
      const keep = lib.profiles.filter(p => currentIds.has(p.id)).length
      row.text += '。整库恢复将新增 ' + (lib.profiles.length - keep) + ' 份、移除 ' +
        (live.profiles.length - keep) + ' 份。'
      if (lib.selected !== live.selected) row.text += '当前选择会变化。'
      if (lib.ipv6 !== live.ipv6 || JSON.stringify(lib.dnsServers) !== JSON.stringify(live.dnsServers)) {
        row.text += 'DNS 或 IPv6 设置会变化。'
      }
      row.at = copy.at
      row.token = copy.id
    } catch {
      row.text = '副本无法读取，已保留原文件'
    }
  }
  return active() ? rows : []
}

export class ExtractRow {
  index: number
  text: string

  constructor(index: number, text: string) {
    this.index = index
    this.text = text
  }
}

export function extractRows(copy: CatalogCopy): ExtractRow[] {
  const lib = copy.library
  const result: ExtractRow[] = []
  lib.profiles.concat(lib.previous).forEach((p, index: number) => {
    const old = index >= lib.profiles.length
    const number = index + 1 - (old ? lib.profiles.length : 0)
    const prefix = old ? '历史版本 ' : '配置 '
    result.push(new ExtractRow(index, prefix + number + ' · ' + p.info.nodes.length +
      ' 个节点，' + p.info.rules + ' 条规则' + (p.id === lib.selected && !old ? ' · 备份时选中' : '') +
      (p.routing?.scope?.mode && p.routing.scope.mode !== 'all' ? ' · 含应用范围' : '')))
  })
  return result
}
