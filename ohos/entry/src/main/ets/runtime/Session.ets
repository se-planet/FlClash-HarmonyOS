import { appManager, Want } from '@kit.AbilityKit'
import { vpnExtension } from '@kit.NetworkKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { Intent, Profile, Receipt, SessionQuery, phase, launchEpoch } from '../domain/State'
import { id, resourceState } from '../platform/Core'
import { Vault } from '../storage/Vault'
import { ReleaseRecord, ReleaseStore } from '../storage/ReleaseStore'
import { NetworkFacts } from './NetworkFacts'
import { authorizationHint, canReplace, currentQuery, definitiveRejection, followsIntent, emptyReceipt, released, retiredReceipt, sameIntent, sameReceipt, terminalBasis } from './SessionGuard'

class SessionBaseline {
  readonly dir: string
  readonly command: Intent
  readonly receipt: Receipt

  constructor(dir: string, command: Intent, receipt: Receipt) {
    this.dir = dir
    this.command = command
    this.receipt = receipt
  }

  conflicts(c: Intent, r: Receipt, stop: boolean = false): boolean {
    if (c.epoch !== this.command.epoch || c.seq < this.command.seq ||
      (c.seq === this.command.seq && !sameIntent(c, this.command))) return true
    if (stop || this.receipt.epoch !== c.epoch) return false
    return r.epoch !== c.epoch || r.receiptVersion < this.receipt.receiptVersion ||
      (r.receiptVersion === this.receipt.receiptVersion && !sameReceipt(r, this.receipt))
  }

  supersededBy(proof: ReleaseRecord | null): boolean {
    if (!proof || proof.originEpoch !== this.command.epoch || proof.cutoffSeq < this.command.seq) return false
    const version = this.receipt.epoch === this.command.epoch ? this.receipt.receiptVersion : 0
    if (proof.lastReceiptVersion === version && proof.cutoffSeq === this.command.seq) {
      return released(this.command, this.receipt, proof)
    }
    if (proof.basis === 'noResource') return version === 0 && proof.cutoffSeq > this.command.seq
    return proof.basis === 'terminal' && proof.lastReceiptVersion > version
  }
}

class Authority {
  baseline?: SessionBaseline
  observer?: vpnExtension.VpnObserver
  listener?: (allowed: boolean) => void
  attempt: string = ''
  dispatching: string = ''
  dispatched?: Intent
  answeredEpoch: string = ''
  knownEpoch: string = ''
  cancelled: string = ''
  writeFailed: string = ''
  stopping: string = ''
  closedEpoch: string = ''
  confirmedEpoch: string = ''
  orphanStopEpoch: string = ''
  retryOrphanAt: number = 0
  cleanupEpoch: string = ''
  retryCleanupAt: number = 0
  query?: SessionQuery
  writes: Promise<void> = Promise.resolve()
  generation: number = 0
}

class SessionCheck {
  reason: string = 'sessionEvidence'
}

export class PlatformFacts extends NetworkFacts {
  vpnAdvertised: boolean = false
  networkAdvertised: boolean = false
  runtimeAdvertised: boolean = false
  processList: boolean = false
  processNames: boolean = false
  callerRecognized: boolean = false
  bundleFields: boolean = false
  extensionVisible: boolean = false
  ownExtensionOnly: boolean = false

  blocker(start: boolean = false): string {
    if (!this.vpnAdvertised) return 'sessionUnavailable'
    if (this.vpnVisible) return 'sessionOwner'
    if (!this.networkAdvertised || !this.runtimeAdvertised || !this.networkList ||
      (this.networkAvailable && !this.bearerFields) || (start && (!this.networkAvailable || !this.defaultListed)) ||
      !this.processList || !this.processNames || !this.callerRecognized) return 'sessionCheck'
    return this.extensionVisible ? 'sessionEvidence' : ''
  }

  static async read(start: boolean = false): Promise<PlatformFacts> {
    const facts = new PlatformFacts()
    try {
      facts.vpnAdvertised = canIUse('SystemCapability.Communication.NetManager.Vpn')
      facts.networkAdvertised = canIUse('SystemCapability.Communication.NetManager.Core')
      facts.runtimeAdvertised = canIUse('SystemCapability.Ability.AbilityRuntime.Core')
    } catch { return facts }
    if (facts.networkAdvertised) await facts.inspect(start)
    if (!facts.runtimeAdvertised) return facts
    try {
      const rows = await appManager.getRunningProcessInformation()
      facts.processList = Array.isArray(rows)
      facts.processNames = rows.length > 0 &&
        rows.every((p: appManager.ProcessInformation) => typeof p.processName === 'string' && !!p.processName)
      facts.callerRecognized = rows.some((p: appManager.ProcessInformation) => p.processName === 'cn.seplanet.flclash')
      facts.bundleFields = rows.length > 0 &&
        rows.every((p: appManager.ProcessInformation) => Array.isArray(p.bundleNames) && p.bundleNames.length > 0)
      const extensions = rows.filter((p: appManager.ProcessInformation) => p.processName.endsWith(':vpn'))
      facts.extensionVisible = extensions.length > 0
      facts.ownExtensionOnly = extensions.length === 1 && facts.bundleFields &&
        extensions[0].processName === 'cn.seplanet.flclash:vpn' &&
        extensions[0].bundleNames.length === 1 && extensions[0].bundleNames[0] === 'cn.seplanet.flclash'
    } catch {}
    return facts
  }
}

export class Session {
  command: Intent = new Intent()
  receipt: Receipt = new Receipt()
  private static owner: Authority = new Authority()
  private vault: Vault
  private releases: ReleaseStore
  private view: string = 'unknown'
  private detail: string = ''

  get reason(): string { return this.detail }
  private reading: number = 0
  private cancelledAdmission?: Intent
  private pendingClosing?: SessionBaseline

  constructor(v: Vault) {
    this.vault = v
    this.releases = new ReleaseStore(v)
  }

  private baseline(): SessionBaseline | undefined {
    const prior = Session.owner.baseline
    return prior?.dir === this.vault.dir ? prior : undefined
  }

  private remember(c: Intent, r: Receipt): void {
    if (!c.epoch) return
    const prior = this.baseline()
    if (prior && prior.command.epoch === c.epoch && prior.command.seq === c.seq &&
      prior.receipt.epoch === r.epoch && prior.receipt.receiptVersion === r.receiptVersion) return
    Session.owner.baseline = new SessionBaseline(this.vault.dir, c, r)
  }

  private serialize(job: () => Promise<void>): Promise<void> {
    const owner = Session.owner
    const next = owner.writes.then(async () => {
      owner.generation++
      try { await this.vault.withStoreLock<void>('session', job) } finally { owner.generation++ }
    })
    owner.writes = next.catch(() => {})
    return next
  }

  // The atomic rename can wake another window before the writer publishes its in-memory baseline.
  afterWrites(): Promise<void> { return Session.owner.writes }

  clearObserver(): void {
    if (!Session.owner.attempt) this.detachObserver()
  }

  private detachObserver(): void {
    const owner = Session.owner
    if (owner.listener) {
      try { owner.observer?.offAuthorizationResult(owner.listener) } catch {}
      owner.listener = undefined
    }
    owner.attempt = ''
  }

  private async systemConflict(start: boolean = false): Promise<string> {
    return (await PlatformFacts.read(start)).blocker(start)
  }

  private retireMonitor(epoch: string, recheck: boolean): void {
    const owner = Session.owner
    if (owner.cleanupEpoch === epoch &&
      (!owner.retryCleanupAt || (!recheck && Date.now() < owner.retryCleanupAt))) return
    owner.cleanupEpoch = epoch
    owner.retryCleanupAt = 0
    this.vault.clearMonitor(epoch).catch(() => {
      if (owner.cleanupEpoch === epoch) owner.retryCleanupAt = Date.now() + 3000
    })
  }

  private async releaseMatches(c: Intent, r: Receipt, record: ReleaseRecord | null): Promise<boolean> {
    if (!released(c, r, record)) return false
    try {
      if (r.epoch && r.epoch !== c.epoch && !retiredReceipt(r, await this.releases.read(r.epoch))) return false
      const mark = await this.releases.admission()
      const recoveredNoResource = record?.basis === 'noResource' && c.action === 'failed' &&
        c.requestRejected === true && mark?.claimed === true && mark.start.epoch === c.epoch &&
        mark.start.attemptId === c.attemptId && mark.start.id === c.id && mark.start.revision === c.revision
      return !mark?.claimed || recoveredNoResource || (record?.basis === 'terminal' && mark.start.epoch === c.epoch &&
        mark.start.attemptId === c.attemptId && mark.start.id === c.id && mark.start.revision === c.revision)
    } catch { return false }
  }

  // A rejected VPN start, mode change or stop can leave a command and an
  // active-looking receipt after HarmonyOS destroys the extension before it
  // publishes its final state. Recover only after independent system and
  // native-gate checks show that this epoch owns no resource and no VPN is
  // visible. For an active operation, require the receipt to match the command
  // and still claim a running service. A stop may also leave an unknown or
  // empty receipt after the extension has already drained. The receipt is
  // cleared together with the failed command so the noResource release record
  // remains unambiguous.
  // A persisted stop fences the exact unclaimed Want. Require consecutive
  // clean observations and repeat the checks under the extension claim lock.
  private async expireAuthorization(c: Intent, r: Receipt): Promise<boolean> {
    const cancelled = c.action === 'stop' && c.seq === 2
    const prior = this.cancelledAdmission
    this.cancelledAdmission = undefined
    if ((!cancelled && c.action !== 'start') || !c.epoch || !c.attemptId || c.at <= 0 ||
      !Number.isSafeInteger(c.at) || c.at > Date.now() || c.epoch === r.epoch) return false
    if (!cancelled && (Date.now() - c.at <= 30000 ||
      (this.command.epoch === c.epoch && this.view !== 'unknown'))) return false
    const owner = Session.owner
    if (owner.query && currentQuery(owner.query, c, Date.now())) return false
    let expired = false
    try {
      const inspect = async (): Promise<string> => {
        const mark = await this.releases.admission()
        if (!mark || mark.claimed || (cancelled ? !followsIntent(mark.start, c) || c.at < mark.start.at :
          !sameIntent(mark.start, c)) || await this.releases.read(c.epoch) ||
          (!emptyReceipt(r) && (!r.epoch || !retiredReceipt(r, await this.releases.read(r.epoch))))) return 'blocked'
        const timedOut = Date.now() - mark.start.at > 30000
        if (!timedOut && (!cancelled || owner.dispatching === c.epoch)) return 'blocked'
        const facts = await PlatformFacts.read(false)
        const gate = resourceState(c.epoch)
        if (!facts.networkAvailable || (gate !== -1 && gate !== 1) ||
          !sameIntent(c, await this.vault.command()) || !sameReceipt(r, await this.vault.receipt()) ||
          owner.stopping || (owner.query && currentQuery(owner.query, c, Date.now()))) return 'blocked'
        const blocker = facts.blocker(false)
        if (!blocker) return 'clear'
        return blocker === 'sessionEvidence' && facts.ownExtensionOnly ? 'orphan' : 'blocked'
      }
      const observation = await inspect()
      if (observation === 'orphan') {
        // Rejected Wants never install a command watcher. Only stop our own
        // extension after the command has fenced that Want. Never hold the
        // claim lock while waiting for onDestroy or treat dispatch as release.
        await this.serialize(async () => this.vault.withStoreLock<void>('extension', async () => {
          if (owner.orphanStopEpoch === c.epoch && (!owner.retryOrphanAt ||
            Date.now() < owner.retryOrphanAt)) return
          if (await inspect() !== 'orphan') return
          owner.orphanStopEpoch = c.epoch
          owner.retryOrphanAt = 0
          owner.stopping = c.epoch
          try {
            vpnExtension.stopVpnExtensionAbility({ bundleName: 'cn.seplanet.flclash', abilityName: 'FlowVpn' })
              .catch(() => { owner.retryOrphanAt = Date.now() + 3000 })
              .finally(() => { if (owner.stopping === c.epoch) owner.stopping = '' })
          } catch {
            owner.stopping = ''
            owner.retryOrphanAt = Date.now() + 3000
          }
        }))
        return false
      }
      if (observation !== 'clear') return false
      const safe = async (): Promise<boolean> => (await inspect()) === 'clear'
      if (cancelled && (!prior || !sameIntent(prior, c))) {
        this.cancelledAdmission = c
        return false
      }
      await new Promise<void>(resolve => setTimeout(resolve, 40))
      await this.serialize(async () => this.vault.withStoreLock<void>('extension', async () => {
        if (!await safe()) return
        await this.recordRejection(c, r, safe, cancelled)
        if (owner.dispatching === c.epoch) owner.dispatching = ''
        if (owner.query?.epoch === c.epoch) owner.query = undefined
        if (owner.knownEpoch === c.epoch) owner.knownEpoch = ''
        expired = true
      }))
    } catch { return false }
    return expired
  }

  private async recoverNoResourceStop(c: Intent, r: Receipt): Promise<boolean> {
    const owner = Session.owner
    const priorClosing = this.pendingClosing
    this.pendingClosing = undefined
    const explicitStop = c.action === 'stop' && owner.stopping === c.epoch && this.view === 'stopping'
    // A cold foreground restart must not retire a fresh start command. The
    // extension may have been scheduled but not yet claimed its admission,
    // and its native lifecycle gate is process-local. Once the start is old
    // enough, however, a complete no-VPN/no-extension snapshot is sufficient
    // to retire the abandoned command and let the user retry. Without this
    // bounded recovery, one interrupted launch leaves the UI stuck forever at
    // "断开待核对" after a device restart.
    const activeOperation = ['mode', 'pick', 'delay'].includes(c.action)
    const staleStart = c.action === 'start' && Number.isSafeInteger(c.at) && c.at > 0 &&
      Date.now() - c.at > 30000
    const launchFailure = c.action === 'start' && r.epoch === c.epoch && r.op === c.op &&
      r.seq === c.seq && r.receiptVersion > 0 && r.phase === 'unknown' && r.state?.running === false && !!r.resources &&
      r.reason === 'stop' && !!r.primaryCause
    // A background network loss can drain the extension before the foreground
    // writes any stop command. Only a correlated, allowlisted drain can shorten
    // the stale-start window. It still needs two independent exit observations.
    const interruptedDrain = (c.action === 'start' || activeOperation) &&
      (['physicalGone', 'physicalSwitch', 'resolverChanged', 'networkRead', 'network', 'revoked'].includes(r.primaryCause || '') ||
        (['tun', 'panic', 'worker'].includes(r.primaryCause || '') && Number.isSafeInteger(r.since) &&
          r.since > 0 && r.since <= r.at)) &&
      r.reason === 'drained'
    // onDestroy may be the last notification on system revocation. Do not
    // collapse a positively identified revocation into a retryable crash.
    const revoked = (c.action === 'start' || activeOperation) && !!c.attemptId &&
      c.epoch === r.epoch && c.seq === r.seq && c.op === r.op && r.phase === 'unknown' &&
      r.reason === 'revoked' && r.state?.running === false && !r.resources && !r.primaryCause &&
      r.resourcesClosed === false && r.serviceSettled === false &&
      Number.isSafeInteger(r.at) && r.at >= c.at && r.at <= Date.now() &&
      Number.isSafeInteger(r.receiptVersion) && r.receiptVersion > 0
    // A query is not a live owner. After an already attached tunnel vanished,
    // refreshing this query on each read could keep a cold launch unknown forever.
    const abandoned = (c.action === 'start' || activeOperation) && !!owner.query &&
      owner.query.epoch === c.epoch && owner.query.op === c.op && owner.query.seq === c.seq &&
      r.epoch === c.epoch && r.seq === c.seq && r.op === c.op && r.phase === 'active' &&
      r.id === c.id && r.revision === c.revision && r.receiptVersion > 0 && r.state?.running === true &&
      r.state.faults === 0 && !r.resourcesClosed && !r.serviceSettled &&
      (staleStart || (r.netGen > 0 && r.since > 0 && r.since <= r.at && r.receiptVersion > 1))
    const recoverableOperation = activeOperation || staleStart || launchFailure || interruptedDrain || revoked || abandoned
    if ((!recoverableOperation && c.action !== 'stop') || !c.epoch || !c.op || !c.id || !c.revision ||
      !Number.isSafeInteger(c.seq) || c.seq < 1) return false
    // publishClosing writes only epoch/op/seq; profile identity is bound by
    // the claimed admission. Leave a full heartbeat window for commitTerminal.
    const closingStop = ((c.action === 'stop' && c.seq >= 2) || interruptedDrain) && !!c.attemptId &&
      r.phase === 'stopping' && r.epoch === c.epoch && r.op === c.op && r.seq === c.seq &&
      Number.isSafeInteger(c.at) && c.at > 0 && Number.isSafeInteger(r.at) && r.at >= c.at &&
      Date.now() >= r.at && Number.isSafeInteger(r.receiptVersion) && r.receiptVersion > 0 &&
      r.state?.running === false && r.serviceSettled === false
    const drained = closingStop && r.reason === 'drained' && (!r.primaryCause || interruptedDrain) && r.resourcesClosed === true &&
      r.resources?.original === 'returned' && r.resources.copy === 'released' &&
      r.resources.engine === 'drained' && r.resources.connection === 'released'
    const lostTerminal = drained || revoked || (closingStop && r.reason === 'stop' && r.resourcesClosed === false &&
      Date.now() - r.at > 12000)
    if (!lostTerminal && !emptyReceipt(r) && !['active', 'unknown', 'starting'].includes(r.phase)) return false
    if (activeOperation && !drained && !revoked && (r.epoch !== c.epoch || r.op !== c.op || r.seq !== c.seq ||
      r.phase !== 'active' || r.state?.running !== true)) return false
    // A stale start may have stopped before publishing an active receipt. An
    // empty or same-epoch non-active receipt is still recoverable, while a
    // receipt belonging to another epoch must remain untouched.
    if (staleStart && !emptyReceipt(r) && r.epoch !== c.epoch) return false
    if (!activeOperation && c.action === 'stop' && r.phase === 'idle' &&
      r.resourcesClosed === true && r.serviceSettled === true && r.state?.running === false) return false
    if (activeOperation && this.view === 'active' && this.command.epoch === c.epoch &&
      this.command.op === c.op && sameReceipt(this.receipt, r)) return false
    // The foreground instance may be between `issue` and the next receipt
    // publication. Its view is changing/stopping while a cold instance starts
    // at `unknown`. Never let that in-process transition be mistaken for a
    // stale session merely because the native gate has already drained.
    if (this.command.epoch === c.epoch && this.view !== 'unknown' && this.view !== 'failed' && !explicitStop && !drained) return false
    // A stop can be persisted after the service has already published an
    // active-looking receipt and then been destroyed by the system. The
    // receipt alone cannot prove a live service after a cold restart. First
    // require that the epoch matches, then let the native gate and system
    // network decide whether the receipt is still live or stale.
    if (!emptyReceipt(r) && r.epoch !== c.epoch) return false
    try {
      // A foreground stop may leave `owner.stopping` set while the extension
      // has already disappeared. It is not release evidence by itself. The
      // complete no-VPN snapshot and terminal native gate below are the
      // stronger proof, so do not keep a cold foreground stuck at
      // “断开待核对” merely because that in-memory marker survived.
      if (owner.dispatching === c.epoch || (!abandoned && owner.query?.epoch === c.epoch) ||
        (!!owner.attempt && owner.knownEpoch === c.epoch)) return false
      const hasEvidence = async (): Promise<boolean> => {
        const readFacts = async (): Promise<boolean> => {
          const facts = await PlatformFacts.read(false)
          // A failed or partial SDK read is not evidence that the old VPN is
          // gone. Require a complete physical-network/process snapshot and a
          // recognized caller before writing a noResource release record.
          return facts.blocker(false) === '' && facts.vpnAdvertised && facts.networkAdvertised &&
            facts.runtimeAdvertised && facts.networkList &&
            // An explicitly empty SDK list can corroborate an exact native drain.
            // It cannot retire a missing receipt or authorize another launch.
            (facts.networkAvailable ? facts.bearerFields : drained) &&
            facts.processList && facts.processNames && facts.callerRecognized &&
            !facts.vpnVisible && !facts.extensionVisible
        }
        const mark = await this.releases.admission()
        if (!mark?.claimed || mark.start.epoch !== c.epoch || mark.start.attemptId !== c.attemptId ||
          mark.start.id !== c.id || mark.start.revision !== c.revision) return false
        if (lostTerminal || abandoned) {
          if (c.action === 'start' && !sameIntent(mark.start, c)) return false
          if (c.action === 'stop' && !followsIntent(mark.start, c)) return false
          if (activeOperation && (c.seq <= mark.start.seq || c.op === mark.start.op)) return false
        }
        const firstState = resourceState(c.epoch)
        if (firstState !== -1 && firstState !== 1) return false
        if (!await readFacts()) return false
        // UNKNOWN means this process has no gate entry. Confirm it with a
        // second complete system read so a transient SDK/process race cannot
        // authorize recovery. RELEASED is already a terminal native state,
        // but still receives the same final snapshot check below.
        if (firstState === -1) {
          await new Promise<void>(resolve => setTimeout(resolve, 40))
          const secondState = resourceState(c.epoch)
          if (secondState !== -1 && secondState !== 1) return false
          if (!await readFacts()) return false
        }
        return true
      }
      if (!await hasEvidence()) return false
      if (lostTerminal && (!priorClosing || !sameIntent(priorClosing.command, c) ||
        !sameReceipt(priorClosing.receipt, r))) {
        this.pendingClosing = new SessionBaseline(this.vault.dir, c, r)
        return false
      }
      // The native lifecycle gate reports UNKNOWN (-1) when no entry exists and
      // RELEASED (1) after a previously reserved entry has fully drained. Both
      // states prove that this epoch currently owns no native resource. READY,
      // COPIED, BUSY, DRAINING and FAILED remain blocked because they may still
      // represent a live or incompletely released resource. The process row may
      // briefly outlive the VPN capability on HarmonyOS, so it is not used as a
      // release proof when the native gate is already terminal.
      const nativeState = resourceState(c.epoch)
      console.error('[Session] recover evidence nativeState=' + nativeState)
      if (!drained) console.info('[Session] recovering stale ' + c.action + ' as noResource')
      let recovered = false
      await this.serialize(async () => {
        const current = await this.vault.command()
        const receipt = await this.vault.receipt()
        const recoverableReceipt = sameReceipt(receipt, r)
        if (!sameIntent(current, c) || !recoverableReceipt || (lostTerminal && await this.releases.read(c.epoch))) return
        if (drained) {
          const idle = new Receipt()
          idle.epoch = c.epoch
          idle.op = c.op
          idle.seq = c.seq
          idle.at = Date.now()
          idle.receiptVersion = r.receiptVersion + 1
          idle.netGen = r.netGen
          idle.since = r.since
          idle.resources = r.resources
          idle.resourcesClosed = true
          idle.serviceSettled = true
          if (interruptedDrain && r.primaryCause) {
            idle.phase = 'failed'
            idle.reason = r.primaryCause
            idle.primaryCause = r.primaryCause
          }
          idle.stage = '已释放'
          if (terminalBasis(c, idle) !== 'terminal') return
          await this.vault.save('receipt', idle, async () => await hasEvidence() &&
            sameIntent(c, await this.vault.command()) && sameReceipt(r, await this.vault.receipt()))
          recovered = true
          console.info('[Session] verified drained extension exit')
          return
        }
        const failed = new Intent()
        failed.epoch = c.epoch
        failed.attemptId = c.attemptId
        failed.seq = c.seq + 1
        failed.op = id()
        failed.at = Date.now()
        failed.action = 'failed'
        failed.id = c.id
        failed.revision = c.revision
        const runtimeExit = (c.action === 'start' || activeOperation) && r.epoch === c.epoch && r.op === c.op &&
          r.seq === c.seq && r.id === c.id && r.revision === c.revision && r.phase === 'active' &&
          r.state?.running === true && r.since > 0 && r.since <= r.at && !r.serviceSettled && !r.resourcesClosed
        failed.failure = revoked ? 'revoked' : launchFailure && r.primaryCause ? r.primaryCause :
          runtimeExit ? 'runtimeExit' : 'interrupted'
        failed.requestRejected = true
        const isCurrent = async (): Promise<boolean> => sameIntent(current, await this.vault.command()) &&
          sameReceipt(receipt, await this.vault.receipt()) && await hasEvidence()
        await this.vault.save('command', failed, isCurrent)
        // The prior receipt may describe a partially started or partially
        // stopped service. Once the native gate is RELEASED/UNKNOWN and the
        // system has no VPN, retaining it would make phase(failed, receipt)
        // remain unknown forever. Clear it under the same session writer.
        const cleared = new Receipt()
        if (!emptyReceipt(receipt)) {
          await this.vault.save('receipt', cleared, async () => sameIntent(failed, await this.vault.command()) &&
            sameReceipt(receipt, await this.vault.receipt()) && await hasEvidence())
        }
        const proof = new ReleaseRecord()
        proof.originEpoch = failed.epoch
        proof.cutoffSeq = failed.seq
        proof.lastReceiptVersion = 0
        proof.queryId = id()
        proof.basis = 'noResource'
        proof.evidenceVersion = ((await this.releases.read(failed.epoch))?.evidenceVersion ?? 0) + 1
        proof.observedAt = Date.now()
        proof.disposition = 'failed'
        await this.releases.commit(proof, async () => {
          const latest = await this.vault.command()
          return sameIntent(latest, failed) && emptyReceipt(await this.vault.receipt()) && await hasEvidence()
        })
        if (owner.query?.epoch === c.epoch) owner.query = undefined
        this.remember(failed, cleared)
        this.command = failed
        this.receipt = cleared
        this.view = 'failed'
        this.detail = failed.failure
        recovered = true
      })
      return recovered
    } catch (e) {
      console.error('[Session] stale ' + c.action + ' recovery failed reason=' + ((e as Error).message || 'store'))
      return false
    }
  }

  // Older builds could leave a terminal `failed` command with an epoch but no
  // operation, timestamp, or sequence while the receipt was empty.  Such a
  // row cannot satisfy releaseMatches and therefore blocks every later start.
  // It is safe to retire only after a complete system snapshot proves that no
  // VPN or FlowVpn extension remains and the native gate has no live claim.
  private async recoverMalformedTerminal(c: Intent, r: Receipt): Promise<boolean> {
    if (!c.epoch || c.action !== 'failed' || c.op || c.at !== 0 || c.seq !== 0 || !emptyReceipt(r)) return false
    try {
      const facts = await PlatformFacts.read(false)
      if (facts.blocker(false) !== '' || facts.vpnVisible || facts.extensionVisible) return false
      const gate = resourceState(c.epoch)
      if (gate !== -1 && gate !== 1) return false
      let recovered = false
      await this.serialize(async () => {
        const current = await this.vault.command()
        const receipt = await this.vault.receipt()
        if (!sameIntent(current, c) || !emptyReceipt(receipt)) return
        const blank = new Intent()
        await this.vault.save('command', blank, async () =>
          sameIntent(c, await this.vault.command()) && emptyReceipt(await this.vault.receipt()))
        this.command = blank
        this.receipt = new Receipt()
        this.view = 'idle'
        this.detail = ''
        this.remember(blank, this.receipt)
        recovered = true
      })
      if (recovered) console.info('[Session] retired malformed terminal command')
      return recovered
    } catch (e) {
      console.error('[Session] malformed terminal recovery failed reason=' + ((e as Error).message || 'store'))
      return false
    }
  }

  private async confirmRelease(c: Intent, r: Receipt, recheck: boolean, check: SessionCheck): Promise<string> {
    const owner = Session.owner
    if (owner.dispatching === c.epoch || owner.stopping === c.epoch) {
      check.reason = owner.dispatching === c.epoch ? 'authorizationPending' : 'stop'
      return 'unknown'
    }
    const basis = terminalBasis(c, r)
    if (!basis) return 'unknown'
    const matches = async (record: ReleaseRecord): Promise<boolean> => {
      const now = await this.vault.command()
      const receipt = await this.vault.receipt()
      return owner.dispatching !== c.epoch && owner.stopping !== c.epoch &&
        sameIntent(now, c) && sameReceipt(r, receipt) && await this.releaseMatches(now, receipt, record)
    }
    const prior = await this.releases.read(c.epoch)
    if (prior && await this.releaseMatches(c, r, prior)) {
      if (owner.confirmedEpoch !== c.epoch || recheck) {
        const conflict = await this.systemConflict()
        if (conflict) {
          check.reason = conflict
          return 'unknown'
        }
        if (!await matches(prior)) return 'unknown'
      }
      return prior.disposition
    }
    const record = new ReleaseRecord()
    record.originEpoch = c.epoch
    record.cutoffSeq = c.seq
    record.lastReceiptVersion = c.epoch === r.epoch ? r.receiptVersion : 0
    record.queryId = id()
    record.basis = basis
    record.evidenceVersion = (prior?.evidenceVersion ?? 0) + 1
    record.observedAt = Date.now()
    record.disposition = basis === 'terminal' ? r.phase : 'failed'
    const current = async (): Promise<boolean> => matches(record)
    const conflict = await this.systemConflict()
    if (conflict) {
      check.reason = conflict
      return 'unknown'
    }
    if (!await current()) return 'unknown'
    try {
      await this.releases.commit(record, current)
      const finalConflict = await this.systemConflict()
      if (finalConflict) {
        check.reason = finalConflict
        return 'unknown'
      }
      if (!await current()) return 'unknown'
    } catch {
      check.reason = 'release'
      return 'unknown'
    }
    return record.disposition
  }

  private async requestStatus(c: Intent, seen: number, recheck: boolean): Promise<void> {
    const owner = Session.owner
    const query = owner.query
    if (!recheck && query && query.epoch === c.epoch && query.op === c.op && query.seq === c.seq &&
      (seen === 0 || currentQuery(query, c, Date.now()))) return
    const next = new SessionQuery()
    next.epoch = c.epoch
    next.op = c.op
    next.seq = c.seq
    next.queryId = id()
    next.issuedAt = Date.now()
    next.lastReceiptVersion = seen
    if (!currentQuery(next, c, Date.now())) return
    owner.query = next
    try {
      await this.vault.save('v2-query', next, async () =>
        sameIntent(c, await this.vault.command()) && owner.query === next && owner.cancelled !== c.epoch &&
          owner.closedEpoch !== c.epoch && owner.stopping !== c.epoch && owner.writeFailed !== c.epoch)
    } catch {
      if (owner.query === next) owner.query = undefined
    }
  }

  private async missingReceipt(c: Intent, seen: number, recheck: boolean): Promise<void> {
    const owner = Session.owner
    if (!c.attemptId || !c.op || !c.id || !c.revision || !['start', 'pick', 'mode', 'delay'].includes(c.action) ||
      owner.closedEpoch === c.epoch || owner.cancelled === c.epoch || owner.writeFailed === c.epoch ||
      owner.stopping === c.epoch || await this.releases.read(c.epoch)) return
    if (owner.knownEpoch === c.epoch) owner.knownEpoch = ''
    await this.requestStatus(c, seen, recheck)
  }

  private async confirmActive(c: Intent, r: Receipt, recheck: boolean, fresh: boolean): Promise<string> {
    const owner = Session.owner
    if (owner.cancelled === c.epoch || owner.writeFailed === c.epoch || owner.closedEpoch === c.epoch) return 'unknown'
    if (owner.knownEpoch !== c.epoch && await this.releases.read(c.epoch)) return 'unknown'
    const query = owner.query
    if (fresh && query && currentQuery(query, c, Date.now()) && r.queryId === query.queryId &&
      r.receiptVersion > query.lastReceiptVersion) {
      owner.knownEpoch = c.epoch
      owner.query = undefined
      return 'active'
    }
    if (fresh && owner.knownEpoch === c.epoch && !recheck && !query) return 'active'
    await this.requestStatus(c, r.receiptVersion, recheck)
    return 'unknown'
  }

  // First authorization can strip Want parameters. Only the foreground that
  // dispatched this exact start may answer the extension's one-time challenge.
  private async answerChallenge(c: Intent, r: Receipt): Promise<void> {
    const owner = Session.owner
    const owns = (): boolean => !!owner.dispatched && sameIntent(owner.dispatched, c) &&
      owner.attempt === c.attemptId && owner.cancelled !== c.epoch && owner.answeredEpoch !== c.epoch &&
      !owner.dispatching && !owner.stopping && !!launchEpoch(c, r, c.epoch, Date.now())
    if (!owns()) return
    const challenge = await this.vault.read<SessionQuery>('launch-challenge', new SessionQuery())
    if (!currentQuery(challenge, c, Date.now()) || challenge.issuedAt < c.at) return
    await this.serialize(async () => this.vault.withStoreLock<void>('extension', async () => {
      const current = async (): Promise<boolean> => {
        const mark = await this.releases.admission()
        if (!mark || mark.claimed || !sameIntent(mark.start, c) || await this.releases.read(c.epoch) ||
          (!emptyReceipt(r) && (!r.epoch || !retiredReceipt(r, await this.releases.read(r.epoch))))) return false
        return sameIntent(c, await this.vault.command()) && sameReceipt(r, await this.vault.receipt()) &&
          JSON.stringify(challenge) === JSON.stringify(await this.vault.read<SessionQuery>('launch-challenge', new SessionQuery())) &&
          currentQuery(challenge, c, Date.now()) && owns()
      }
      if (!await current()) return
      await this.vault.save('launch-answer', challenge, current)
      owner.answeredEpoch = c.epoch
      console.info('[Session] answered first authorization challenge')
    }))
  }

  private async classify(c: Intent, r: Receipt, recheck: boolean, check: SessionCheck): Promise<string> {
    const owner = Session.owner
    if (!r.epoch && !emptyReceipt(r)) return 'unknown'
    if (!c.epoch || (r.epoch !== c.epoch && c.action === 'start')) {
      try {
        const mark = await this.releases.admission()
        if (!c.epoch) return !mark?.claimed && released(c, r, null) ? 'idle' : 'unknown'
        if (mark && !sameIntent(mark.start, c)) return 'unknown'
        if (mark && !mark.claimed) await this.answerChallenge(c, r)
        if (mark && !mark.claimed && owner.knownEpoch !== c.epoch) {
          check.reason = 'authorizationPending'
          return 'unknown'
        }
        if (!mark || owner.knownEpoch !== c.epoch || (mark.claimed && recheck)) {
          if (!r.epoch && (mark?.claimed || recheck)) await this.missingReceipt(c, 0, recheck)
          return 'unknown'
        }
      } catch { return 'unknown' }
    }
    if (!c.attemptId || !Number.isSafeInteger(c.seq) || c.seq < 1) return 'unknown'
    if (r.epoch === c.epoch && (!Number.isSafeInteger(r.receiptVersion) || r.receiptVersion < 1 ||
      !Number.isSafeInteger(r.seq) || r.seq < 1 || r.seq > c.seq || (c.seq === r.seq && c.op !== r.op))) return 'unknown'
    const state = phase(c, r, Date.now())
    if (r.epoch === c.epoch && r.seq === c.seq && owner.attempt === c.attemptId) this.detachObserver()
    if (state === 'idle' || state === 'failed') return this.confirmRelease(c, r, recheck, check)
    if (owner.writeFailed === c.epoch || owner.stopping === c.epoch) {
      check.reason = 'stop'
      return 'unknown'
    }
    if (!r.epoch && (recheck || state === 'unknown')) await this.missingReceipt(c, 0, recheck)
    if (state === 'unknown') {
      if (owner.dispatching === c.epoch || (r.epoch !== c.epoch && ['start', 'stop'].includes(c.action))) {
        check.reason = 'authorizationPending'
      } else if (c.action === 'stop' || r.reason === 'stop') check.reason = 'stop'
      if (r.epoch === c.epoch && c.op === r.op && c.seq === r.seq && r.phase === 'active' &&
        r.state?.running === true && r.state.faults === 0 && c.action !== 'stop' && c.action !== 'failed') {
        await this.confirmActive(c, r, recheck, false)
      }
      if (recheck) check.reason = await this.systemConflict() || check.reason
    }
    if (state === 'active') return this.confirmActive(c, r, recheck, true)
    if (owner.cancelled === c.epoch && c.action !== 'stop') return 'unknown'
    return state
  }

  async read(recheck: boolean = false): Promise<string> {
    const owner = Session.owner
    const generation = owner.generation
    if (generation % 2) return this.view
    const reading = ++this.reading
    const c = await this.vault.command()
    const r = await this.vault.receipt()
    if (generation !== owner.generation || reading !== this.reading) return this.view
    const prior = this.baseline()
    let conflict = prior?.conflicts(c, r) ?? false
    if (prior && c.epoch && c.epoch !== prior.command.epoch) {
      conflict = !prior.supersededBy(await this.releases.read(prior.command.epoch))
      if (generation !== owner.generation || reading !== this.reading || prior !== this.baseline()) return this.view
    }
    if (prior && conflict) {
      console.error('[Session] read conflict prior=' + (prior.command.epoch ? 'present' : 'missing') +
        ' current=' + (c.epoch ? 'present' : 'missing') + ' action=' + c.action)
      const epoch = prior.command.epoch
      if (owner.knownEpoch === epoch) {
        owner.knownEpoch = ''
        if (owner.query?.epoch === epoch) owner.query = undefined
      }
      if (owner.confirmedEpoch === epoch) owner.confirmedEpoch = ''
      if (!r.epoch && prior.receipt.epoch === epoch && sameIntent(prior.command, c)) {
        await this.missingReceipt(c, prior.receipt.receiptVersion, recheck)
        if (generation !== owner.generation || reading !== this.reading || prior !== this.baseline()) return this.view
      }
      this.detail = 'sessionEvidence'
      this.view = 'unknown'
      return this.view
    }
    const check = new SessionCheck()
    if (await this.expireAuthorization(c, r)) return this.read(recheck)
    if (await this.recoverMalformedTerminal(c, r)) return this.read(recheck)
    if (await this.recoverNoResourceStop(c, r)) return this.read(recheck)
    const state = await this.classify(c, r, recheck, check)
    if (generation !== owner.generation || reading !== this.reading || prior !== this.baseline()) return this.view
    this.remember(c, r)
    if (c.epoch && (state === 'idle' || state === 'failed')) {
      owner.closedEpoch = c.epoch
      owner.confirmedEpoch = c.epoch
      this.retireMonitor(c.epoch, recheck)
      if (owner.attempt === c.attemptId) this.detachObserver()
      if (owner.writeFailed === c.epoch) owner.writeFailed = ''
      if (owner.cancelled === c.epoch) owner.cancelled = ''
    } else if (state === 'unknown' && owner.confirmedEpoch === c.epoch) owner.confirmedEpoch = ''
    this.command = c
    this.receipt = r
    this.view = state
    this.detail = state === 'unknown' ? check.reason : ''
    return state
  }

  // A slow SDK read may veto a new launch, never prove release or keep the writer locked indefinitely.
  private async startCheck(limitMs: number = 2500): Promise<string> {
    let timer = -1
    const timeout = new Promise<string>(resolve => {
      timer = setTimeout(() => resolve('sessionCheck'), Math.max(1, Math.floor(limitMs)))
    })
    try { return await Promise.race([this.systemConflict(true), timeout]) }
    catch { return 'sessionCheck' }
    finally { clearTimeout(timer) }
  }

  private async prepareAdmission(c: Intent, previous: Intent, receipt: Receipt): Promise<void> {
    await this.vault.withStoreLock<void>('extension', async lease => {
      const current = async (): Promise<boolean> => sameIntent(previous, await this.vault.command()) &&
        sameReceipt(receipt, await this.vault.receipt()) &&
        await this.releaseMatches(previous, receipt, previous.epoch ? await this.releases.read(previous.epoch) : null)
      await this.releases.prepare(c, previous, lease, current)
    })
  }

  async issue(action: string, p: Profile, mode: string = '', group: string = '', node: string = '',
    beforeStart?: () => boolean): Promise<void> {
    const owner = Session.owner
    const expected = this.command
    const checkDeadline = action === 'start' ? Date.now() + 2500 : 0
    let conflict = action === 'start' ? await this.startCheck(2500) : ''
    // Run the bounded preflight again immediately before entering the serialized writer.
    // It remains outside the session lock so a slow system service cannot delay stop.
    if (action === 'start' && !conflict) conflict = await this.startCheck(Math.max(1, checkDeadline - Date.now()))
    if (action === 'stop' && expected.epoch && (!owner.cancelled || owner.knownEpoch === expected.epoch)) {
      owner.cancelled = expected.epoch
    }
    await this.serialize(async () => {
      const previous = await this.vault.command()
      const receipt = await this.vault.receipt()
      const prior = this.baseline()
      if (prior?.conflicts(previous, receipt, action === 'stop') ||
        !canReplace(previous, receipt, expected, action)) throw new Error('expired')
      if (action === 'stop' && previous.action === 'stop') {
        this.command = previous
        return
      }
      if (action === 'start') {
        const last = previous.epoch ? await this.releases.read(previous.epoch) : null
        if (!await this.releaseMatches(previous, receipt, last) || owner.dispatching || owner.stopping || owner.writeFailed ||
          owner.attempt || !p.id || !p.info.revision || p.source === '示例') throw new Error('expired')
        if (conflict) {
          owner.confirmedEpoch = ''
          throw new Error(conflict)
        }
        if (previous.epoch && (!['idle', 'failed'].includes(this.view) || !sameReceipt(receipt, this.receipt) ||
          owner.confirmedEpoch !== previous.epoch)) throw new Error('expired')
      } else if (action !== 'stop') {
        if (this.view !== 'active' || owner.cancelled === previous.epoch || owner.writeFailed === previous.epoch || owner.query ||
          owner.knownEpoch !== previous.epoch || phase(previous, receipt, Date.now()) !== 'active' ||
          p.id !== previous.id || p.info.revision !== previous.revision) throw new Error('expired')
      }
      const c = new Intent()
      c.epoch = action === 'start' ? id() : previous.epoch
      c.attemptId = action === 'start' ? id() : previous.attemptId
      c.seq = action === 'start' ? 1 : (previous.seq ?? 0) + 1
      if (!Number.isSafeInteger(c.seq)) throw new Error('expired')
      c.op = id()
      c.at = Date.now()
      c.action = action
      c.id = action === 'stop' ? previous.id : p.id
      c.revision = action === 'stop' ? previous.revision : p.info.revision
      c.mode = mode
      c.group = group
      c.node = node
      if (action === 'start') this.armObserver(c)
      try {
        if (action === 'start') await this.prepareAdmission(c, previous, receipt)
        await this.vault.save('command', c, async () => {
          if (action !== 'stop' && owner.cancelled === c.epoch) return false
          if (action === 'start') {
            // Keep the final save callback non-blocking. A second asynchronous system query here
    // would hold the session lock and delay a user stop. The service repeats the check before
            // create, while this preflight check is bounded and the callback only verifies files.
            const last = previous.epoch ? await this.releases.read(previous.epoch) : null
            const latest = await this.vault.receipt()
            if (!sameReceipt(receipt, latest) || !await this.releaseMatches(previous, latest, last)) return false
          }
          return sameIntent(previous, await this.vault.command()) && (action !== 'start' || !beforeStart || beforeStart())
        })
      } catch (err) {
        if (action === 'start' && owner.attempt === c.attemptId) this.detachObserver()
        if (conflict) {
          owner.confirmedEpoch = ''
          throw new Error(conflict)
        }
        if (action === 'stop') {
          owner.writeFailed = c.epoch
          await this.emergencyStop(previous)
        }
        if ((err as Error).message === 'expired') throw new Error('expired')
        throw new Error('store')
      }
      this.remember(c, prior && action === 'stop' && prior.conflicts(previous, receipt) ? prior.receipt : receipt)
      this.command = c
      this.detail = ''
      this.view = action === 'start' ? 'starting' : action === 'stop' ? 'stopping' : 'changing'
      if (action === 'start') this.start(c)
      if (action === 'stop') {
        owner.writeFailed = ''
        if (owner.attempt === c.attemptId) this.detachObserver()
      }
    })
  }

  private async emergencyStop(previous: Intent): Promise<void> {
    const owner = Session.owner
    if (owner.stopping || owner.dispatching || owner.query || owner.knownEpoch !== previous.epoch ||
      owner.closedEpoch === previous.epoch) return
    try {
      const current = await this.vault.command()
      const receipt = await this.vault.receipt()
      if (!sameIntent(previous, current) || phase(current, receipt, Date.now()) !== 'active') return
      owner.stopping = previous.epoch
      vpnExtension.stopVpnExtensionAbility({ bundleName: 'cn.seplanet.flclash', abilityName: 'FlowVpn' })
        .finally(() => { if (owner.stopping === previous.epoch) owner.stopping = '' }).catch(() => {})
    } catch { owner.stopping = '' }
  }

  private armObserver(c: Intent): void {
    const owner = Session.owner
    owner.attempt = c.attemptId
    try {
      const observer = owner.observer ?? vpnExtension.createVpnObserver()
      owner.observer = observer
      owner.listener = (_allowed: boolean) => {
        authorizationHint(owner.attempt, c.attemptId, _allowed, () => this.read()).catch(() => {})
      }
      observer.onAuthorizationResult(owner.listener)
    } catch {
      this.detachObserver()
      owner.observer = undefined
      throw new Error('sessionUnavailable')
    }
  }

  private start(c: Intent): void {
    const owner = Session.owner
    owner.dispatched = undefined
    owner.dispatching = c.epoch
    owner.knownEpoch = c.epoch
    owner.query = undefined
    const want: Want = { bundleName: 'cn.seplanet.flclash', abilityName: 'FlowVpn', parameters: { 'epoch': c.epoch } }
    try {
      vpnExtension.startVpnExtensionAbility(want).then(() => {
        if (owner.dispatching === c.epoch) {
          owner.dispatching = ''
          owner.dispatched = c
        }
        console.info('[Session] startVpnExtensionAbility resolved')
      }).catch((e: BusinessError) => this.reject(c, e.code)).catch(() => {})
    } catch (e) {
      this.reject(c, (e as BusinessError)?.code).catch(() => {})
    }
  }

  private async reject(start: Intent, code: number): Promise<void> {
    console.error('[Session] startVpnExtensionAbility rejected code=' + (Number.isSafeInteger(code) ? String(code) : 'unknown'))
    const owner = Session.owner
    if (owner.dispatching === start.epoch) owner.dispatching = ''
    if (!definitiveRejection(code)) return
    await this.serialize(async () => this.vault.withStoreLock<void>('extension', async () => {
      const mark = await this.releases.admission()
      if (!mark || mark.claimed || !sameIntent(start, mark.start)) return
      const c = await this.vault.command()
      if (!sameIntent(c, start) && !(c.action === 'stop' && followsIntent(start, c) && c.seq === start.seq + 1)) return
      const receipt = await this.vault.receipt()
      if (receipt.epoch === c.epoch || this.baseline()?.conflicts(c, receipt)) return
      await this.recordRejection(c, receipt, async () => {
        return sameIntent(c, await this.vault.command()) && (await this.vault.receipt()).epoch !== c.epoch
      })
    }))
  }

  private async recordRejection(c: Intent, receipt: Receipt, current: () => Promise<boolean>, cancelled: boolean = false): Promise<void> {
    const failed = new Intent()
    failed.epoch = c.epoch
    failed.attemptId = c.attemptId
    failed.seq = c.seq + 1
    failed.op = id()
    failed.at = Date.now()
    failed.action = 'failed'
    failed.id = c.id
    failed.revision = c.revision
    failed.failure = cancelled ? 'interrupted' : 'dialog'
    failed.requestRejected = true
    await this.vault.save('command', failed, current)
    this.remember(failed, receipt)
    if (Session.owner.attempt === c.attemptId) this.detachObserver()
  }
}
