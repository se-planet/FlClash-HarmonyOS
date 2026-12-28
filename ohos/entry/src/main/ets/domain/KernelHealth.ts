import type { Intent, Receipt } from './State'

const windowMs = 10 * 60 * 1000
const cooldownMs = 30 * 60 * 1000

const titles: Record<string, string> = {
  boot: '候选版启动未完成，触发回退',
  probe: '离线自检失败',
  lostProbe: '离线自检中断',
  runtimeExit: '已连接的服务意外退出',
  tun: '挂接后隧道异常',
  worker: '内核任务失败',
  panic: '内核运行异常',
  cooldown: '触发自动降级，暂停候选版 30 分钟',
  hold: '已手动停用候选版',
  resume: '已取消手动停用'
}

export class KernelEvent {
  at: number
  code: string
  candidate: boolean
  constructor(at: number, code: string, candidate: boolean) {
    this.at = at
    this.code = code
    this.candidate = candidate
  }
}

export function eventTitle(row: KernelEvent): string {
  return (row.candidate ? '候选版 · ' : '稳定版 · ') + titles[row.code]
}

export function addEvent(h: KernelHealth, code: string, at: number, candidate: boolean = true): void {
  if (!Object.keys(titles).includes(code) || !Number.isSafeInteger(at) || at <= 0) throw new Error('kernel')
  h.events = [new KernelEvent(at, code, candidate)].concat(h.events || []).slice(0, 30)
}

export class KernelHealth {
  events: KernelEvent[] = []
  hold: boolean = false
  epoch: string = ''
  probe: string = ''
  armed: number = 0
  last: number = 0
  strikes: number = 0
  until: number = 0
}

export function checkedHealth(value: KernelHealth, now: number): KernelHealth {
  if (!value || typeof value.probe !== 'string' || typeof value.epoch !== 'string' ||
    ![value.epoch, value.probe].every((v: string) => v === '' || /^[a-f0-9]{32}$/.test(v)) ||
    ![value.armed, value.last, value.until, value.strikes].every((n: number) => Number.isSafeInteger(n) && n >= 0) ||
    value.strikes > 2 || !!value.probe !== !!value.armed) throw new Error('kernel')
  if (value.hold === undefined) value.hold = false
  if (value.events === undefined) value.events = []
  if (typeof value.hold !== 'boolean' || !Array.isArray(value.events) || value.events.length > 30 ||
    value.events.some((row: KernelEvent) => !row || !Number.isSafeInteger(row.at) || row.at <= 0 ||
      typeof row.candidate !== 'boolean' || !Object.keys(titles).includes(row.code) ||
      Object.keys(row).length !== 3)) throw new Error('kernel')
  if (value.until > now + cooldownMs) throw new Error('kernel')
  if (value.until && value.until <= now) value.until = 0
  if (!value.until && (now < value.last || now - value.last > windowMs)) {
    value.strikes = 0
    value.last = 0
  }
  return value
}

export function kernelStrike(h: KernelHealth, at: number, now: number, code: string = 'probe'): void {
  if (h.until > now || at < h.last || at <= 0 || at > now || now - at > windowMs) return
  addEvent(h, code, at)
  h.strikes = h.last && at - h.last <= windowMs ? 2 : 1
  h.last = at
  if (h.strikes === 2) {
    h.until = now + cooldownMs
    addEvent(h, 'cooldown', now)
  }
}

// Call only under the session lock with a matching durable release record.
export function accountTerminal(h: KernelHealth, c: Intent, r: Receipt, now: number): void {
  if (!c.epoch || h.epoch === c.epoch || c.epoch !== r.epoch || c.op !== r.op || c.seq !== r.seq ||
    !r.resourcesClosed || !r.serviceSettled || !['idle', 'failed'].includes(r.phase)) return
  h.epoch = c.epoch
  if (!Number.isSafeInteger(r.since) || !Number.isSafeInteger(r.at) || r.since <= 0 || r.at < r.since) return
  if (r.phase === 'failed' && c.action !== 'stop' && ['tun', 'worker', 'panic'].includes(r.primaryCause || r.reason)) {
    kernelStrike(h, r.at, now, r.primaryCause || r.reason)
  } else if (r.phase === 'idle' && c.action === 'stop' && !h.until) {
    h.last = 0
    h.strikes = 0
  }
}
