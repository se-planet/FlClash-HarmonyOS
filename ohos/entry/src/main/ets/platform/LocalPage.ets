import { core, releasePage } from './Core'

const MAX_PAGE: number = 256 * 1024
const KEY: RegExp = /^[a-f0-9]{32}$/
const LEASE: number = 4000

export class LocalPage {
  private token: string = ''
  private generation: number = 0
  private since: number = 0
  private until: number = 0

  async listen(dir: string, token: string, offer: string = '', until: number = 0): Promise<boolean> {
    this.close()
    const generation = this.generation
    const now = Date.now()
    if (!KEY.test(token) || (until && until <= now)) return false
    const leaseMs = until ? Math.min(until - now, LEASE) : LEASE
    try {
      const ok = await core<boolean>({ op: 'page.listen', dir: dir, detailToken: token, text: offer, leaseMs: leaseMs })
      if (!ok) return false
      if (generation !== this.generation || Date.now() >= now + leaseMs || Date.now() < now) {
        releasePage(token)
        return false
      }
      this.token = token
      this.since = now
      this.until = until
      return true
    } catch { return false }
  }

  async renew(): Promise<boolean> {
    const now = Date.now()
    const token = this.token
    if (!token || now < this.since || now >= this.since + LEASE || (this.until && now >= this.until)) return false
    if (now < this.since + 1000) return true
    const leaseMs = this.until ? Math.min(this.until - now, LEASE) : LEASE
    const generation = this.generation
    try {
      if (!await core<boolean>({ op: 'page.renew', detailToken: token, leaseMs: leaseMs }) ||
        generation !== this.generation || Date.now() < now || Date.now() >= now + leaseMs) return false
      this.since = now
      return true
    } catch { return false }
  }

  async take<T>(key: string = ''): Promise<T | undefined> {
    const generation = this.generation
    const now = Date.now()
    if (!this.token || now < this.since || now >= this.since + LEASE || (this.until && now >= this.until)) return undefined
    try {
      const value = await core<T>({ op: 'page.take', detailToken: this.token, key: key })
      if (generation === this.generation && Date.now() >= this.since && Date.now() < this.since + LEASE &&
        (!this.until || Date.now() < this.until)) return value
    } catch {}
    return undefined
  }

  close(): void {
    this.generation++
    const token = this.token
    this.token = ''
    this.since = 0
    this.until = 0
    if (token) {
      try { releasePage(token) } catch {}
    }
  }

  static async send(dir: string, token: string, text: string): Promise<boolean> {
    return await LocalPage.exchange(dir, token, text) === 'ok'
  }

  static async request(dir: string, token: string): Promise<string> {
    return LocalPage.exchange(dir, token, '?')
  }

  private static async exchange(dir: string, token: string, text: string): Promise<string> {
    if (!text || text.length > MAX_PAGE || !KEY.test(token)) return ''
    try {
      return await core<string>({ op: 'page.exchange', dir: dir, detailToken: token, text: text })
    } catch { return '' }
  }
}
