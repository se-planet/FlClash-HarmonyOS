import { Session } from './Session'
import { connection } from '@kit.NetworkKit'
import { Intent, Library, Profile, Receipt } from '../domain/State'
import { checkedPhysical, RestartPlan, validNetId } from './NetworkFacts'
import { Recovery } from './Recovery'
import { Vault } from '../storage/Vault'

// Remember one unambiguous physical path while the VPN is active. A VPN
// default, an SDK failure or a cold launch is never evidence of a switch.
async function physicalId(): Promise<number> {
  const nets = await connection.getAllNets()
  let id = 0
  if (nets.length > 128) return 0
  for (const net of nets) {
    if (!validNetId(net.netId)) return 0
    const types = (await connection.getNetCapabilities(net)).bearerTypes
    if (types.length !== 1) return 0
    if (types[0] === connection.NetBearType.BEARER_VPN) continue
    if (id || ![connection.NetBearType.BEARER_WIFI, connection.NetBearType.BEARER_CELLULAR,
      connection.NetBearType.BEARER_ETHERNET, connection.NetBearType.BEARER_BLUETOOTH].includes(types[0])) return 0
    id = net.netId
  }
  return id
}

export class NetworkRecovery {
  private recovery: Recovery
  private baseline: string = ''
  private physical: number = 0
  private generation: number = 0
  private finished: string = ''
  private running: boolean = false

  constructor(vault: Vault) { this.recovery = new Recovery(vault) }

  async arm(c: Intent, r: Receipt, p: Profile): Promise<void> {
    const key = c.epoch + ':' + r.netGen
    if (this.baseline !== key) {
      this.baseline = key
      this.physical = 0
      physicalId().then((id: number) => {
        if (this.baseline === key) this.physical = id
      }).catch(() => {})
    }
    await this.recovery.arm(c, r, p)
  }

  async cancel(): Promise<void> {
    this.generation++
    this.baseline = ''
    this.physical = 0
    await this.recovery.cancel()
  }

  async background(active: Receipt, signal: Receipt, session: Session, p: Profile, lib: Library,
    current: () => boolean, catalog: () => Promise<Library>): Promise<void> {
    const cause = signal.primaryCause || ''
    const age = Date.now() - signal.at
    if (!current() || this.running || !active.epoch || active.phase !== 'active' || !active.state.running ||
      active.epoch !== signal.epoch || active.op !== signal.op || active.seq !== signal.seq ||
      active.id !== p.id || active.revision !== p.info.revision || !signal.resourcesClosed ||
      !Number.isSafeInteger(age) || age < 0 || age > 120000 ||
      !['physicalGone', 'physicalSwitch', 'resolverChanged', 'network', 'networkRead'].includes(cause) ||
      !(signal.phase === 'stopping' && signal.reason === 'drained' ||
        signal.phase === 'failed' && signal.reason === cause)) return
    // The OS may retire the extension immediately after its drain checkpoint.
    for (let i = 0; i < 12 && current(); i++) {
      const state = await session.read(true)
      const c = session.command
      const r = session.receipt
      if (!current() || c.epoch !== active.epoch || c.op !== active.op || c.seq !== active.seq ||
        c.action === 'stop' || c.action === 'failed' || c.id !== p.id || c.revision !== p.info.revision ||
        r.epoch !== c.epoch || r.op !== c.op || r.seq !== c.seq || r.primaryCause !== cause) return
      if (state === 'failed') {
        if (!r.serviceSettled || !r.resourcesClosed || r.reason !== cause || r.state.running) return
        await this.resume(c, r, p, lib, current, catalog, async (safe: () => boolean) => {
          if (!safe()) throw new Error('expired')
          await session.issue('start', p, '', '', '', safe)
        })
        return
      }
      if (state !== 'unknown' && state !== 'stopping') return
      await new Promise<void>(resolve => { setTimeout(resolve, 1000) })
    }
  }

  async resume(c: Intent, r: Receipt, p: Profile, lib: Library, current: () => boolean,
    catalog: () => Promise<Library>, start: (valid: () => boolean) => Promise<void>): Promise<string> {
    if (this.running || !c.epoch || c.action === 'stop' || this.finished === c.epoch || !current()) return ''
    const generation = this.generation
    const valid = (): boolean => generation === this.generation && current()
    this.running = true
    try {
      if (!await this.recovery.pending(c, r, p) || !valid()) return ''
      const deadline = Date.now() + 120000
      let plan = new RestartPlan(r, p, lib)
      try {
        let net = 0
        // A newly reappearing default can precede a usable interface. Await
        // complete bearer evidence without holding Session's command lock.
        while (valid() && Date.now() < deadline) {
          try {
            net = (await checkedPhysical()).netId
            break
          } catch (error) {
            if ((error as Error).message === 'conflict') throw new Error('conflict')
            await new Promise<void>((resolve) => setTimeout(resolve, 1000))
          }
        }
        if (!valid()) return ''
        const changed = this.baseline.startsWith(c.epoch + ':') && this.physical > 0 && this.physical !== net
        if (!net || !await this.recovery.eligible(c, r, p, changed)) return 'manual'
        if (!valid()) return ''
        // A newly advertised WLAN may not yet have addresses or resolvers.
        // Retry only preflight on the same bearer, never a VPN launch.
        for (let attempt = 0; attempt < 5; attempt++) {
          await new Promise<void>((resolve) => setTimeout(resolve, 1800))
          if (!valid() || Date.now() >= deadline) return ''
          try {
            await checkedPhysical(net)
            await plan.arm()
            await new Promise<void>((resolve) => setTimeout(resolve, 1000))
            if (!valid()) return ''
            await checkedPhysical(net)
            await plan.verify()
            if (!plan.ready()) throw new Error('networkRead')
            break
          } catch (error) {
            const code = (error as Error).message
            if (attempt === 4 || !['networkRead', 'network', 'dns', 'resolverChanged'].includes(code)) return 'manual'
            plan.close()
            plan = new RestartPlan(r, p, lib)
          }
        }
        const safe = (): boolean => valid() && Date.now() < deadline && plan.ready() && plan.matches(lib, true)
        if (!safe() || !plan.matches(await catalog(), true) || !safe() ||
          !await this.recovery.claim(c, r, p, changed) || !safe()) return 'manual'
        await start(safe)
        return 'started'
      } finally {
        plan.close()
        if (valid()) this.finished = c.epoch
      }
    } catch {
      return valid() ? 'manual' : ''
    } finally {
      this.running = false
    }
  }
}
