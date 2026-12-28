import { Vault } from '../storage/Vault'
import { Intent, Receipt, Profile, phase, sessionProblem } from '../domain/State'

// A short-lived witness of an observed active session, never a launch command.
// Vault encrypts this record separately from the profile journal. No URL, node
// or credential is needed. Session.issue still checks release and VPN ownership.
const KEY = 'recovery-intent'
const LIFETIME = 24 * 60 * 60 * 1000
const COOLDOWN = 60 * 1000

class Witness {
  epoch: string = ''
  id: string = ''
  revision: string = ''
  at: number = 0
  consumed: boolean = false
  claimedAt: number = 0
}

function validProfile(c: Intent, p: Profile): boolean {
  if (!p.id || p.source === '示例' || !p.info.revision || p.id !== c.id || p.info.revision !== c.revision) return false
  // quotaInfo stores only a UTC date. On that day require manual confirmation.
  if (!p.usage || !p.usage.includes('到期')) return true
  const date = /(\d{4}-\d{2}-\d{2}) 到期$/.exec(p.usage)
  return !!date && date[1] > new Date(Date.now()).toISOString().slice(0, 10)
}

export class Recovery {
  private vault: Vault
  private seen: string = ''
  private renewed: number = 0
  private cancelled: string = ''
  private generation: number = 0

  constructor(vault: Vault) { this.vault = vault }

  private async read(): Promise<Witness> {
    return this.vault.read<Witness>(KEY, new Witness())
  }

  async arm(c: Intent, r: Receipt, p: Profile): Promise<void> {
    const now = Date.now()
    if (!c.epoch || c.epoch === this.cancelled || !validProfile(c, p) ||
      phase(c, r, now) !== 'active' || r.reason || r.primaryCause) return
    if (this.seen === c.epoch && now >= this.renewed && now - this.renewed < LIFETIME / 2) return
    const generation = this.generation
    try {
      await this.vault.withStoreLock<void>('session', async () => {
        const previous = await this.read()
        if (generation !== this.generation || (previous.epoch === c.epoch && previous.consumed)) return
        const current = async (): Promise<boolean> => {
          const latest = await this.vault.command()
          return generation === this.generation && latest.epoch === c.epoch &&
            latest.op === c.op && latest.seq === c.seq && latest.action === c.action
        }
        if (!await current()) return
        const mark = new Witness()
        mark.epoch = c.epoch
        mark.id = c.id
        mark.revision = c.revision
        mark.at = now
        mark.claimedAt = previous.claimedAt
        await this.vault.save(KEY, mark, current)
        if (generation === this.generation) {
          this.seen = c.epoch
          this.renewed = now
        }
      })
    } catch {
      // Losing this optional record must not fail a working VPN.
    }
  }

  async cancel(): Promise<void> {
    this.generation++
    const seen = this.seen
    this.cancelled = seen || this.cancelled
    this.seen = ''
    this.renewed = 0
    try {
      await this.vault.withStoreLock<void>('session', async () => {
        const mark = await this.read()
        if (!mark.epoch || (seen && mark.epoch !== seen) || mark.consumed) return
        mark.consumed = true
        await this.vault.save(KEY, mark)
      })
    } catch {
      // An explicit stop command independently invalidates its old epoch.
    }
  }

  private matches(mark: Witness, c: Intent, r: Receipt, p: Profile): boolean {
    const now = Date.now()
    if (!c.epoch || c.epoch === this.cancelled || c.action === 'stop' || phase(c, r, now) !== 'failed' ||
      !validProfile(c, p) || mark.epoch !== c.epoch || mark.id !== c.id || mark.revision !== c.revision ||
      mark.consumed !== false || !Number.isSafeInteger(mark.at) || mark.at <= 0 ||
      now < mark.at || now - mark.at > LIFETIME || (r.epoch && r.epoch !== c.epoch) ||
      r.primaryCause === 'revoked' || r.reason === 'revoked') return false
    return ['physicalGone', 'physicalSwitch', 'resolverChanged', 'networkRead', 'network', 'interrupted']
      .includes(sessionProblem('failed', c, r, ''))
  }

  private automatic(mark: Witness, c: Intent, r: Receipt, p: Profile, changed: boolean): boolean {
    if (!this.matches(mark, c, r, p) || !Number.isSafeInteger(mark.claimedAt) ||
      mark.claimedAt < 0 || (mark.claimedAt > 0 && Date.now() - mark.claimedAt < COOLDOWN)) return false
    // A dormant record can offer a manual reconnect, but must not bring up
    // yesterday's VPN merely because the app was opened again.
    const ended = c.action === 'failed' ? c.at : r.at
    const age = Date.now() - ended
    if (!Number.isSafeInteger(ended) || ended <= 0 || age < -1000 || age > 5 * 60 * 1000) return false
    // Never infer a network loss from a cold process restart or force-stop.
    return ['physicalGone', 'physicalSwitch', 'resolverChanged'].includes(sessionProblem('failed', c, r, '')) ||
      (changed && this.seen === c.epoch)
  }

  async pending(c: Intent, r: Receipt, p: Profile): Promise<boolean> {
    try { return this.matches(await this.read(), c, r, p) } catch { return false }
  }

  async eligible(c: Intent, r: Receipt, p: Profile, networkChanged: boolean): Promise<boolean> {
    try { return this.automatic(await this.read(), c, r, p, networkChanged) } catch { return false }
  }

  async claim(c: Intent, r: Receipt, p: Profile, networkChanged: boolean): Promise<boolean> {
    const generation = this.generation
    try {
      return await this.vault.withStoreLock<boolean>('session', async () => {
        const mark = await this.read()
        const latest = await this.vault.command()
        const receipt = await this.vault.receipt()
        if (generation !== this.generation || latest.epoch !== c.epoch || latest.op !== c.op ||
          latest.seq !== c.seq || latest.action !== c.action || !this.automatic(mark, c, r, p, networkChanged) ||
          !this.automatic(mark, latest, receipt, p, networkChanged)) return false
        mark.claimedAt = Date.now()
        mark.consumed = true
        await this.vault.save(KEY, mark, async () => generation === this.generation)
        return generation === this.generation
      })
    } catch { return false }
  }
}
