export class LineChanges {
  added: number = 0
  removed: number = 0
  reordered: boolean = false
  first: number = 0
}

// Match duplicate occurrences in source order. A simple insertion shifts
// indices but does not change the relative priority of retained rules.
export function lineChanges(before: string[], after: string[]): LineChanges {
  const result = new LineChanges()
  const positions = new Map<string, number[]>()
  for (let i = before.length - 1; i >= 0; i--) {
    const group = positions.get(before[i]) || []
    group.push(i)
    positions.set(before[i], group)
  }
  let prior = -1
  for (let i = 0; i < after.length; i++) {
    if (!result.first && before[i] !== after[i]) result.first = i + 1
    const pos = positions.get(after[i])?.pop()
    if (pos === undefined) result.added++
    else {
      if (pos < prior) result.reordered = true
      prior = pos
    }
  }
  if (!result.first && before.length > after.length) result.first = after.length + 1
  result.removed = before.length + result.added - after.length
  if (result.reordered && (!result.added || !result.removed)) {
    const shorter = result.added ? before : after
    const longer = result.added ? after : before
    let index = 0
    for (const line of longer) {
      if (index < shorter.length && line === shorter[index]) index++
    }
    result.reordered = index !== shorter.length
  }
  return result
}

export class Destination {
  host: string = ''
  port: number = 0
}

export class Inspection {
  text: string = ''
  next: number = 0
  total: number = 0
}

export async function inspectChanges(nodes: string[], previous: string[], offset: number,
  lines: (old: boolean) => Promise<string[]>, read: (old: boolean, name: string) => Promise<Destination>,
  valid: () => boolean): Promise<Inspection> {
  const result = new Inspection()
  const old = new Set<string>(previous)
  const retained = nodes.filter((n: string) => old.has(n))
  result.total = retained.length
  if (!Number.isSafeInteger(offset) || offset < 0 || offset > retained.length || !valid()) throw new Error('expired')
  if (!offset) {
    try {
      const before = await lines(true)
      if (!valid()) throw new Error('expired')
      const delta = lineChanges(before, await lines(false))
      result.text = delta.first ? '原始规则从第 ' + delta.first + ' 条开始不同，新增 ' + delta.added +
        ' 条，移除 ' + delta.removed + ' 条。' + (delta.reordered ? '保留规则的匹配顺序已变化。' : '') : '原始规则和顺序未变。'
    } catch {
      result.text = '无法逐条比较原始规则，请核对配置。'
    }
  }
  const end = Math.min(offset + 16, retained.length)
  let changed = 0
  let skipped = 0
  const indexes: number[] = []
  for (let i = offset; i < end; i++) {
    if (!valid()) throw new Error('expired')
    try {
      const a = await read(true, retained[i])
      if (!valid()) throw new Error('expired')
      const b = await read(false, retained[i])
      if (!a.host || !b.host || !a.port || !b.port) skipped++
      else if (a.host !== b.host || a.port !== b.port) {
        changed++
        indexes.push(i + 1)
      }
    } catch { skipped++ }
  }
  if (!valid()) throw new Error('expired')
  result.next = end
  result.text += retained.length ? '\n同名节点第 ' + (offset + 1) + '–' + end + ' 项，共 ' + retained.length +
    ' 项。地址或端口改变 ' + changed + ' 项，无法比较 ' + skipped + ' 项。' +
    (indexes.length ? '变化序号（按新版同名节点顺序） ' + indexes.join('、') : '') : '没有同名节点。'
  return result
}
