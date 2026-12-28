import { connection } from '@kit.NetworkKit'
import { resolverSockets, tunnelLinks } from '../domain/Network'
import { current, Intent, Library, Profile, Receipt } from '../domain/State'

export function validNetId(netId: number): boolean {
  return Number.isSafeInteger(netId) && netId >= 100
}

function physical(bearer: connection.NetBearType): boolean {
  return bearer === connection.NetBearType.BEARER_CELLULAR || bearer === connection.NetBearType.BEARER_WIFI ||
    bearer === connection.NetBearType.BEARER_BLUETOOTH || bearer === connection.NetBearType.BEARER_ETHERNET
}

export class NetworkFacts {
  networkList: boolean = false
  networkAvailable: boolean = false
  bearerFields: boolean = false
  vpnVisible: boolean = false
  defaultListed: boolean = false

  async inspect(requireDefault: boolean): Promise<connection.NetHandle | undefined> {
    try {
      const nets = await connection.getAllNets()
      if (!Array.isArray(nets)) return undefined
      this.networkList = true
      this.networkAvailable = nets.length > 0
      const seen = new Set<number>()
      let complete = this.networkAvailable
      for (const net of nets) {
        if (!validNetId(net?.netId) || seen.has(net.netId)) {
          complete = false
          continue
        }
        seen.add(net.netId)
        try {
          const types = (await connection.getNetCapabilities(net)).bearerTypes
          if (!Array.isArray(types)) {
            complete = false
            continue
          }
          if (types.includes(connection.NetBearType.BEARER_VPN)) this.vpnVisible = true
          if (types.length !== 1 || (!physical(types[0]) && types[0] !== connection.NetBearType.BEARER_VPN)) {
            complete = false
          }
        } catch { complete = false }
      }
      this.bearerFields = complete
      if (!requireDefault || !complete || this.vpnVisible) return undefined
      const current = await connection.getDefaultNet()
      if (!validNetId(current?.netId) || !seen.has(current.netId)) return undefined
      this.defaultListed = true
      return current
    } catch { return undefined }
  }
}

export async function checkedPhysical(expected: number = 0): Promise<connection.NetHandle> {
  const facts = new NetworkFacts()
  const current = await facts.inspect(true)
  if (facts.vpnVisible) throw new Error('conflict')
  if (!current) throw new Error('networkRead')
  if (expected && expected !== current.netId) throw new Error('physicalSwitch')
  return current
}

function defaultCoverage(routes: connection.RouteInfo[], ipv6: boolean): boolean {
  return routes.some((r: connection.RouteInfo) => {
    if (r.isExcludedRoute === true || r.destination.prefixLength !== 0) return false
    const ip = r.destination.address.address
    return ipv6 ? ip === '::' || ip === '0:0:0:0:0:0:0:0' : ip === '0.0.0.0'
  })
}

async function vpnEvidence(ipv6: boolean): Promise<string> {
  const nets = await connection.getAllNets()
  if (!Array.isArray(nets) || nets.length > 128) return 'routeRead'
  let candidate: connection.NetHandle | undefined = undefined
  let incomplete = false
  const seen = new Set<number>()
  for (const net of nets) {
    if (!validNetId(net?.netId) || seen.has(net.netId)) {
      incomplete = true
      continue
    }
    seen.add(net.netId)
    try {
      const bearers = (await connection.getNetCapabilities(net)).bearerTypes
      if (!bearers.length) incomplete = true
      if (!bearers.includes(connection.NetBearType.BEARER_VPN)) continue
      if (candidate || bearers.length !== 1) return 'routeOwner'
      candidate = net
    } catch { incomplete = true }
  }
  if (!candidate) return incomplete ? 'routeRead' : 'vpnRoute'
  const properties = await connection.getConnectionProperties(candidate)
  if (incomplete) return 'routeRead'
  const expected = tunnelLinks(false)[0]
  if (!properties.linkAddresses.some((link: connection.LinkAddress) =>
    link.address.address === expected.address && link.prefixLength === expected.prefix)) return 'routeOwner'
  if (!defaultCoverage(properties.routes, false) || (ipv6 && !defaultCoverage(properties.routes, true))) return 'routeFamily'
  // NetworkKit defines getDefaultNet() as a non-VPN bearer. Only the VPN
  // handle's own addresses and routes can describe this tunnel's coverage.
  return ''
}

export async function checkedVpnDefaultRoute(retries: number = 10, delayMs: number = 200, ipv6: boolean = false,
  timeoutMs: number = 3500, cancelled: () => boolean = () => false): Promise<void> {
  let reason = 'routeRead'
  let expired = false
  let timer = -1
  const budget = new Promise<string>((resolve) => {
    timer = setTimeout(() => {
      expired = true
      resolve('routeRead')
    }, timeoutMs)
  })
  try {
    for (let attempt = 0; attempt < retries; attempt++) {
      if (cancelled()) throw new Error('expired')
      if (expired) break
      try { reason = await Promise.race<string>([vpnEvidence(ipv6), budget]) } catch { reason = 'routeRead' }
      if (cancelled()) throw new Error('expired')
      if (expired) break
      if (!reason) return
      if (attempt + 1 < retries) await new Promise<void>(resolve => { setTimeout(resolve, delayMs) })
    }
  } finally { clearTimeout(timer) }
  console.info('[FlowVpn] route evidence=' + reason)
  throw new Error(reason)
}

class PhysicalSample {
  net: number = 0
  link: string = ''
  dns: string[] = []
}

function linkKey(value: connection.LinkAddress): string {
  const ip = value.address.address
  const bits = ip.includes(':') ? 128 : 32
  if (!ip || ip.length > 80 || !Number.isSafeInteger(value.prefixLength) ||
    value.prefixLength < 0 || value.prefixLength > bits) throw new Error('networkRead')
  if (value.address.family !== undefined && value.address.family !== (bits === 128 ? 2 : 1)) {
    throw new Error('networkRead')
  }
  if (bits === 32) {
    const parts = ip.split('.')
    if (parts.length !== 4 || parts.some((s: string) => !/^\d{1,3}$/.test(s) || Number(s) > 255)) {
      throw new Error('networkRead')
    }
  } else if (!/^[a-f0-9:.]+(%[a-z0-9_.-]+)?$/i.test(ip)) throw new Error('networkRead')
  return ip + '/' + value.prefixLength
}

async function readPhysical(custom: string[], dual: boolean, old: number): Promise<PhysicalSample> {
  try {
    const all = await connection.getAllNets()
    if (!Array.isArray(all) || all.length > 128) throw new Error('networkRead')
    const seen = new Set<number>()
    for (const net of all) {
      if (!validNetId(net.netId) || seen.has(net.netId)) throw new Error('networkRead')
      seen.add(net.netId)
    }
    if (old && !seen.has(old)) throw new Error('physicalGone')
    const handle = await connection.getDefaultNet()
    if (!seen.has(handle.netId)) throw new Error('networkRead')
    const types = (await connection.getNetCapabilities(handle)).bearerTypes
    if (types.length !== 1 || !physical(types[0])) throw new Error('networkRead')
    const link = await connection.getConnectionProperties(handle)
    if (!link.interfaceName || link.interfaceName.length > 128 || !link.linkAddresses.length ||
      link.linkAddresses.length > 128 || !link.routes.length || link.routes.length > 512 ||
      !Number.isSafeInteger(link.mtu) || link.mtu < 0 || link.mtu > 65535) throw new Error('networkRead')
    if (link.isIPv4LinkValid === false && link.isIPv6LinkValid === false) throw new Error('network')
    if (!link.routes.some((r: connection.RouteInfo) => r.isExcludedRoute !== true &&
      (r.isDefaultRoute || r.destination.prefixLength === 0))) throw new Error('networkRead')
    const routes = link.routes.map((r: connection.RouteInfo) =>
      JSON.stringify([r.interface, linkKey(r.destination), r.hasGateway ? r.gateway.address : '',
        r.isDefaultRoute, r.isExcludedRoute === true])).sort()
    const addresses = link.linkAddresses.map((a: connection.LinkAddress) => linkKey(a)).sort()
    const result = new PhysicalSample()
    result.net = handle.netId
    result.link = JSON.stringify([types[0], link.interfaceName, link.mtu, link.isIPv4LinkValid, link.isIPv6LinkValid,
      addresses, routes])
    if (!custom.length && (!Array.isArray(link.dnses) || link.dnses.length > 64)) throw new Error('networkRead')
    const system = custom.length ? [] : link.dnses.map((d: connection.NetAddress) => d.address)
    result.dns = resolverSockets(system, custom, dual)
    return result
  } catch (error) {
    const reason = (error as Error)?.message
    if (reason === 'physicalGone' || reason === 'network' || reason === 'dns' || reason === 'dnsInput') {
      throw new Error(reason)
    }
    throw new Error('networkRead')
  }
}

// A callback invalidates pending reads. Only a fresh SDK snapshot can advance netGen.
// The first confirmed change seals this instance. It cannot publish an active state again.
export class NetworkPath {
  private base?: PhysicalSample
  private change: number = 0
  private checked: number = -1
  private netGen: number = 0
  private fatal: string = ''
  private closed: boolean = false
  private lost: boolean = false
  private inFlight: number = 0
  private current?: Promise<void>
  private cancel?: () => void
  private watcher?: connection.NetConnection
  private callbackTimer: number = -1
  private custom: string[] = []
  private dual: boolean = false

  constructor(previousGeneration: number = 0) { this.netGen = previousGeneration }

  generation(): number { return this.netGen }
  pending(): boolean { return this.closed || !!this.fatal || this.checked !== this.change }
  failure(): string { return this.fatal }
  addresses(): string[] {
    if (!this.base || this.pending()) throw new Error('networkRead')
    return this.base.dns.slice()
  }

  async begin(handle: number, custom: string[], dual: boolean): Promise<void> {
    if (!validNetId(handle)) throw new Error('networkRead')
    await this.beginCurrent(custom, dual)
    if (this.baseId() !== handle) this.fail('physicalSwitch', true)
  }

  async beginCurrent(custom: string[], dual: boolean): Promise<void> {
    if (this.closed || this.base) throw new Error('networkRead')
    this.custom = custom.slice()
    this.dual = dual
    await this.verify()
  }

  private baseId(): number { return this.base?.net ?? 0 }

  private fail(reason: string, changed: boolean): void {
    if (!this.fatal) {
      this.fatal = reason
      if (changed) this.netGen++
    }
    throw new Error(this.fatal)
  }

  private invalidate(lost: number, check: () => void): void {
    if (this.closed || this.fatal) return
    if (lost && (!this.base || this.base.net === lost)) this.lost = true
    this.change++
    this.cancel?.()
    // Coalesce a burst without moving the deadline forward on every callback.
    if (this.callbackTimer !== -1) return
    this.callbackTimer = setTimeout(() => {
      this.callbackTimer = -1
      if (!this.closed && this.pending()) check()
    }, 150)
  }

  async watch(check: () => void): Promise<void> {
    if (this.closed || this.watcher || this.current) throw new Error('networkRead')
    const listener = connection.createNetConnection()
    this.watcher = listener
    const changed = (): void => this.invalidate(0, check)
    try {
      await new Promise<void>((resolve, reject) => {
        let settled = false
        const finish = (ok: boolean): void => {
          if (settled) return
          settled = true
          clearTimeout(timer)
          this.cancel = undefined
          if (ok) resolve()
          else reject(new Error('networkRead'))
        }
        const timer = setTimeout(() => finish(false), 1800)
        this.cancel = () => finish(false)
        try {
          listener.register((error) => {
            if (this.closed) {
              try { listener.unregister(() => {}) } catch {}
            }
            finish(!this.closed && !error)
          })
        } catch { finish(false) }
      })
      if (this.closed) throw new Error('expired')
      listener.on('netAvailable', changed)
      listener.on('netLost', (handle: connection.NetHandle) => this.invalidate(handle.netId, check))
      listener.on('netUnavailable', changed)
      listener.on('netCapabilitiesChange', changed)
      listener.on('netConnectionPropertiesChange', changed)
    } catch {
      this.close()
      throw new Error('networkRead')
    }
  }

  close(): void {
    if (this.closed) return
    this.closed = true
    this.cancel?.()
    clearTimeout(this.callbackTimer)
    try { this.watcher?.unregister(() => {}) } catch {}
    this.watcher = undefined
    this.base = undefined
    this.custom = []
  }

  private sample(): Promise<PhysicalSample> {
    // SDK reads cannot be cancelled. Bound overlap when a late DNS lookup outlives its network.
    if (this.inFlight >= 3) return Promise.reject(new Error('networkRead'))
    this.inFlight++
    return new Promise<PhysicalSample>((resolve, reject) => {
      let done = false
      const finish = (value: PhysicalSample | undefined, code: string): void => {
        if (done) return
        done = true
        clearTimeout(timer)
        this.cancel = undefined
        if (value) resolve(value)
        else reject(new Error(code))
      }
      const timer = setTimeout(() => finish(undefined, 'networkRead'), 1800)
      this.cancel = () => finish(undefined, 'expired')
      readPhysical(this.custom, this.dual, this.baseId()).then((value: PhysicalSample) => {
        this.inFlight--
        finish(value, '')
      }).catch((error: Error) => {
        this.inFlight--
        finish(undefined, error.message)
      })
    })
  }

  private async refresh(): Promise<void> {
    let failures = 0
    for (let step = 0; step < 4; step++) {
      if (this.closed) throw new Error('expired')
      if (this.fatal) throw new Error(this.fatal)
      const version = this.change
      let next: PhysicalSample
      try {
        next = await this.sample()
      } catch (e) {
        if (this.closed) throw new Error('expired')
        if (!this.base && this.watcher) this.fail('networkRead', false)
        if (version !== this.change) continue
        const code = (e as Error).message
        if (code === 'physicalGone' || code === 'network') this.fail(code, !!this.base)
        if (code === 'dnsInput' || code === 'dns') {
          if (this.base) this.fail('resolverChanged', true)
          this.fail(code, false)
        }
        if (++failures > 1) this.fail('networkRead', false)
        await new Promise<void>((resolve) => { setTimeout(resolve, 250) })
        continue
      }
      if (this.closed) throw new Error('expired')
      if (!this.base && (this.lost || version !== this.change)) this.fail('networkRead', false)
      if (version !== this.change) continue
      const prior = this.base
      if (!prior) {
        this.netGen++
        this.base = next
      } else {
        if (prior.net !== next.net) this.fail('physicalSwitch', true)
        if (prior.link !== next.link) this.fail('network', true)
        if (prior.dns.join(',') !== next.dns.join(',')) this.fail('resolverChanged', true)
        // A lost handle can be reused with identical public properties. Continuity is unproven.
        if (this.lost) this.fail('networkRead', false)
      }
      this.checked = version
      return
    }
    this.fail('networkRead', false)
  }

  async verify(): Promise<void> {
    if (this.closed) throw new Error('expired')
    if (this.fatal) throw new Error(this.fatal)
    if (!this.current) this.current = this.refresh()
    const reading = this.current
    try { await reading } finally { if (this.current === reading) this.current = undefined }
    if (this.pending()) throw new Error(this.closed ? 'expired' : this.fatal || 'networkRead')
  }
}

// A single, explicitly confirmed profile restart. The physical baseline lives only in this
// foreground instance. In particular, a system VPN default does not identify the old bearer.
export class RestartPlan {
  private path: NetworkPath = new NetworkPath()
  private epoch: string
  private netGen: number
  private seq: number
  private op: string
  private id: string
  private revision: string
  private original: string
  private target: string
  private custom: string[]
  private dual: boolean
  private deadline: number = 0
  private timer: number = -1

  constructor(r: Receipt, p: Profile, library: Library) {
    this.epoch = r.epoch
    this.netGen = r.netGen
    this.op = r.op
    this.seq = r.seq
    this.id = p.id
    this.revision = p.info.revision
    this.original = library.selected
    this.target = this.signature(p, library)
    this.custom = r.dnsServers?.length && library.dnsServers?.length ? library.dnsServers.slice() : []
    this.dual = r.ipv6 || library.ipv6 === true
  }

  private signature(p: Profile, lib: Library): string {
    return JSON.stringify([p.source, p.payloadKey, p.mode, p.picks, p.routing, lib.ipv6 === true, lib.dnsServers ?? []])
  }

  matches(lib: Library, selected: boolean): boolean {
    const p = current(lib.profiles, this.id, this.revision)
    return !!p && p.source !== '示例' && lib.selected === (selected ? this.id : this.original) &&
      this.signature(p, lib) === this.target
  }

  active(r: Receipt, c: Intent): boolean {
    return !!this.epoch && !!this.op && Number.isSafeInteger(this.netGen) && this.netGen > 0 &&
      r.phase === 'active' && r.epoch === this.epoch && r.op === this.op && r.seq === this.seq &&
      r.netGen === this.netGen && c.epoch === r.epoch && c.op === r.op && c.seq === r.seq && c.action !== 'stop'
  }

  released(r: Receipt, c: Intent, token: string): boolean {
    return !!token && c.action === 'stop' && c.epoch === this.epoch && c.seq === this.seq + 1 && c.op === token &&
      r.epoch === this.epoch && r.op === token && r.seq === c.seq && r.phase === 'idle' && r.netGen === this.netGen &&
      r.resourcesClosed && r.serviceSettled && !r.state.running && !r.reason
  }

  async arm(): Promise<void> {
    this.deadline = Date.now() + 15000
    this.timer = setTimeout(() => this.close(), 15000)
    await this.path.watch(() => {
      if (this.path.generation() > 0) this.path.verify().catch(() => this.close())
    })
    await this.path.beginCurrent(this.custom, this.dual)
    await this.verify()
  }

  async verify(): Promise<void> {
    await this.path.verify()
    if (!this.ready()) throw new Error('networkRead')
  }

  ready(): boolean {
    return this.deadline > Date.now() && this.path.generation() === 1 && !this.path.pending()
  }

  close(): void {
    this.deadline = 0
    clearTimeout(this.timer)
    this.path.close()
    this.custom = []
    this.target = ''
  }
}
