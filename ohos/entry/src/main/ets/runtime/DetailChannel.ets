import { LocalPage } from '../platform/LocalPage'
import { id } from '../platform/Core'
import { Flow, Snapshot, Watch } from '../domain/Dashboard'

// The LocalPage channel has now been exercised on the MatePad Mini API 26
// device.  Keep detailed flow and probe results enabled so node latency,
// site probes and connection-management actions are usable in production.
export const DETAIL_TESTED: boolean = true
const LEASE: number = 4000
const KEY: RegExp = /^[a-f0-9]{32}$/

class Page {
  version: number = 1
  token: string = ''
  epoch: string = ''
  op: string = ''
  at: number = 0
  offset: number = 0
  pageId: string = ''
  gap: string = ''
  nextOffset: number = -1
  pageVersion: number = 0
  historyCount: number = 0
  tracked: number = 0
  omitted: number = 0
  flows: Flow[] = []
  history: Flow[] = []
}

function current(at: number, now: number): boolean {
  return Number.isSafeInteger(at) && at > 0 && at <= now && now - at < LEASE
}

function safeLimited(r: Flow): boolean {
  if (r.limited === undefined || r.limited === false) return !r.id.startsWith('limited-')
  return r.limited === true && /^limited-[1-9][0-9]{0,19}$/.test(r.id) &&
    !r.host && !r.ip && !r.source && !r.chain && !r.network && !r.exit && !r.rule && !r.payload &&
    r.start === 0 && r.end === 0 && r.upload === 0 && r.download === 0 && r.port === 0 && r.line === 0 && r.failed === false
}

function rows(list: Flow[], limit: number): boolean {
  return Array.isArray(list) && list.length <= limit && list.every((r: Flow) => !!r &&
    typeof r.id === 'string' && r.id.length > 0 && r.id.length <= 32 && typeof r.host === 'string' &&
    typeof r.ip === 'string' && typeof r.source === 'string' && typeof r.chain === 'string' &&
    typeof r.network === 'string' && typeof r.rule === 'string' && typeof r.payload === 'string' &&
    (r.exit === undefined || typeof r.exit === 'string') && Number.isFinite(r.start) && Number.isFinite(r.end) &&
    Number.isSafeInteger(r.upload) && r.upload >= 0 && Number.isSafeInteger(r.download) && r.download >= 0 &&
    Number.isSafeInteger(r.port) && r.port >= 0 && r.port <= 65535 && Number.isSafeInteger(r.line) && r.line >= 0 &&
    typeof r.failed === 'boolean' && safeLimited(r))
}

function valid(page: Page, token: string, now: number): boolean {
  return !!page && page.version === 1 && page.token === token && KEY.test(token) && KEY.test(page.pageId) &&
    !!page.epoch && !!page.op && Array.isArray(page.flows) && Array.isArray(page.history) && current(page.at, now) && ['size', 'resync', ''].includes(page.gap) &&
    Number.isSafeInteger(page.offset) && page.offset >= 0 && page.offset < 1120 &&
    Number.isSafeInteger(page.tracked) && page.tracked >= 0 && page.tracked <= 1000 &&
    Number.isSafeInteger(page.historyCount) && page.historyCount >= 0 && page.historyCount <= 120 &&
    Number.isSafeInteger(page.pageVersion) && (page.pageVersion > 0 ||
      (page.pageVersion === 0 && page.gap === 'resync' && page.flows.length + page.history.length === 0)) &&
    Number.isSafeInteger(page.omitted) && page.omitted >= 0 &&
    (page.nextOffset === -1 || (Number.isSafeInteger(page.nextOffset) && page.nextOffset > page.offset &&
      page.nextOffset <= page.offset + 100 && page.nextOffset < page.tracked + page.historyCount)) &&
    rows(page.flows, 100) && rows(page.history, 100) && page.flows.length + page.history.length <= 100
}

export function detailAllowed(w: Watch, now: number): boolean {
  return DETAIL_TESTED && w.details === true && KEY.test(w.detailToken) && current(w.at, now) &&
    Number.isSafeInteger(w.offset) && w.offset >= 0 && w.offset < 1120 && Number.isSafeInteger(w.pageVersion) &&
    (w.offset === 0 ? w.pageVersion === 0 : w.pageVersion > 0)
}

export async function deliver(dir: string, w: Watch, sample: Snapshot): Promise<boolean> {
  const now = Date.now()
  if (!detailAllowed(w, now) || !sample.details || sample.version !== 1 || sample.epoch !== w.epoch ||
    sample.op !== w.op || sample.offset !== w.offset) return false
  const page = new Page()
  page.token = w.detailToken
  page.epoch = w.epoch
  page.op = w.op
  page.pageId = id()
  page.at = sample.at
  page.offset = w.offset
  page.flows = sample.flows
  page.history = sample.history
  page.nextOffset = sample.nextOffset
  page.gap = sample.gap
  page.tracked = sample.tracked
  page.pageVersion = sample.pageVersion
  page.historyCount = sample.historyCount
  page.omitted = sample.omitted
  if (!valid(page, w.detailToken, now) || (w.offset && page.pageVersion && page.pageVersion !== w.pageVersion)) return false
  if (!await LocalPage.send(dir, w.detailToken, JSON.stringify(page))) return false
  sample.pageId = page.pageId
  return true
}

export class DetailInbox {
  private socket: LocalPage = new LocalPage()
  private key: string = ''
  private generation: number = 0
  private newest: number = 0
  private offset: number = 0

  async open(dir: string, watch: Watch, offset: number): Promise<string> {
    if (!DETAIL_TESTED || !watch.epoch || !watch.op || !Number.isSafeInteger(offset) || offset < 0 || offset >= 1120) {
      this.close()
      return ''
    }
    this.offset = offset
    if (this.key) {
      if (await this.socket.renew()) return this.key
      this.close()
      return ''
    }
    const generation = ++this.generation
    const token = id()
    const ready = await this.socket.listen(dir, token)
    if (!ready || generation !== this.generation) return ''
    this.key = token
    return token
  }

  async merge(sample: Snapshot, w: Watch): Promise<boolean> {
    const generation = this.generation
    if (!KEY.test(sample.pageId) || !detailAllowed(w, Date.now()) || this.key !== w.detailToken) return false
    const page = await this.socket.take<Page>(sample.pageId)
    const now = Date.now()
    if (!page || generation !== this.generation || page.at <= this.newest || page.offset !== this.offset) return false
    if (page.at !== sample.at || page.pageId !== sample.pageId || page.offset !== w.offset ||
      (page.offset > 0 && page.pageVersion > 0 && page.pageVersion !== w.pageVersion) ||
      page.epoch !== sample.epoch || page.op !== sample.op || w.epoch !== sample.epoch || w.op !== sample.op ||
      !detailAllowed(w, now) || this.key !== w.detailToken || !valid(page, this.key, now)) return false
    this.newest = page.at
    sample.details = true
    sample.offset = page.offset
    sample.flows = page.flows
    sample.history = page.history
    sample.nextOffset = page.nextOffset
    sample.gap = page.gap
    sample.tracked = page.tracked
    sample.pageVersion = page.pageVersion
    sample.historyCount = page.historyCount
    sample.omitted = page.omitted
    return true
  }

  close(): void {
    this.generation++
    this.socket.close()
    this.key = ''
    this.newest = 0
    this.offset = 0
  }
}
