import { connection } from '@kit.NetworkKit'
import { Vault } from '../storage/Vault'
import { historyToken, recordHistory } from '../storage/HistoryStore'
import { core } from '../platform/Core'
import { TrafficEntry, TrafficBatch } from '../domain/TrafficHistory'

class Owner {
  app: string = ''
  until: number = 0
}

export class UsageRecorder {
  private busy: boolean = false
  private next: number = 0
  private token: string = ''
  private ownerEpoch: string = ''
  private owners: Map<string, Owner> = new Map()

  tick(vault: Vault, epoch: string, current: () => boolean): void {
    const now = Date.now()
    if (this.busy || (now < this.next && this.next - now <= 5000)) return
    this.next = now + 5000
    this.busy = true
    this.sample(vault, epoch, current).catch(() => {}).finally(() => { this.busy = false })
  }

  private async stop(epoch: string): Promise<void> {
    this.owners.clear()
    if (this.token) await core<boolean>({ op: 'usage.stop', epoch: epoch })
    this.token = ''
  }

  private async sample(vault: Vault, epoch: string, current: () => boolean): Promise<void> {
    let token = ''
    try { token = await historyToken(vault) } catch {}
    if (!current()) return
    if (epoch !== this.ownerEpoch) {
      this.owners.clear()
      this.ownerEpoch = epoch
      this.token = ''
    }
    if (token !== this.token) {
      await this.stop(epoch)
      // A recovered catalog may already have privacy enabled at VPN startup.
      if (token && (await vault.library()).privacy) return
    }
    if (!token || !current()) return
    this.token = token
    // Only while opted in, try the next VPN heartbeat before short flows disappear.
    this.next = Date.now() + 800
    const batch = await core<TrafficBatch>({ op: 'usage.take', epoch: epoch })
    if (batch.id === '0' || !current()) return
    const now = Date.now()
    this.owners.forEach((owner: Owner, key: string) => {
      if (owner.until <= now) this.owners.delete(key)
    })
    let lookups = 0
    for (const item of batch.entries) {
      if (!current()) return
      if (item.uid !== undefined) {
        item.app = this.uidLabel(item.uid)
        if (!item.app) item.reason = 'unmatched'
        continue
      }
      const key = item.flow
      if (!key) { item.reason = 'missing'; continue }
      const cached = this.owners.get(key)
      if (cached) {
        cached.until = now + 60000
        item.app = cached.app
        continue
      }
      if (!item.local || !item.remote || !item.port || !item.peer ||
        (item.protocol !== 'TCP' && item.protocol !== 'UDP')) {
        if (item.reason !== 'endpoint') item.reason = 'inactive'
        continue
      }
      if (lookups >= 32) { item.reason = 'budget'; continue }
      lookups++
      try {
        const uid = await connection.getConnectOwnerUid(item.protocol === 'TCP' ?
          connection.ProtocolType.PROTO_TYPE_TCP : connection.ProtocolType.PROTO_TYPE_UDP,
          { address: item.local, port: item.port, family: item.local.includes(':') ? 2 : 1 },
          { address: item.remote, port: item.peer, family: item.remote.includes(':') ? 2 : 1 })
        item.app = this.uidLabel(uid)
        if (!item.app) { item.reason = 'unmatched'; continue }
        if (this.owners.size < 512) {
          const owner = new Owner()
          owner.app = item.app
          owner.until = now + 60000
          this.owners.set(key, owner)
        }
      } catch { item.reason = 'lookup' }
    }
    if (await recordHistory(vault, token, epoch, batch, current)) {
      if (current()) await core<boolean>({ op: 'usage.ack', epoch: epoch, target: batch.id })
    } else if (current()) await this.stop(epoch)
  }

  private uidLabel(uid: number): string {
    return Number.isSafeInteger(uid) && uid >= 0 && uid <= 2147483647 ? 'UID ' + uid : ''
  }
}
