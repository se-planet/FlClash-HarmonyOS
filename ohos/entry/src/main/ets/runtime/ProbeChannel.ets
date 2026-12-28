import { LocalPage } from '../platform/LocalPage'
import { id } from '../platform/Core'
import { Layout, Watch, ProbeWatch, ProbeReply, ProbeItem, Snapshot } from '../domain/Dashboard'
import { DETAIL_TESTED } from './DetailChannel'

const KEY: RegExp = /^[a-f0-9]{32}$/

class Message {
  epoch: string = ''
  op: string = ''
  token: string = ''
  replyId: string = ''
  at: number = 0
  result: ProbeReply = new ProbeReply()
}

function same(a: Watch, b: Watch): boolean {
  return a.epoch === b.epoch && a.op === b.op && a.token === b.token && a.kind === b.kind &&
    a.until === b.until && a.until > Date.now() && KEY.test(a.token)
}

function valid(result: ProbeReply, kind: string): boolean {
  return !!result && typeof result.done === 'boolean' && Array.isArray(result.items) && result.items.length <= (kind === 'delay' ? Layout.nodeBatchSize : 4) &&
    result.items.every((v: ProbeItem) => !!v && typeof v.name === 'string' && v.name.length <= 4096 &&
      typeof v.status === 'string' && v.status.length <= 40 && Number.isFinite(v.delay) &&
      typeof v.region === 'string' && v.region.length <= 64)
}

export function summaryWatch(w: ProbeWatch): ProbeWatch {
  const next = new ProbeWatch()
  next.epoch = w.epoch
  next.op = w.op
  next.at = w.at
  next.details = w.details
  next.detailToken = w.detailToken
  next.offset = w.offset
  next.pageVersion = w.pageVersion
  next.kind = w.kind
  next.token = w.token
  next.until = w.until
  if (w.kind === 'delay') next.nodeTimeoutMs = w.nodeTimeoutMs
  return next
}

export async function obtain(dir: string, w: ProbeWatch): Promise<ProbeWatch> {
  if (!DETAIL_TESTED || !KEY.test(w.token)) throw new Error('channel')
  const text = await LocalPage.request(dir, w.token)
  if (!text) throw new Error('channel')
  const command = JSON.parse(text) as ProbeWatch
  if (!command || !same(w, command) || !Array.isArray(command.names) || command.names.length > (w.kind === 'delay' ? Layout.nodeBatchSize : 4) ||
    command.names.some((v: string) => typeof v !== 'string' || !v || v.length > 4096) ||
    (w.kind !== 'disconnect' && !command.names.length) || typeof command.url !== 'string' || command.url.length > 4096 ||
    typeof command.node !== 'string' || command.node.length > 4096 || typeof command.target !== 'string' ||
    command.target.length > 128) throw new Error('input')
  const next = summaryWatch(w)
  next.names = command.names
  next.node = command.node
  next.url = command.url
  next.target = command.target
  return next
}

export async function sendReply(dir: string, sample: Snapshot, result: ProbeReply, kind: string = ''): Promise<boolean> {
  if (!DETAIL_TESTED || !KEY.test(sample.token) || !valid(result, kind)) return false
  const message = new Message()
  message.epoch = sample.epoch
  message.op = sample.op
  message.token = sample.token
  message.at = sample.at
  message.replyId = id()
  message.result = result
  if (!await LocalPage.send(dir, sample.token, JSON.stringify(message))) return false
  sample.replyId = message.replyId
  return true
}

export class ProbeInbox {
  private socket: LocalPage = new LocalPage()
  private token: string = ''
  private generation: number = 0

  async open(dir: string, w: ProbeWatch): Promise<boolean> {
    if (!DETAIL_TESTED || !KEY.test(w.token)) return false
    if (this.token === w.token) return this.socket.renew()
    this.close()
    const generation = this.generation
    if (!Number.isSafeInteger(w.until) || w.until <= Date.now()) return false
    const ready = await this.socket.listen(dir, w.token, JSON.stringify(w), w.until)
    if (!ready || generation !== this.generation) return false
    this.token = w.token
    return true
  }

  async merge(sample: Snapshot, w: Watch): Promise<boolean> {
    const generation = this.generation
    if (!DETAIL_TESTED || !KEY.test(sample.replyId) || w.token !== this.token || sample.token !== w.token ||
      Date.now() >= w.until) return false
    const v = await this.socket.take<Message>(sample.replyId)
    const now = Date.now()
    if (!v || generation !== this.generation || sample.replyId !== v.replyId || v.token !== this.token ||
      w.token !== v.token || sample.token !== w.token || sample.epoch !== v.epoch || sample.op !== v.op ||
      w.epoch !== v.epoch || w.op !== v.op || sample.at !== v.at || now >= w.until ||
      v.at > now || now - v.at >= 6500 || !valid(v.result, w.kind)) return false
    sample.result = v.result
    return true
  }

  close(): void {
    this.generation++
    this.socket.close()
    this.token = ''
  }
}
