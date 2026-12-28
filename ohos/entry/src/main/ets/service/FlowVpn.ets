import { UsageRecorder } from './UsageRecorder'
import { BusinessError } from '@kit.BasicServicesKit'
import { Want, wantAgent } from '@kit.AbilityKit'
import { connection, VpnExtensionAbility, vpnExtension } from '@kit.NetworkKit'
import { notificationManager } from '@kit.NotificationKit'
import { Monitor } from './Monitor'
import { cardCommand, updateCards } from '../widget/Cards'
import { core, id, profileRequest, reserveSession, resourceState, signalStop, stageTunnel } from '../platform/Core'
import { ChangeFeed } from '../platform/ChangeFeed'
import { Vault } from '../storage/Vault'
import { ReleaseStore } from '../storage/ReleaseStore'
import { checkedPhysical, checkedVpnDefaultRoute, NetworkPath } from '../runtime/NetworkFacts'
import { currentQuery, emptyReceipt, followsIntent, retiredReceipt, sameIntent, sameReceipt } from '../runtime/SessionGuard'
import { canApply, current, launchEpoch, Intent, Receipt, ResourceReceipt, resourcesReleased, SessionQuery, Summary, Scope, vpnFilter } from '../domain/State'
import { TunnelLink, tunnelLinks, TunnelRoute, tunnelRoutes } from '../domain/Network'

function vpnConfig(scope: Scope, ipv6: boolean): vpnExtension.VpnConfig {
  const links = tunnelLinks(ipv6)
  const config: vpnExtension.VpnConfig = {
    addresses: links.map((link: TunnelLink): connection.LinkAddress => {
      return { address: { address: link.address, family: link.family }, prefixLength: link.prefix }
    }),
    routes: tunnelRoutes(ipv6).map((route: TunnelRoute): connection.RouteInfo => {
      // HarmonyOS public VPN guidance says an empty interface lets the system
      // bind the route to the VPN vNIC. An empty gateway resolves to the vNIC
      // address. Hard-coding the implementation name (vpn-tun) can make the
      // supplier appear up while the system declines to install the route.
      return { interface: '', destination: { address: { address: route.destination, family: route.family }, prefixLength: route.prefix },
        gateway: { address: '', family: route.family },
        hasGateway: true, isDefaultRoute: route.prefix === 0 }
    }),
    dnsAddresses: links.map((link: TunnelLink) => link.dns),
    mtu: 1400, isIPv4Accepted: true, isIPv6Accepted: ipv6, isInternal: true, isBlocking: true
  }
  const filter = vpnFilter(scope)
  if (filter.trustedApplications) config.trustedApplications = filter.trustedApplications
  if (filter.blockedApplications) config.blockedApplications = filter.blockedApplications
  return config
}

async function notifyUser(at: number, verify: () => Promise<void>): Promise<boolean> {
  if (!await notificationManager.isNotificationEnabled()) return false
  const agent = await wantAgent.getWantAgent({
    wants: [{ bundleName: 'cn.seplanet.flclash', abilityName: 'EntryAbility' }],
    actionType: wantAgent.OperationType.START_ABILITY, requestCode: 7,
    wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
  })
  const confirmed = new Date(at)
  const stamp = (confirmed.getMonth() + 1) + '/' + confirmed.getDate() + ' ' +
    confirmed.getHours().toString().padStart(2, '0') + ':' + confirmed.getMinutes().toString().padStart(2, '0')
  await verify()
  await notificationManager.publish({
    id: 7, wantAgent: agent, isOngoing: true,
    content: { notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
      normal: { title: 'FlClash · 上次已连接', text: stamp + ' 确认 · 轻触查看当前状态' } }
  })
  return true
}

export default class FlowVpn extends VpnExtensionAbility {
  private vault: Vault = new Vault()
  private vpn?: vpnExtension.VpnConnection
  private usageRecorder: UsageRecorder = new UsageRecorder()
  private monitor: Monitor = new Monitor()
  private r: Receipt = new Receipt()
  private executing: Intent = new Intent()
  private version: number = 0
  private cardOp: string = ''
  private noticeCleared: boolean = false
  private closed: boolean = false
  private started: boolean = false
  private created: boolean = false
  private ownershipConflict: boolean = false
  private createUncertain: boolean = false
  private borrowed: boolean = false
  private copied: boolean = false
  private net: number = -1
  private resolvers: string[] = []
  private sourceKey?: string
  private checking?: Promise<void>
  private path: NetworkPath = new NetworkPath()
  private begin: number = 0
  private timer: number = -1
  private lastCheck: number = 0
  private task: Promise<void> = Promise.resolve()
  private feed: ChangeFeed = new ChangeFeed()
  private detailFeed: ChangeFeed = new ChangeFeed()
  private queryFeed: ChangeFeed = new ChangeFeed()
  private safetyTimer: number = -1
  private destroyed: boolean = false
  private entered: boolean = false
  private drain?: Promise<boolean>
  private detach?: Promise<boolean>
  private cleanup?: Promise<void>
  private closing?: Promise<void>
  private checkpoint?: Receipt

  onCreate(want: Want): void {
    if (this.entered || this.closed) return
    this.entered = true
    const supplied = String(want.parameters?.['epoch'] || '')
    console.info('[FlowVpn] onCreate epoch=' + (supplied ? 'present' : 'missing'))
    this.task = this.run(supplied).catch(async (e: Error) => {
      this.logStartupFailure(e.message)
      await this.end(e.message || 'dialog')
    }).catch(() => {})
  }

  onDestroy(): void {
    this.destroyed = true
    this.interrupt()
    this.task.then(() => this.end('revoked')).catch(() => {})
  }

  private watchCommand(): void {
    this.feed.start(this.vault.dir, 'command', () => this.readStop())
    this.detailFeed.start(this.vault.dir, 'watch', async () => {
      if (!this.closed) await this.monitor.revokeIfNeeded(this.vault, this.r)
    })
    this.queryFeed.start(this.vault.dir, 'v2-query', async () => { this.lastCheck = 0 })
    this.safetyTimer = setInterval(() => this.feed.wake(), 1500)
  }

  private async readStop(): Promise<void> {
    const c = await this.vault.command()
    if (this.closed || c.action !== 'stop' || !followsIntent(this.executing, c)) return
    this.interrupt()
    this.task.then(() => this.end('')).catch(() => {})
  }

  private async drainCore(epoch: string): Promise<boolean> {
    let state = signalStop(epoch)
    while (state === 0) {
      await new Promise<void>(resolve => { setTimeout(resolve, 100) })
      state = resourceState(epoch)
    }
    return state === 1
  }

  private async destroyTunnel(): Promise<boolean> {
    const vpn = this.vpn
    if (!vpn) return false
    await vpn.destroy()
    return true
  }

  private async withdrawNotice(): Promise<void> {
    if (this.noticeCleared) return
    this.noticeCleared = true
    try { await notificationManager.cancel(7) } catch { this.noticeCleared = false }
  }

  private interrupt(): void {
    this.closed = true
    if (this.started && !this.drain) this.drain = this.drainCore(this.r.epoch).catch(() => false)
    if (this.created && !this.detach) this.detach = this.destroyTunnel().catch(() => false)
    this.path.close()
    if (this.r.phase === 'active') this.r.phase = 'stopping'
    clearTimeout(this.timer)
    clearInterval(this.safetyTimer)
    this.feed.stop()
    this.detailFeed.stop()
    this.queryFeed.stop()
    if (this.r.epoch && !this.ownershipConflict && !this.closing) this.closing = this.publishClosing().catch(() => {})
  }

  private async publishClosing(): Promise<void> {
    const c = await this.vault.command()
    if (!sameIntent(this.executing, c) && !followsIntent(this.executing, c)) return
    const closing = new Receipt()
    closing.epoch = c.epoch
    closing.seq = c.seq
    closing.op = c.op
    closing.at = Date.now()
    closing.phase = c.action === 'stop' ? 'stopping' : 'unknown'
    closing.reason = this.destroyed && c.action !== 'stop' ? 'revoked' : 'stop'
    closing.stage = '回收网卡与内核'
    closing.netGen = this.r.netGen
    closing.receiptVersion = ++this.version
    const current = async (): Promise<boolean> => sameIntent(c, await this.vault.command())
    const withdrawal = this.withdrawNotice()
    try {
      await this.vault.save('receipt', closing, current)
      const observed = cardCommand(this.vault.dir)
      if (observed && await current()) updateCards(this.vault.dir, closing.phase, closing.at, observed)
    } finally { await withdrawal }
  }

  private async stillValid(): Promise<void> {
    if (this.closed) throw new Error('expired')
    if (this.path.generation() > 0 && this.path.pending()) await this.checkNetwork()
    const c = await this.vault.command()
    if (this.closed || !sameIntent(c, this.executing) || !canApply(c, this.r)) throw new Error('expired')
  }

  private async canSample(): Promise<boolean> {
    const c = await this.vault.command()
    if (this.closed || c.action === 'stop') throw new Error('expired')
    if (sameIntent(c, this.executing)) return true
    if (followsIntent(this.executing, c)) return false
    throw new Error('expired')
  }

  private async report(phase: string, reason: string = ''): Promise<void> {
    if (phase === 'active' && this.path.pending()) await this.checkNetwork()
    const c = await this.vault.command()
    if (!sameIntent(c, this.executing)) return
    if (this.closed || !canApply(c, this.r)) throw new Error('expired')
    await this.writeReceipt(phase, reason)
  }

  private async writeReceipt(phase: string, reason: string, retry: boolean = true): Promise<void> {
    const previous = this.r.phase
    const changed = previous !== phase
    if (changed) this.r.elapsed = Math.max(0, Date.now() - this.begin)
    this.r.phase = phase
    this.r.reason = reason
    this.r.at = Date.now()
    this.r.receiptVersion = ++this.version
    let superseded = false
    const current = async (): Promise<boolean> => {
      const c = await this.vault.command()
      if (this.closed && (phase === 'active' || phase === 'starting')) return false
      if (phase === 'active' && this.path.pending()) {
        superseded = true
        this.lastCheck = 0
        return false
      }
      return sameIntent(c, this.executing)
    }
    try { await this.vault.save('receipt', this.r, current) } catch (e) {
      if (superseded && !this.closed && !this.path.failure()) {
        if (!retry) throw new Error('networkRead')
        this.r.phase = previous
        await this.stillValid()
        await this.writeReceipt(phase, reason, false)
        return
      }
      throw new Error((e as Error).message || 'store')
    }
    if (changed || this.cardOp !== this.r.op) {
      const observed = cardCommand(this.vault.dir)
      if (observed && await current()) {
        this.cardOp = this.r.op
        updateCards(this.vault.dir, phase, this.r.at, observed)
      }
    }
  }

  // Do not infer an epoch from an anonymous Want. Publish a fresh challenge
  // and wait for the foreground owner to explicitly return it via the Vault.
  private logStartupFailure(code: string): void {
    const known = ['revision', 'expired', 'store', 'key', 'networkRead', 'physicalGone', 'physicalSwitch',
      'resolverChanged', 'sessionEvidence', 'guard', 'dns', 'dnsInput', 'dnsCheck', 'config.apply', 'timeout',
      'createDenied', 'conflict', 'ipv6', 'tun', 'descriptor', 'tun.start', 'vpnRoute', 'nodeDnsPolicy',
      'transportTrust', 'endpointDenied', 'reply', 'proxy.select', 'config.patch', 'stop']
    console.error('[FlowVpn] startup failed, stage=' + this.r.stage + ', reason=' +
      (known.includes(code) ? code : 'other') + ', platformCode=' + (this.r.platformCode ?? 0))
  }

  private async challenge(c: Intent, previous: Receipt, releases: ReleaseStore): Promise<void> {
    if (!launchEpoch(c, previous, c.epoch, Date.now()) ||
      (!emptyReceipt(previous) && (!previous.epoch || !retiredReceipt(previous, await releases.read(previous.epoch))))) return
    const mark = await releases.admission()
    if (!mark || mark.claimed || !sameIntent(c, mark.start) || await releases.read(c.epoch)) return
    const q = new SessionQuery()
    q.epoch = c.epoch
    q.op = c.op
    q.seq = c.seq
    q.issuedAt = Date.now()
    q.queryId = id()
    await this.vault.save('launch-challenge', q, async () => sameIntent(c, await this.vault.command()) &&
      sameReceipt(previous, await this.vault.receipt()) && !this.closed)
    if (this.closed) return
    console.info('[FlowVpn] awaiting first authorization response')
    this.feed.start(this.vault.dir, 'launch-answer', async () => {
      if (this.closed || !currentQuery(q, c, Date.now()) || !sameIntent(c, await this.vault.command())) {
        this.feed.stop()
        clearInterval(this.safetyTimer)
        return
      }
      const answer = await this.vault.read<SessionQuery>('launch-answer', new SessionQuery())
      if (this.closed || JSON.stringify(answer) !== JSON.stringify(q)) return
      this.feed.stop()
      clearInterval(this.safetyTimer)
      this.task = this.run(answer.epoch, q).catch(async (e: Error) => {
        this.logStartupFailure(e.message)
        await this.end(e.message || 'dialog')
      }).catch(() => {})
    })
    this.safetyTimer = setInterval(() => this.feed.wake(), 500)
  }

  private async run(supplied: string, challenge?: SessionQuery): Promise<void> {
    if (!challenge) {
      console.info('[FlowVpn] unlock begin')
      await this.vault.unlock(this.context.filesDir, false, true)
      console.info('[FlowVpn] unlock ok')
    }
    // The answer file watcher can fire before its writer releases the lock.
    // Retry lock acquisition only, never a claim or a partial publication.
    let entered = false
    const admit = async (): Promise<void> => this.vault.withStoreLock<void>('extension', async lease => {
      entered = true
      const c = await this.vault.command()
      const previous = await this.vault.receipt()
      const epoch = launchEpoch(c, previous, supplied, Date.now())
      console.info('[FlowVpn] admission command=' + c.action + ' epoch=' + (c.epoch ? 'present' : 'missing') +
        ' supplied=' + (supplied ? 'present' : 'missing') + ' launch=' + (epoch ? 'present' : 'missing'))
      const releases = new ReleaseStore(this.vault)
      if (!this.closed && !supplied && !challenge) {
        await this.challenge(c, previous, releases)
        return
      }
      if (challenge && (!currentQuery(challenge, c, Date.now()) ||
        JSON.stringify(challenge) !== JSON.stringify(await this.vault.read<SessionQuery>('launch-challenge', new SessionQuery())) ||
        JSON.stringify(challenge) !== JSON.stringify(await this.vault.read<SessionQuery>('launch-answer', new SessionQuery())))) return
      if (this.closed || !epoch || (!previous.epoch && !emptyReceipt(previous))) {
        console.error('[FlowVpn] admission rejected')
        return
      }
      if (previous.epoch) {
        const last = await releases.read(previous.epoch)
        if (this.closed || !retiredReceipt(previous, last)) {
          console.error('[FlowVpn] previous receipt not retired')
          return
        }
      }
      // Consume before the first receipt. Losing that receipt must never re-arm this Want.
      const currentStart = async (): Promise<boolean> => !await releases.read(epoch) &&
        sameIntent(c, await this.vault.command()) && sameReceipt(previous, await this.vault.receipt()) &&
        !this.closed && !!launchEpoch(c, previous, supplied, Date.now())
      if (!await releases.claim(c, lease, currentStart) || this.closed) {
        console.error('[FlowVpn] admission claim rejected')
        return
      }
      this.executing = c
      this.begin = c.at
      this.r.stage = '读取配置'
      this.r.epoch = epoch
      this.r.op = c.op
      this.r.seq = c.seq
      this.watchCommand()
      await this.report('starting')
      console.info('[FlowVpn] starting receipt written')
    })
    for (let retry = 0; !this.closed; retry++) {
      try {
        await admit()
        break
      } catch (e) {
        if (!challenge || entered || retry >= 4) throw e instanceof Error ? e : new Error('store')
        await new Promise<void>(resolve => setTimeout(resolve, 25 * (1 << retry)))
      }
    }
    if (!this.r.epoch) return
    const c = this.executing
    const epoch = c.epoch
    await this.stillValid()
    const library = await this.vault.library()
    const ipv6 = library.ipv6 === true
    const custom = library.dnsServers ?? []
    const p = current(library.profiles, c.id, c.revision)
    if (!p || p.source === '示例' || (library.selected && library.selected !== c.id)) throw new Error('revision')
    const verifySource = async (): Promise<void> => {
      const latest = await this.vault.library()
      const same = current(latest.profiles, c.id, c.revision)
      if (!same || same.source !== p.source || same.payloadKey !== p.payloadKey || latest.selected !== library.selected ||
        (latest.ipv6 === true) !== ipv6 || JSON.stringify(latest.dnsServers ?? []) !== JSON.stringify(custom) ||
        same.mode !== p.mode || JSON.stringify(same.picks) !== JSON.stringify(p.picks) ||
        JSON.stringify(same.routing) !== JSON.stringify(p.routing)) throw new Error('revision')
    }
    const body = await this.vault.payload(p)
    this.r.stage = '物理网络'
    const physical = await checkedPhysical()
    this.net = physical.netId
    await this.path.begin(this.net, custom, ipv6)
    try { await this.path.watch(() => this.recheckPath()) } catch { throw new Error('networkRead') }
    await this.checkNetwork()
    const dns = this.path.addresses()
    this.resolvers = dns.slice()
    this.sourceKey = p.payloadKey
    this.r.stage = '网络保护'
    await this.stillValid()
    this.ownershipConflict = true
    if (!reserveSession(epoch)) throw new Error('sessionEvidence')
    this.ownershipConflict = false
    this.started = true
    const vpn = vpnExtension.createVpnConnection(this.context)
    this.vpn = vpn
    try {
      await vpn.protectProcessNet()
    } catch { throw new Error('guard') }
    await this.stillValid()
    const request = profileRequest(body.text, p.routing)
    const config = vpnConfig(p.routing.scope, ipv6)
    request.op = 'open'
    request.epoch = epoch
    request.home = this.context.cacheDir + '/runtime'
    request.revision = c.revision
    request.picks = p.picks
    request.mode = p.mode
    request.protected = true
    request.dns = dns
    request.ipv6 = ipv6
    request.customDns = custom.length > 0
    this.r.stage = request.customDns ? '加载内核并验证 DNS' : '加载内核'
    if (request.customDns) {
      await this.report('starting')
      await this.stillValid()
    }
    await this.stillValid()
    this.r.state = await core<Summary>(request)
    await this.stillValid()
    this.r.stage = '创建网卡'
    // An in-flight open must not attach after its source or structural plan was replaced.
    await verifySource()
    await this.checkNetwork()
    await checkedPhysical(this.net)
    await this.stillValid()
    let fd = -1
    try {
      fd = await vpn.create(config)
      this.created = true
    } catch (err) {
      const code = (err as BusinessError).code
      if (Number.isSafeInteger(code)) this.r.platformCode = code
      this.createUncertain = ![401, 2200001, 2203001, 2203002].includes(code)
      throw new Error(code === 2203001 ? 'createDenied' : code === 2203002 ? 'conflict' : ipv6 ? 'ipv6' : 'tun')
    }
    await this.stillValid()
    this.r.stage = '挂接网卡'
    try {
      this.borrowed = true
      this.copied = stageTunnel(epoch, fd)
      if (!this.copied) throw new Error('descriptor')
      this.r.state = await core<Summary>({ op: 'attach', epoch: epoch })
    } catch (err) {
      if (ipv6 && (err as Error).message === 'tun.start') throw new Error('ipv6')
      throw new Error((err as Error).message || 'tun')
    }
    if (!this.r.state.running || this.r.state.faults > 0) throw new Error('tun')
    await this.stillValid()
    this.r.stage = '验证系统路由'
    await checkedVpnDefaultRoute(10, 200, ipv6, 3500, () => this.closed)
    await verifySource()
    await this.checkNetwork()
    await this.stillValid()
    this.r.ipv6 = ipv6
    this.r.dnsServers = custom.slice()
    this.r.since = Date.now()
    this.r.stage = '网卡已挂接'
    this.r.id = c.id
    this.r.revision = c.revision
    await this.report('active')
    if (await this.canSample()) {
      try {
        if (await notifyUser(this.r.at, () => this.stillValid())) this.noticeCleared = false
      } catch {}
    }
    this.schedule()
  }

  private schedule(): void {
    if (this.closed) return
    this.timer = setTimeout(() => {
      this.task = this.tick().catch(async (e: Error) => { await this.end(e.message || 'expired') }).catch(() => {})
    }, 900)
  }

  private async tick(): Promise<void> {
    const c = await this.vault.command()
    if (this.closed || c.epoch !== this.r.epoch) throw new Error('expired')
    if (!sameIntent(c, this.executing) && !followsIntent(this.executing, c)) {
      this.schedule()
      return
    }
    if (c.action === 'stop') {
      await this.end('')
      return
    }
    const now = Date.now()
    if (c.op !== this.r.op) {
      await this.checkNetwork()
      this.executing = c
      this.r.seq = c.seq
      this.r.op = c.op
      await this.apply(c)
    } else if (this.path.pending() || now < this.lastCheck || now - this.lastCheck >= 4000) {
      this.lastCheck = now
      await this.checkNetwork()
      this.r.queryId = ''
      try {
        const query = await this.vault.read<SessionQuery>('v2-query', new SessionQuery())
        if (currentQuery(query, c, Date.now()) && query.lastReceiptVersion <= this.r.receiptVersion) {
          this.r.queryId = query.queryId
        }
      } catch {}
      if (!await this.canSample()) {
        this.schedule()
        return
      }
      this.r.state = await core<Summary>({ op: 'status', epoch: c.epoch })
      if (!this.r.state.running || this.r.state.faults > 0) throw new Error('tun')
      await this.report('active', this.r.reason)
    }
    if (!this.closed && !this.path.pending()) {
      this.usageRecorder.tick(this.vault, c.epoch, () => !this.closed && this.r.epoch === c.epoch)
    }
    if (!this.closed && !this.path.pending()) { try { await this.monitor.tick(this.vault, this.r) } catch {} }
    this.schedule()
  }

  private recheckPath(): void {
    if (this.closed) return
    this.checkNetwork().catch((e: Error) => {
      if (this.closed) return
      this.interrupt()
      this.task.then(() => this.end(e.message || 'networkRead')).catch(() => {})
    })
  }

  private async checkNetwork(): Promise<void> {
    // Callback and heartbeat may arrive in the same turn. Only one of them
    // owns the rebuild; neither can publish active until it completes.
    if (!this.checking) this.checking = this.verifyOrHandover()
    const work = this.checking
    try { await work } finally { if (this.checking === work) this.checking = undefined }
  }

  private async verifyOrHandover(): Promise<void> {
    const previous = this.path
    const generation = previous.generation()
    let cause = ''
    try { await previous.verify(); return } catch (error) {
      cause = (error as Error).message
    } finally { this.r.netGen = previous.generation() }
    if (this.closed || this.r.phase !== 'active' || !this.created || !this.copied ||
      cause !== 'physicalGone' ||
      !sameIntent(this.executing, await this.vault.command())) throw new Error(cause)
    // Never use a physical default as proof of ownership of the VPN.
    try { await checkedVpnDefaultRoute(1, 0, this.r.ipv6, 1200, () => this.closed) }
    catch { throw new Error(cause) }
    previous.close()
    this.r.stage = '等待物理网络恢复'
    this.r.netGen = generation + 1
    this.r.tested = ''
    this.r.measured = 0
    this.r.delay = -1
    const started = Date.now()
    let heartbeat = 0
    for (let i = 0; i < 30 && Date.now() >= started && Date.now() - started < 30000; i++) {
      if (this.closed || !sameIntent(this.executing, await this.vault.command())) throw new Error('expired')
      if (Date.now() - heartbeat >= 4000) {
        await this.writeReceipt('starting', 'handover')
        heartbeat = Date.now()
      }
      const next = new NetworkPath(generation)
      this.path = next
      try {
        await next.beginCurrent(this.r.dnsServers, this.r.ipv6)
        await next.watch(() => this.recheckPath())
        await new Promise<void>(resolve => setTimeout(resolve, 350))
        await next.verify()
      } catch {
        next.close()
        if (this.closed) throw new Error('expired')
        await new Promise<void>(resolve => setTimeout(resolve, 1000))
        continue
      }
      // DNS permissions are fixed when the engine opens. A changed policy
      // must go through full release + admission, never a live substitution.
      if (next.addresses().join(',') !== this.resolvers.join(',')) throw new Error('resolverChanged')
      const library = await this.vault.library()
      const saved = current(library.profiles, this.r.id, this.r.revision)
      if (!saved || saved.payloadKey !== this.sourceKey || (library.selected && library.selected !== saved.id) ||
        (library.ipv6 === true) !== this.r.ipv6 ||
        JSON.stringify(library.dnsServers ?? []) !== JSON.stringify(this.r.dnsServers)) throw new Error('revision')
      await checkedVpnDefaultRoute(2, 150, this.r.ipv6, 1700, () => this.closed)
      if (this.closed || !sameIntent(this.executing, await this.vault.command())) throw new Error('expired')
      this.r.state = await core<Summary>({ op: 'handover', epoch: this.r.epoch })
      if (!this.r.state.running || this.r.state.faults) throw new Error('tun')
      await next.verify()
      if (this.closed || next.pending()) throw new Error('expired')
      this.r.netGen = next.generation()
      this.r.stage = '网络已恢复'
      await this.writeReceipt('active', '', false)
      return
    }
    throw new Error(cause)
  }

  private async apply(c: Intent): Promise<void> {
    if (c.id !== this.r.id || c.revision !== this.r.revision) throw new Error('expired')
    await this.stillValid()
    let issue = ''
    try {
      // A future or expired command has no reliable lifetime. Discard the
      // mutation and read back actual engine state without replaying it.
      const age = Date.now() - c.at
      if (!Number.isSafeInteger(c.at) || c.at <= 0 || age < 0 || age > 15000) throw new Error('expired')
      if (c.action === 'delay') {
        this.r.tested = c.node
        this.r.delay = -2
        this.r.measured = Date.now()
        this.r.delay = await core<number>({ op: 'delay', epoch: c.epoch, node: c.node })
      } else if (c.action === 'mode' || c.action === 'pick') {
        await core<Summary>({ op: c.action, epoch: c.epoch, mode: c.mode, group: c.group, node: c.node })
      }
    } catch (e) { issue = (e as Error).message }
    await this.stillValid()
    this.r.state = await core<Summary>({ op: 'status', epoch: c.epoch })
    if (!this.r.state.running || this.r.state.faults > 0) throw new Error('tun')
    await this.report('active', issue)
  }

  private canFinish(c: Intent): boolean {
    if (!this.closed || this.started || this.created || !c.op || c.epoch !== this.r.epoch) return false
    return sameIntent(this.executing, c) ||
      (followsIntent(this.executing, c) && (c.action === 'stop' || this.r.phase === 'stopping'))
  }

  private end(reason: string): Promise<void> {
    // A failed attempt to sample the replacement bearer must not erase
    // the proven physical loss that opened the handover window.
    if (this.path.failure() && !this.destroyed && reason !== 'stop' && reason !== 'physicalGone') {
      reason = this.path.failure()
    }
    this.interrupt()
    if (!this.r.epoch) return Promise.resolve()
    if (!this.cleanup) this.cleanup = this.finish(reason)
    return this.cleanup
  }

  private async finish(reason: string): Promise<void> {
    if (!this.r.epoch) return
    if (this.ownershipConflict) {
      const latest = await this.vault.command()
      if (!this.canFinish(latest)) return
      const unknown = new ResourceReceipt()
      unknown.engine = 'unknown'
      this.r.resources = unknown
      this.r.stage = '核实内核归属'
      this.executing = latest
      this.r.seq = latest.seq
      this.r.op = latest.op
      await this.writeReceipt('unknown', 'sessionEvidence')
      return
    }
    if (['vpnRoute', 'routeRead', 'routeOwner', 'routeFamily', 'routeDefault', 'createDenied', 'guard', 'tun',
      'panic', 'worker', 'ipv6', 'dnsCheck', 'network', 'physicalGone', 'physicalSwitch', 'resolverChanged', 'networkRead', 'revoked'].includes(reason)) {
      this.r.primaryCause = reason
    }
    const coreReleased = this.drain ? await this.drain : !this.started
    const tunnelReleased = this.detach ? await this.detach : !this.created
    const resources = new ResourceReceipt()
    if (this.borrowed) resources.original = 'returned'
    if (this.copied) resources.copy = coreReleased ? 'released' : 'unknown'
    if (this.created) resources.connection = tunnelReleased ? 'released' : 'unknown'
    if (this.createUncertain) resources.connection = 'unknown'
    if (this.started) resources.engine = coreReleased ? 'drained' : 'unknown'
    this.r.resources = resources
    this.started = false
    this.created = false
    this.r.resourcesClosed = resourcesReleased(resources)
    if (!this.r.resourcesClosed) reason = 'stop'
    if (this.closing) await this.closing
    let c = await this.vault.command()
    if (!this.canFinish(c)) return
    await this.withdrawNotice()
    try { await this.vault.clearMonitor(this.r.epoch) } catch {}
    c = await this.vault.command()
    if (!this.canFinish(c)) return
    this.executing = c
    this.r.seq = c.seq
    this.r.op = c.op
    // The OS may terminate this process inside stopVpnExtensionAbility.
    // Persist only the verified drain; the foreground must prove service exit.
    // The user may have stopped while the old network read was rejecting.
    // The matching stop supersedes that error only after verified release.
    if (c.action === 'stop' && this.r.resourcesClosed && reason !== 'stop') {
      reason = ''
      this.r.primaryCause = ''
    }
    const stopped = c.action === 'stop' && !reason && !this.r.primaryCause
    const interrupted = c.action !== 'stop' && reason === this.r.primaryCause &&
      (['physicalGone', 'physicalSwitch', 'resolverChanged', 'networkRead', 'network', 'revoked'].includes(reason) ||
        (this.r.since > 0 && ['tun', 'worker', 'panic'].includes(reason)))
    if (!this.destroyed && (stopped || interrupted) &&
      this.r.resourcesClosed && resources.original === 'returned' && resources.copy === 'released' &&
      resources.engine === 'drained' && resources.connection === 'released') {
      const checkpoint = new Receipt()
      checkpoint.epoch = c.epoch
      checkpoint.seq = c.seq
      checkpoint.op = c.op
      checkpoint.at = Date.now()
      checkpoint.phase = 'stopping'
      checkpoint.reason = 'drained'
      checkpoint.primaryCause = interrupted ? reason : ''
      checkpoint.netGen = this.r.netGen
      checkpoint.since = this.r.since
      checkpoint.resources = resources
      checkpoint.resourcesClosed = true
      checkpoint.receiptVersion = ++this.version
      checkpoint.stage = '网卡与内核已释放，等待扩展退出'
      try {
        await this.vault.save('receipt', checkpoint, async () => sameIntent(c, await this.vault.command()))
        this.checkpoint = checkpoint
        console.info('[FlowVpn] drain checkpoint persisted')
      } catch { console.error('[FlowVpn] drain checkpoint unavailable') }
    }
    if (!this.destroyed) {
      try {
        await vpnExtension.stopVpnExtensionAbility({ bundleName: 'cn.seplanet.flclash', abilityName: 'FlowVpn' })
        this.r.serviceSettled = true
      } catch { reason = 'stop' }
    } else {
      this.r.serviceSettled = true
    }
    await this.publishTerminal(reason)
  }

  private async publishTerminal(reason: string): Promise<void> {
    // Stop the tunnel first. Serialize only the final receipt with command admission.
    for (let retry = 0; retry < 7; retry++) {
      let entered = false
      try {
        await this.vault.withStoreLock<void>('session', async () => {
          entered = true
          await this.commitTerminal(reason)
        })
        return
      } catch {
        if (entered || retry === 6) throw new Error('store')
        await new Promise<void>(resolve => { setTimeout(resolve, 10 * (1 << retry)) })
      }
    }
  }

  private async commitTerminal(reason: string): Promise<void> {
    const c = await this.vault.command()
    if (!this.canFinish(c)) return
    if (this.checkpoint && !sameReceipt(this.checkpoint, await this.vault.receipt())) return
    if (c.action === 'stop' && reason !== 'stop') reason = ''
    if (this.destroyed && (!reason || reason === 'expired') && c.action !== 'stop') reason = 'revoked'
    if (reason === 'stop') this.r.stage = '回收网卡与内核'
    else if (!reason) this.r.stage = '已释放'
    else if (reason === 'physicalGone') this.r.stage = '原物理网络已断开'
    else if (reason === 'physicalSwitch') this.r.stage = '默认网络已切换'
    else if (reason === 'resolverChanged') this.r.stage = '系统 DNS 已变化'
    else if (reason === 'networkRead') this.r.stage = '物理网络核对失败'
    this.r.ipv6 = false
    this.r.dnsServers = []
    this.r.id = ''
    this.r.revision = ''
    this.r.tested = ''
    this.r.measured = 0
    this.r.delay = -1
    this.r.state = new Summary()
    this.r.op = c.op
    this.executing = c
    this.r.seq = c.seq
    await this.writeReceipt(reason === 'stop' ? 'unknown' : reason ? 'failed' : 'idle', reason)
  }
}
