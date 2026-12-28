import { Intent, Receipt, SessionQuery, resourcesReleased } from '../domain/State'
import type { ReleaseRecord } from '../storage/ReleaseStore'

export async function authorizationHint(current: string, expected: string, _allowed: boolean,
  read: () => Promise<string>): Promise<void> {
  if (current && current === expected) await read()
}

export function sameIntent(a: Intent, b: Intent): boolean {
  return a.epoch === b.epoch && a.op === b.op && a.action === b.action && a.seq === b.seq &&
    a.attemptId === b.attemptId && a.id === b.id && a.revision === b.revision && a.at === b.at &&
    a.mode === b.mode && a.group === b.group && a.node === b.node && a.failure === b.failure &&
    a.requestRejected === b.requestRejected
}

export function sameReceipt(a: Receipt, b: Receipt): boolean {
  return a.epoch === b.epoch && a.receiptVersion === b.receiptVersion && JSON.stringify(a) === JSON.stringify(b)
}

export function currentQuery(query: SessionQuery, c: Intent, now: number): boolean {
  return !!c.epoch && !!c.op && c.epoch === query.epoch && c.op === query.op && c.seq === query.seq &&
    Number.isSafeInteger(c.seq) && c.seq > 0 && ['start', 'mode', 'pick', 'delay'].includes(c.action) &&
    Number.isSafeInteger(query.issuedAt) && query.issuedAt > 0 && now >= query.issuedAt && now - query.issuedAt <= 12000 &&
    Number.isSafeInteger(query.lastReceiptVersion) && query.lastReceiptVersion >= 0 &&
    typeof query.queryId === 'string' && /^[a-f0-9]{32}$/.test(query.queryId)
}

function terminalReceipt(r: Receipt): boolean {
  return r.resourcesClosed === true && r.serviceSettled === true && r.state?.running === false &&
    resourcesReleased(r.resources) && ['idle', 'failed'].includes(r.phase)
}

export function retiredReceipt(r: Receipt, record: ReleaseRecord | null): boolean {
  return !!r.epoch && !!r.op && !!record && record.basis === 'terminal' && record.originEpoch === r.epoch &&
    record.cutoffSeq === r.seq && record.lastReceiptVersion === r.receiptVersion && record.disposition === r.phase &&
    terminalReceipt(r)
}

function laterAttemptCommand(previous: Intent, next: Intent): boolean {
  if (!previous.epoch || !previous.attemptId || previous.epoch !== next.epoch ||
    previous.attemptId !== next.attemptId || previous.id !== next.id || previous.revision !== next.revision ||
    !next.op || previous.op === next.op || !Number.isSafeInteger(previous.seq) || previous.seq < 1 ||
    !Number.isSafeInteger(next.seq) || next.seq <= previous.seq || ['stop', 'failed'].includes(previous.action)) return false
  return ['mode', 'pick', 'delay', 'stop'].includes(next.action)
}

export function followsIntent(previous: Intent, next: Intent): boolean {
  return laterAttemptCommand(previous, next) && (next.action === 'stop' || next.seq === previous.seq + 1)
}

export function emptyReceipt(r: Receipt): boolean {
  return JSON.stringify(r) === JSON.stringify(new Receipt())
}

export function terminalBasis(c: Intent, r: Receipt): string {
  if (!c.epoch || !c.op || !Number.isSafeInteger(c.seq) || c.seq < 1) return ''
  if (r.epoch !== c.epoch) {
    if (r.epoch ? !terminalReceipt(r) : !emptyReceipt(r)) return ''
    return c.action === 'failed' && c.requestRejected === true ? 'noResource' : ''
  }
  if (r.op !== c.op || r.seq !== c.seq || !Number.isSafeInteger(r.receiptVersion) || r.receiptVersion < 1 ||
    !terminalReceipt(r)) return ''
  return 'terminal'
}

export function released(c: Intent, r: Receipt, record: ReleaseRecord | null): boolean {
  if (!c.epoch) return !record && JSON.stringify(c) === JSON.stringify(new Intent()) && emptyReceipt(r)
  const basis = terminalBasis(c, r)
  return !!basis && !!record && record.basis === basis && record.originEpoch === c.epoch &&
    record.cutoffSeq === c.seq && record.lastReceiptVersion === (r.epoch === c.epoch ? r.receiptVersion : 0) &&
    record.disposition === (basis === 'terminal' ? r.phase : 'failed')
}

export function canReplace(c: Intent, r: Receipt, expected: Intent, action: string): boolean {
  if (action === 'stop') {
    return !!c.epoch && (sameIntent(c, expected) || laterAttemptCommand(expected, c)) &&
      !terminalBasis(c, r) && c.action !== 'failed'
  }
  if (!sameIntent(c, expected)) return false
  if (action === 'start') return true
  return ['mode', 'pick', 'delay'].includes(action) && !!c.epoch && c.epoch === r.epoch &&
    c.seq === r.seq && c.op === r.op && r.phase === 'active' && r.state.running
}

export function definitiveRejection(code: number): boolean {
  return [401, 16000001, 16000002, 16000006, 16000008].includes(code)
}
