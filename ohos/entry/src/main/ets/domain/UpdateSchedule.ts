interface SubscriptionRef {
  id: string
  source: string
  payloadKey?: string
  updated: number
}

export class UpdateSchedule {
  id: string = ''
  boundAt?: number
  key: string = ''
  hours: number = 0
  failures: number = 0
  retry: number = 0
  review: boolean = false
}

export function scheduleFor(rows: UpdateSchedule[], p: SubscriptionRef): UpdateSchedule | undefined {
  if (p.source !== '订阅' || !p.payloadKey || !p.id) return undefined
  return rows.find((r: UpdateSchedule) => !!r && r.id === p.id && r.key === p.payloadKey &&
    (r.boundAt === undefined || r.boundAt === p.updated) && [6, 12, 24].includes(r.hours) && Number.isSafeInteger(r.failures) && r.failures >= 0 &&
    Number.isSafeInteger(r.retry) && r.retry >= 0 && typeof r.review === 'boolean')
}

export function reschedule(rows: UpdateSchedule[], p: SubscriptionRef, hours: number, failures: number = 0,
  now: number = 0, review: boolean = false): UpdateSchedule[] {
  const next = rows.filter((r: UpdateSchedule) => !!r && r.id !== p.id)
  if (!hours || !p.payloadKey || p.source !== '订阅') return next
  const row = new UpdateSchedule()
  row.id = p.id
  row.key = p.payloadKey
  row.hours = hours
  row.failures = Math.min(failures, 10)
  row.review = review
  if (failures) row.retry = now + Math.min(21600000, 300000 * Math.pow(2, row.failures - 1))
  return next.concat([row])
}

export function nextCheck(row: UpdateSchedule, updated: number): number {
  return Math.max(updated + row.hours * 3600000, row.retry)
}

export function dueUpdate<T extends SubscriptionRef>(rows: UpdateSchedule[], profiles: T[], now: number): T | undefined {
  return profiles.find((p: T) => {
    const row = scheduleFor(rows, p)
    return !!row && !row.review && now >= nextCheck(row, p.updated)
  })
}
