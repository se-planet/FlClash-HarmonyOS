import type { CatalogCopy } from './CommitJournal'
import type { Profile, Payload, Details, Rule } from '../domain/State'

function strings(values: string[]): boolean {
  return Array.isArray(values) && values.every((v: string) => typeof v === 'string')
}

// Parser output, source identifiers and session commands are never trusted across devices.
export async function checkTransfer(input: string, parse: (p: Profile, body: Payload) => Promise<Details>,
  resolvers: (text: string, dual: boolean) => string[], current: () => boolean, manualReview: boolean = false): Promise<CatalogCopy> {
  const copy = JSON.parse(input) as CatalogCopy
  if (!copy || copy.slot !== 'transfer' || !Number.isSafeInteger(copy.at) || copy.at <= 0 ||
    !/^[a-f0-9]{32}$/.test(copy.id) || !Array.isArray(copy.bodies) || Object.keys(copy).length !== 5) throw new Error('backup')
  const lib = copy.library
  if (!lib || !Array.isArray(lib.profiles) || !lib.profiles.length || !Array.isArray(lib.previous) ||
    lib.profiles.length + lib.previous.length !== copy.bodies.length || !strings(lib.history) ||
    !strings(lib.dnsServers) || typeof lib.ipv6 !== 'boolean' || typeof lib.privacy !== 'boolean' ||
    typeof lib.material !== 'boolean' || typeof lib.follow !== 'boolean' || lib.appliedOp !== '') throw new Error('backup')
  if (lib.dnsServers.length && JSON.stringify(resolvers(lib.dnsServers.join('\n'), lib.ipv6)) !==
    JSON.stringify(lib.dnsServers)) throw new Error('dnsInput')
  const all = lib.profiles.concat(lib.previous)
  const ids = new Set<string>()
  const history = new Set<string>()
  for (let i = 0; i < all.length; i++) {
    if (!current()) throw new Error('expired')
    const p = all[i]
    const body = copy.bodies[i]
    const prior = i >= lib.profiles.length
    const seen = prior ? history : ids
    if (!p || !body || Object.keys(body).length !== (p.source === '集合快照' ? 3 : 2) ||
      (p.source === '集合快照' && (typeof body.template !== 'string' || !body.template ||
        body.template.length > 262144 || body.template.includes('\u0000'))) || typeof body.text !== 'string' || !body.text ||
      body.text.includes('\u0000') || typeof body.url !== 'string' || (p.source === '订阅') !== !!body.url ||
      (body.url && (body.url.length > 4096 || !/^https?:\/\/[a-zA-Z0-9.-]+(:\d{1,5})?([/?][^\s#]*)?$/.test(body.url))) ||
      typeof p.id !== 'string' || !/^[a-f0-9]{32}$/.test(p.id) || seen.has(p.id) || (prior && !ids.has(p.id)) ||
      !['订阅', '示例', '文件', '文本', '节点分享', '本地副本', '集合快照'].includes(p.source) || typeof p.name !== 'string' || !p.name.trim() ||
      typeof p.note !== 'string' || typeof p.usage !== 'string' || typeof p.pinned !== 'boolean' ||
      (p.autoName !== undefined && typeof p.autoName !== 'string') ||
      (p.manualName !== undefined && typeof p.manualName !== 'boolean') ||
      !Number.isSafeInteger(p.updated) || !strings(p.favorites) || !p.info || !/^[a-f0-9]{64}$/.test(p.info.revision) ||
      !['direct', 'rule', 'global'].includes(p.mode) || !p.picks || typeof p.picks !== 'object' ||
      Array.isArray(p.picks) || !p.routing || !strings(p.routing.muted) || typeof p.routing.fallback !== 'string' ||
      !Array.isArray(p.routing.rules) || !p.routing.rules.every((r: Rule) => !!r &&
        typeof r.enabled === 'boolean' && typeof r.target === 'string' && typeof r.kind === 'string' &&
        typeof r.value === 'string')) throw new Error('backup')
    seen.add(p.id)
    const details = await parse(p, body)
    if (!current()) throw new Error('expired')
    if (details.revision !== p.info.revision || !details.nodes.length) throw new Error('revision')
    const count = details.nodeSkipCount ?? 0
    if (!Number.isSafeInteger(count) || count < 0 || count > details.nodes.length) throw new Error('revision')
    if (count && !manualReview) throw new Error(prior ? 'historyTrust' : 'catalogTrust')
    for (const name of Object.keys(p.picks)) {
      const group = name === 'GLOBAL' ? details.globalGroup : details.groups.find(g => g.name === name)
      if (!group || typeof p.picks[name] !== 'string' || !group.nodes.includes(p.picks[name])) throw new Error('revision')
    }
    p.info = details
    p.payloadKey = undefined
  }
  if (!ids.has(lib.selected)) throw new Error('backup')
  return copy
}
