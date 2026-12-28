import { core } from '../platform/Core'
import { Vault } from '../storage/Vault'
import { Receipt } from '../domain/State'
import { detailAllowed, deliver } from '../runtime/DetailChannel'
import { obtain, sendReply } from '../runtime/ProbeChannel'
import { withoutDetails, fresh, Layout, ProbeReply, Snapshot, ProbeWatch, services, probeUrl } from '../domain/Dashboard'

export class Monitor {
  private static readonly empty: ProbeWatch = new ProbeWatch()
  private recent: string[] = []
  private last: string = ''
  private until: number = 0
  private inFlight: boolean = false
  private result: ProbeReply = new ProbeReply()
  private error: string = ''
  private memory: number = 0
  private checked: number = 0
  private publishing: boolean = false
  private publishedEpoch: string = ''
  private publishedOp: string = ''
  private detail: string = ''
  private revoked: string = ''
  private revoking?: Promise<void>
  private sampling?: Promise<Snapshot>
  private purgeEpoch: string = ''
  private revision: number = 0
  private epoch: string = ''
  private op: string = ''

  private async purge(epoch: string): Promise<void> {
    if (this.sampling) {
      try { await this.sampling } catch {}
    }
    await core<Snapshot>({ op: 'observe', epoch: epoch, details: false, memory: false })
    this.purgeEpoch = ''
  }

  private async revoke(epoch: string): Promise<void> {
    if (this.revoking) return this.revoking
    if (this.detail) {
      this.revoked = this.detail
      this.detail = ''
      this.revision++
      this.purgeEpoch = epoch
    }
    if (!this.purgeEpoch) return
    const drop = this.purge(this.purgeEpoch)
    this.revoking = drop
    try { await drop } finally { this.revoking = undefined }
  }

  async revokeIfNeeded(vault: Vault, receipt: Receipt): Promise<void> {
    if (this.purgeEpoch) await this.revoke(this.purgeEpoch)
    if (!this.detail) return
    const token = this.detail
    const epoch = this.epoch
    let w: ProbeWatch = Monitor.empty
    try { w = await vault.read<ProbeWatch>('watch', Monitor.empty) } catch {}
    if (this.detail !== token || this.epoch !== epoch) return
    if (this.valid(w, receipt) && detailAllowed(w, Date.now()) && w.detailToken === token) return
    await this.revoke(epoch)
  }

  private async cancel(epoch: string): Promise<void> {
    await core<boolean>({ op: 'cancel', epoch: epoch })
    this.inFlight = false
  }

  private async retire(vault: Vault, epoch: string): Promise<void> {
    // Keep the replay guard across a lost lease, never the reply or its targets.
    if (this.op) {
      this.op = ''
      this.last = ''
      this.until = 0
      this.error = ''
      this.result = new ProbeReply()
    }
    try {
      try { await this.revoke(epoch) } finally { if (this.inFlight) await this.cancel(epoch) }
    } finally {
      if (this.publishing) {
        await vault.clearSnapshot(this.publishedEpoch, this.publishedOp)
        this.publishing = false
      }
    }
  }

  private remember(token: string): void {
    if (this.recent.includes(token)) return
    this.recent.push(token)
    if (this.recent.length > 16) this.recent.shift()
  }

  private async begin(vault: Vault, receipt: Receipt, w: ProbeWatch): Promise<void> {
    this.last = w.token
    this.until = w.until
    this.result = new ProbeReply()
    this.error = ''
    if (!w.token || w.kind === 'cancel') return
    if (!Number.isSafeInteger(w.until) || w.until <= Date.now() || this.recent.includes(w.token)) throw new Error('expired')
    this.remember(w.token)
    const command = await obtain(vault.dir, w)
    const still = await vault.read<ProbeWatch>('watch', Monitor.empty)
    if (!this.valid(w, receipt) || !this.valid(still, receipt) || !this.sameRequest(w, still) ||
      Date.now() >= w.until) throw new Error('expired')
    w = command
    if (w.kind === 'disconnect') {
      await core<boolean>({ op: 'disconnect', epoch: w.epoch, target: w.target })
      this.result.done = true
      return
    }
    if (w.kind === 'service') {
      if (w.names.some((v: string) => !services.includes(v))) throw new Error('input')
    } else if (w.kind === 'site') w.names.forEach((v: string) => { probeUrl(v) })
    else if (w.kind === 'delay') {
      probeUrl(w.url)
      if (w.nodeTimeoutMs !== undefined && !Layout.nodeTimeouts.includes(w.nodeTimeoutMs)) throw new Error('input')
    } else throw new Error('input')
    this.inFlight = await core<boolean>({ op: 'probe', epoch: w.epoch, kind: w.kind, names: w.names, node: w.node,
      url: w.url, nodeTimeoutMs: w.kind === 'delay' ? w.nodeTimeoutMs : undefined })
  }

  private valid(w: ProbeWatch, receipt: Receipt): boolean {
    return !!w && receipt.phase === 'active' && Array.isArray(w.names) && !w.names.length &&
      w.url === '' && w.node === '' && w.target === '' && fresh(w.epoch, w.op, w.at, receipt.epoch, receipt.op, Date.now())
  }

  private async readWatch(vault: Vault, receipt: Receipt): Promise<ProbeWatch | undefined> {
    let w: ProbeWatch
    try { w = await vault.read<ProbeWatch>('watch', Monitor.empty) } catch {
      await this.retire(vault, receipt.epoch)
      return undefined
    }
    if (!this.valid(w, receipt)) {
      if (this.publishing || this.op || this.inFlight) await this.retire(vault, receipt.epoch)
      return undefined
    }
    return w
  }

  private sameRequest(a: ProbeWatch, b: ProbeWatch): boolean {
    return a.epoch === b.epoch && a.op === b.op && a.token === b.token && a.kind === b.kind &&
      a.until === b.until && a.target === b.target && a.node === b.node && a.url === b.url && a.nodeTimeoutMs === b.nodeTimeoutMs &&
      a.names.length === b.names.length && a.names.every((name: string, i: number) => name === b.names[i])
  }

  async tick(vault: Vault, receipt: Receipt): Promise<void> {
    if (this.purgeEpoch) await this.revoke(this.purgeEpoch)
    let w = await this.readWatch(vault, receipt)
    if (!w) return
    if (w.epoch !== this.epoch) {
      this.epoch = w.epoch
      this.revoked = ''
      this.op = ''
      this.checked = 0
      this.memory = 0
    }
    const replace = w.token !== this.last || w.op !== this.op
    // If cancellation fails, retry it on the next tick. Never publish that
    // failure under a different request or execute an expired disconnect.
    const interrupted = replace && this.inFlight
    if (interrupted) {
      await this.cancel(w.epoch)
      if (!this.valid(w, receipt)) {
        await this.retire(vault, receipt.epoch)
        return
      }
    }
    // The UI may withdraw or replace the command while cancellation or
    // decryption runs. Only a heartbeat or a paging change can be folded in.
    if (replace && w.token && (interrupted || w.kind === 'disconnect')) {
      const latest = await this.readWatch(vault, receipt)
      if (!latest || !this.sameRequest(w, latest)) {
        this.remember(w.token)
        return
      }
      w = latest
    }
    try {
      if (replace) {
        this.op = w.op
        await this.begin(vault, receipt, w)
      }
      if (this.inFlight) {
        // Heartbeats renew observation, never the batch deadline.
        if (this.until <= Date.now()) throw new Error('timeout')
        this.result = await core<ProbeReply>({ op: 'poll', epoch: w.epoch })
        this.inFlight = !this.result.done
      }
    } catch (e) {
      const reason = (e as Error).message
      this.error = ['input', 'timeout', 'expired', 'reply', 'channel', 'unsupported', 'busy'].includes(reason) ? reason : 'reply'
      this.result.done = true
      if (this.inFlight) await this.cancel(w.epoch)
    }
    if (!this.valid(w, receipt)) {
      await this.retire(vault, receipt.epoch)
      return
    }
    if (this.revoking || this.detail || w.details) {
      if (this.revoking) await this.revoking
      if (this.detail && (this.detail !== w.detailToken || !detailAllowed(w, Date.now()))) await this.revoke(w.epoch)
      const latest = await this.readWatch(vault, receipt)
      if (!latest || !this.sameRequest(w, latest)) {
        if (this.detail) await this.revokeIfNeeded(vault, receipt)
        return
      }
      if (this.detail && (this.detail !== latest.detailToken || !detailAllowed(latest, Date.now()))) {
        await this.revoke(w.epoch)
        return
      }
      if (this.revoking || this.purgeEpoch) return
      w = latest
    }
    const stamp = Date.now()
    const memory = !this.checked || stamp < this.checked || stamp - this.checked >= 10000
    const details = detailAllowed(w, stamp) && w.detailToken !== this.revoked
    this.detail = details ? w.detailToken : ''
    const revision = this.revision
    const sampling = core<Snapshot>({ op: 'observe', epoch: w.epoch, details: details,
      detailToken: details ? w.detailToken : undefined, offset: details ? w.offset : 0, pageVersion: details ? w.pageVersion : 0, memory: memory })
    this.sampling = sampling
    let sample: Snapshot
    try { sample = await sampling } finally {
      if (this.sampling === sampling) this.sampling = undefined
    }
    if (this.revision !== revision) return
    if (!this.valid(w, receipt)) {
      await this.retire(vault, receipt.epoch)
      return
    }
    if (memory) { this.memory = sample.rss; this.checked = stamp }
    sample.rss = this.memory
    sample.rssAt = this.memory > 0 ? this.checked : 0
    sample.epoch = w.epoch
    sample.op = w.op
    sample.at = stamp
    sample.offset = details ? w.offset : 0
    sample.pageId = ''
    sample.replyId = ''
    sample.token = this.last
    sample.error = this.error
    sample.result = new ProbeReply()
    if (details || w.token) {
      const latest = await this.readWatch(vault, receipt)
      if (!latest || !this.sameRequest(w, latest)) {
        if (details) await this.revokeIfNeeded(vault, receipt)
        return
      }
      if (details) {
        const allowed = revision === this.revision && this.detail === w.detailToken &&
          detailAllowed(latest, Date.now()) && latest.detailToken === w.detailToken
        if (!allowed || latest.offset !== w.offset || latest.pageVersion !== w.pageVersion || !await deliver(vault.dir, w, sample)) {
          sample.gap = allowed ? 'channel' : 'privacy'
          if (!allowed || (latest.offset === w.offset && latest.pageVersion === w.pageVersion)) await this.revoke(w.epoch)
        }
      }
      if (w.token && !sample.error && this.valid(w, receipt) && !await sendReply(vault.dir, sample, this.result, w.kind)) {
        sample.error = 'channel'
        if (this.inFlight) await this.cancel(w.epoch)
        this.result = new ProbeReply()
        this.error = 'channel'
      }
    }
    if (w.details && !sample.pageId) sample.gap = 'channel'
    if (!w.details) sample.gap = ''
    const summary = withoutDetails(sample)
    const observed = w
    await vault.save('monitor', summary, async () => this.valid(observed, receipt) &&
      (!summary.pageId || (this.revision === revision && this.detail === observed.detailToken)))
    this.publishedEpoch = w.epoch
    this.publishedOp = w.op
    this.publishing = true
  }
}
