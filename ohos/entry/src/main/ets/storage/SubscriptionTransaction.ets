import { Library, Profile, Payload } from '../domain/State'
import { UpdateSchedule, scheduleFor, reschedule } from '../domain/UpdateSchedule'
import { Vault } from './Vault'

export interface RefreshResult {
  library: Library
  rows: UpdateSchedule[]
}

function matchingRows(rows: UpdateSchedule[], library: Library): UpdateSchedule[] {
  const result: UpdateSchedule[] = []
  for (const p of library.profiles) {
    const rule = scheduleFor(rows, p)
    if (rule) result.push(rule)
  }
  return result
}

export async function readSchedules(vault: Vault, library: Library): Promise<UpdateSchedule[]> {
  const rows = await vault.read<UpdateSchedule[]>('refreshSchedules', [])
  if (!Array.isArray(rows)) throw new Error('scheduleWrite')
  return matchingRows(rows, library)
}

function policy(rows: UpdateSchedule[]): string {
  return JSON.stringify(rows.map((r: UpdateSchedule) => [r.id, r.key, r.hours, r.failures, r.retry, r.review]))
}

async function checkRows(vault: Vault, before: Library, expected: UpdateSchedule[]): Promise<UpdateSchedule[]> {
  const rows = await readSchedules(vault, before)
  if (policy(rows) !== policy(matchingRows(expected, before)) ||
    JSON.stringify(await vault.library()) !== JSON.stringify(before)) throw new Error('expired')
  return rows
}

export async function writeSchedules(vault: Vault, before: Library, expected: UpdateSchedule[],
  rows: UpdateSchedule[]): Promise<UpdateSchedule[]> {
  return vault.withStoreLock<UpdateSchedule[]>('schedule', async () => {
    await checkRows(vault, before, expected)
    const active = matchingRows(rows, before)
    await vault.save('refreshSchedules', active)
    return active
  })
}

export async function commitRefresh(vault: Vault, before: Library, expected: UpdateSchedule[],
  next: Library, item: Profile, payload: Payload): Promise<RefreshResult> {
  return vault.withStoreLock<RefreshResult>('schedule', async () => {
    const rows = await checkRows(vault, before, expected)
    const prior = before.profiles.find((p: Profile) => p.id === item.id)
    if (!prior || item.source !== '订阅' || !payload.url) throw new Error('expired')
    const rule = scheduleFor(rows, prior)
    let staged = rows
    const library = await vault.commitLibrary(next, item, payload, before, async (draft: Library) => {
      if (!rule) return
      const target = draft.profiles.find((p: Profile) => p.id === item.id)
      if (!target || !target.payloadKey || target.updated <= prior.updated) throw new Error('expired')
      const original = await vault.payload(prior)
      if (original.url !== payload.url) {
        if (prior.payloadKey === target.payloadKey) throw new Error('expired')
        return
      }
      const replacement = reschedule([], target, rule.hours)[0]
      replacement.boundAt = target.updated
      const previous = JSON.parse(JSON.stringify(rule)) as UpdateSchedule
      previous.boundAt = prior.updated
      // Use the journal-assigned source key, not the preview key. Either head must match after interruption.
      staged = rows.filter((r: UpdateSchedule) => r.id !== item.id).concat([previous, replacement])
      await vault.save('refreshSchedules', staged)
      const written = await vault.read<UpdateSchedule[]>('refreshSchedules', [])
      if (JSON.stringify(written) !== JSON.stringify(staged)) throw new Error('scheduleWrite')
    })
    return { library: library, rows: matchingRows(staged, library) }
  })
}
