import { connection } from '@kit.NetworkKit'
import { Layout, ProbeItem, ProbeReply, probeUrl } from '../domain/Dashboard'
import { resolverSockets } from '../domain/Network'
import { providerHost } from '../domain/ProviderPolicy'
import { current, globalGroup, Group, Profile } from '../domain/State'
import { core, id, profileRequest } from '../platform/Core'
import { Vault } from '../storage/Vault'

// Never send a built-in action, unselected automatic group or stale pick to the core.
function leaf(profile: Profile, name: string): string {
  const seen: string[] = []
  let next = name
  while (next && seen.length <= 128 && !seen.includes(next)) {
    if (['DIRECT', 'REJECT', 'PASS', 'COMPATIBLE', 'REJECT-DROP'].includes(next)) return ''
    if (profile.info.nodes.includes(next)) return next
    const group = next === 'GLOBAL' ? globalGroup(profile.info) : profile.info.groups.find((g: Group) => g.name === next)
    if (!group || group.kind !== 'select') return ''
    seen.push(next)
    const pick = Object.keys(profile.picks).includes(next) ? profile.picks[next] : group.nodes[0]
    if (!pick || !group.nodes.includes(pick)) return ''
    next = pick
  }
  return ''
}

function row(name: string, delay: number, status: string): ProbeItem {
  const item = new ProbeItem()
  item.name = name
  item.status = status
  item.delay = delay
  return item
}

// One job, one disposable native session. No background refresh, persisted measurements or VPN calls.
export class OfflineProbe {
  private readonly cache: string
  private readonly epoch: string = id()
  private stopped: boolean = false
  private used: boolean = false
  private opening: boolean = false
  private net: number = -1
  private dns: string[] = []
  private wake: () => void = () => {}

  private probeDoh: boolean
  constructor(cacheDir: string, probeDoh: boolean = false) {
    this.cache = cacheDir
    this.probeDoh = probeDoh
  }

  // SDK and bridge calls do not expose an AbortSignal. A cancellation wakes
  // the current await immediately. Late promises cannot start another batch.
  private bounded<T>(pending: Promise<T>, ms: number = 4000): Promise<T> {
    return new Promise<T>((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error('timeout')), ms)
      this.wake = () => { clearTimeout(timer); reject(new Error('expired')) }
      pending.then((value: T) => {
        clearTimeout(timer)
        resolve(value)
      }).catch((e: Error) => {
        clearTimeout(timer)
        reject(e)
      })
    })
  }

  private async close(): Promise<void> {
    try { await this.bounded(core<boolean>({ op: 'offline.close', epoch: this.epoch }), 2500) } catch {}
  }

  cancel(): void {
    if (this.stopped) return
    this.stopped = true
    this.wake()
  }

  private guard(): void {
    if (this.stopped) throw new Error('expired')
  }

  private wait(): Promise<void> {
    return new Promise<void>((resolve) => {
      const timer = setTimeout(resolve, 220)
      this.wake = () => { clearTimeout(timer); resolve() }
    })
  }

  private async checkNetwork(): Promise<void> {
    this.guard()
    try {
      const currentNet = await connection.getDefaultNet()
      const available = await connection.getAllNets()
      if (!available.some((item: connection.NetHandle) => item.netId === currentNet.netId)) throw new Error('network')
      for (const item of available) {
        const caps = await connection.getNetCapabilities(item)
        if (caps.bearerTypes.includes(connection.NetBearType.BEARER_VPN)) throw new Error('conflict')
      }
      if (this.net >= 0 && this.net !== currentNet.netId) throw new Error('network')
      const values = (await connection.getConnectionProperties(currentNet)).dnses.map((v: connection.NetAddress) => v.address)
      const servers = resolverSockets(values, [], false)
      if (this.net >= 0 && servers.slice().sort().join(',') !== this.dns.slice().sort().join(',')) throw new Error('network')
      this.dns = servers
      this.net = currentNet.netId
    } catch (e) {
      this.guard()
      const code = (e as Error).message
      throw new Error(['network', 'conflict', 'dns'].includes(code) ? code : 'networkCheck')
    }
    this.guard()
  }

  private async batch(names: string[], nodeTimeoutMs: number, emit: (items: ProbeItem[]) => void): Promise<void> {
    await this.bounded(this.checkNetwork())
    this.guard()
    const token = id()
    // Reserve 3 s each for the native poller and the foreground network checks.
    const until = Date.now() + nodeTimeoutMs + 6000
    const received: string[] = []
    let verified = Date.now()
    await this.bounded(core<boolean>({ op: 'offline.probe', epoch: this.epoch, target: token, names: names,
      nodeTimeoutMs: nodeTimeoutMs }))
    while (true) {
      this.guard()
      if (Date.now() >= until) throw new Error('timeout')
      const reply = await this.bounded(core<ProbeReply>({ op: 'offline.poll', epoch: this.epoch, target: token }),
        Math.min(4000, until - Date.now()))
      if (!reply || typeof reply.done !== 'boolean' || !Array.isArray(reply.items) || reply.items.length > names.length) {
        throw new Error('reply')
      }
      // Empty polls can outnumber replies by a factor of 25. Sockets are pinned
      // natively. Recheck before exposing any new data and at least once a second.
      if (reply.done || reply.items.some((r: ProbeItem) => !r || !received.includes(r.name)) || Date.now() - verified >= 1000) {
        await this.bounded(this.checkNetwork())
        verified = Date.now()
      }
      this.guard()
      const fresh: ProbeItem[] = []
      for (const item of reply.items) {
        if (!item || !names.includes(item.name) || !Number.isInteger(item.delay) || item.delay < -2 ||
          (!['', 'reply', 'deadline'].includes(item.status) && (item.delay !== -2 ||
          !['siteTlsName', 'siteTlsTrust', 'siteTlsHandshake', 'tlsName', 'tlsTrust', 'dnsFailure', 'dialDenied', 'tlsHandshake'].includes(item.status)))) throw new Error('reply')
        if (received.includes(item.name)) continue
        received.push(item.name)
        fresh.push(item)
      }
      if (fresh.length) emit(fresh)
      if (reply.done) {
        if (received.length !== names.length) throw new Error('reply')
        return
      }
      this.guard()
      await this.wait()
    }
  }

  async check(vault: Vault, profile: Profile, names: string[], url: string,
    progress: (items: ProbeItem[], probes: ProbeItem[]) => void, nodeTimeoutMs: number = Layout.defaultNodeTimeout,
    onNetwork?: (netId: number) => void): Promise<ProbeItem[]> {
    if (this.used || this.stopped) throw new Error('expired')
    if (!Layout.nodeTimeouts.includes(nodeTimeoutMs)) throw new Error('input')
    this.used = true
    const site = probeUrl(url)
    if (!providerHost(site)) throw new Error('probeUrl')
    if (!names.length || names.length > 128 || names.some((name: string) => !name)) throw new Error('target')
    if (!profile.id || !profile.info.revision || profile.source === '示例') throw new Error('revision')
    const library = await this.bounded(vault.library(), 10000)
    const saved = current(library.profiles, profile.id, profile.info.revision)
    this.guard()
    if (library.privacy || !saved || saved.updated !== profile.updated || saved.source === '示例') throw new Error('expired')
    const requested = Array.from(new Set<string>(names))
    const resolved = requested.map((name: string) => leaf(saved, name))
    const targets = Array.from(new Set<string>(resolved.filter((name: string) => !!name)))
    const all: ProbeItem[] = []
    const publish = (items: ProbeItem[], probes: ProbeItem[] = []): void => {
      this.guard()
      if (!items.length) return
      all.push(...items)
      progress(items, probes)
    }
    let accepted: string[] = []
    try {
      if (targets.length) {
        const body = await this.bounded(vault.payload(saved), 10000)
        await this.bounded(this.checkNetwork())
        this.guard()
        if (onNetwork) onNetwork(this.net)
        this.guard()
        const request = profileRequest(body.text, saved.routing)
        request.op = 'offline.open'
        if (this.probeDoh) request.probeDoh = true
        request.home = this.cache
        request.epoch = this.epoch
        request.target = this.net.toString()
        request.dns = this.dns.slice()
        request.revision = saved.info.revision
        request.names = targets
        request.url = site
        this.opening = true
        const opening = core<string[]>(request)
        // A queued N-API open can finish after cancel already sent its close.
        opening.then(() => { if (!this.opening) this.close() }).catch(() => {})
        accepted = await this.bounded(opening, 15000)
        this.guard()
        if (!Array.isArray(accepted) || accepted.some((value: string) => !targets.includes(value)) ||
          new Set<string>(accepted).size !== accepted.length) throw new Error('reply')
      }
      publish(requested.filter((_: string, i: number) => !accepted.includes(resolved[i]))
        .map((name: string) => row(name, -2, 'skipped')))
      for (let offset = 0; offset < accepted.length;) {
        // Both offline.probe and offline.poll use the 64 KiB control lane.
        // Leave 10 KiB for status fields and the envelope, including escaped names.
        let budget = 54 * 1024
        const start = offset
        while (offset < accepted.length && offset - start < Layout.nodeBatchSize) {
          budget -= 3 * JSON.stringify(accepted[offset]).length + 1
          if (budget < 0 && offset > start) break
          offset++
        }
        await this.batch(accepted.slice(start, offset), nodeTimeoutMs, (entries: ProbeItem[]) => {
          // Publish once per native poll, even when many nodes finish together.
          const rows: ProbeItem[] = []
          for (const entry of entries) {
            resolved.forEach((target: string, i: number) => {
              if (target === entry.name) rows.push(row(requested[i], entry.delay, entry.status))
            })
          }
          publish(rows, entries)
        })
      }
    } finally {
      if (this.opening) {
        this.opening = false
        await this.close()
      }
      this.net = -1
      this.dns = []
      this.wake = () => {}
    }
    this.guard()
    this.stopped = true
    return all
  }
}
