import type { Intent } from '../domain/State'
import type { JournalStorage, StoreLease } from './CommitJournal'

export class ReleaseRecord {
  originEpoch: string = ''
  cutoffSeq: number = 0
  lastReceiptVersion: number = 0
  queryId: string = ''
  basis: string = ''
  evidenceVersion: number = 0
  observedAt: number = 0
  disposition: string = ''
}

function validId(id: string): boolean {
  return typeof id === 'string' && /^[a-f0-9]{32}$/.test(id)
}

function checked(record: ReleaseRecord, epoch: string): ReleaseRecord {
  if (!record || !validId(epoch) || record.originEpoch !== epoch || !validId(record.queryId) ||
    !Number.isSafeInteger(record.cutoffSeq) || record.cutoffSeq < 1 ||
    !Number.isSafeInteger(record.evidenceVersion) || record.evidenceVersion < 1 ||
    !Number.isSafeInteger(record.lastReceiptVersion) || record.lastReceiptVersion < 0 ||
    !Number.isSafeInteger(record.observedAt) || record.observedAt < 1 ||
    !['terminal', 'noResource', 'noOwner', 'noVpn'].includes(record.basis) ||
    (record.basis === 'terminal' && record.lastReceiptVersion === 0) ||
    (record.basis === 'noResource' && (record.lastReceiptVersion !== 0 || record.disposition !== 'failed')) ||
    !['idle', 'failed'].includes(record.disposition) || Object.keys(record).length !== 8) throw new Error('release')
  return Object.assign(new ReleaseRecord(), record)
}

function same(a: ReleaseRecord, b: ReleaseRecord): boolean {
  return a.originEpoch === b.originEpoch && a.cutoffSeq === b.cutoffSeq && a.lastReceiptVersion === b.lastReceiptVersion &&
    a.queryId === b.queryId && a.basis === b.basis && a.evidenceVersion === b.evidenceVersion &&
    a.observedAt === b.observedAt && a.disposition === b.disposition
}

export class Admission {
  version: number = 1
  start: Intent
  claimed: boolean

  constructor(start: Intent, claimed: boolean) {
    this.start = start
    this.claimed = claimed
  }
}

function checkedAdmission(value: Admission): Admission {
  const start = value?.start
  if (!value || value.version !== 1 || Object.keys(value).length !== 3 || typeof value.claimed !== 'boolean' ||
    !start || start.action !== 'start' || start.seq !== 1 || !validId(start.epoch) || !validId(start.op) ||
    !validId(start.attemptId) || !start.id || !start.revision || !Number.isSafeInteger(start.at) || start.at < 1) {
    throw new Error('sessionEvidence')
  }
  return value
}

export class ReleaseStore {
  private readonly store: JournalStorage

  constructor(store: JournalStorage) {
    this.store = store
  }

  async admission(): Promise<Admission | undefined> {
    const mark = await this.store.read<Admission | undefined>('v2-admission', undefined)
    return mark === undefined ? undefined : checkedAdmission(mark)
  }

  async prepare(start: Intent, previous: Intent, lease: StoreLease, current: () => Promise<boolean>): Promise<void> {
    const mark = await this.admission()
    const previousRelease = previous.epoch ? await this.read(previous.epoch) : null
    const noResourceRecovery = previous.action === 'failed' && previous.requestRejected === true &&
      mark?.claimed === true && mark.start.epoch === previous.epoch &&
      mark.start.attemptId === previous.attemptId && mark.start.id === previous.id &&
      mark.start.revision === previous.revision && previousRelease?.basis === 'noResource'
    if (mark?.start.epoch === start.epoch || (mark?.claimed && !noResourceRecovery &&
      (mark.start.epoch !== previous.epoch || mark.start.attemptId !== previous.attemptId ||
      mark.start.id !== previous.id || mark.start.revision !== previous.revision || previousRelease?.basis !== 'terminal'))) {
      throw new Error('expired')
    }
    await this.mark(start, false, lease, current)
  }

  async claim(start: Intent, lease: StoreLease, current: () => Promise<boolean>): Promise<boolean> {
    const mark = await this.admission()
    if (!mark || mark.claimed || JSON.stringify(mark.start) !== JSON.stringify(start) || !await current()) return false
    await this.mark(start, true, lease, current)
    return true
  }

  private async mark(start: Intent, claimed: boolean, lease: StoreLease, current: () => Promise<boolean>): Promise<void> {
    const next = checkedAdmission(new Admission(start, claimed))
    await this.store.save('v2-admission', next, current, lease)
    if (JSON.stringify(await this.admission()) !== JSON.stringify(next) || !await current()) throw new Error('expired')
  }

  async read(epoch: string): Promise<ReleaseRecord | null> {
    if (!validId(epoch)) throw new Error('release')
    const record = await this.store.read<ReleaseRecord | undefined>('v2-release-' + epoch, undefined)
    return record === undefined ? null : checked(record, epoch)
  }

  async commit(record: ReleaseRecord, isCurrent: () => Promise<boolean>): Promise<ReleaseRecord> {
    const next = checked(record, record.originEpoch)
    return this.store.withStoreLock<ReleaseRecord>('release', async (lease: StoreLease) => {
      const prior = await this.read(next.originEpoch)
      if (!await isCurrent()) throw new Error('expired')
      if (!prior || !same(prior, next)) {
        if (prior && (next.evidenceVersion <= prior.evidenceVersion || next.cutoffSeq < prior.cutoffSeq ||
          next.lastReceiptVersion < prior.lastReceiptVersion || next.queryId === prior.queryId)) {
          throw new Error('expired')
        }
        await this.store.save('v2-release-' + next.originEpoch, next, isCurrent, lease)
      }
      const saved = await this.read(next.originEpoch)
      if (!saved || !same(saved, next) || !await isCurrent()) throw new Error('release')
      return saved
    })
  }
}
