import type { Details, Profile } from './State'

export function kernelLabel(mode: number): string {
  if (mode === 0 || mode === 2) return '稳定版 · 1a5fa602'
  if (mode === 1 || mode === 3) return '候选版 · 75f4014f'
  return '内核状态未知'
}

export function compatibleKernel(p: Profile, parsed: Details): boolean {
  const old = p.info
  if (!old.revision || parsed.revision !== old.revision || parsed.rules !== old.rules ||
    parsed.effective !== old.effective || parsed.originalExit !== old.originalExit ||
    (parsed.nodeSkipCount ?? 0) !== (old.nodeSkipCount ?? 0) ||
    (parsed.nodeDnsCount ?? 0) !== (old.nodeDnsCount ?? 0) ||
    JSON.stringify(parsed.nodes) !== JSON.stringify(old.nodes) || parsed.groups.length !== old.groups.length) return false
  for (const name of old.nodes) {
    if (old.protocols[name] !== parsed.protocols[name]) return false
  }
  for (let i = 0; i < old.groups.length; i++) {
    const a = old.groups[i]
    const b = parsed.groups[i]
    if (a.name !== b.name || a.kind !== b.kind || JSON.stringify(a.nodes) !== JSON.stringify(b.nodes)) return false
  }
  for (const name of Object.keys(p.picks)) {
    const group = name === 'GLOBAL' ? parsed.globalGroup : parsed.groups.find(g => g.name === name)
    if (!group || !group.nodes.includes(p.picks[name])) return false
  }
  return true
}
