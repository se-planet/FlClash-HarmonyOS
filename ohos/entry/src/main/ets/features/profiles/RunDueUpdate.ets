import { Library, Payload, Profile } from '../../domain/State'
import { UpdateSchedule, dueUpdate, scheduleFor, reschedule } from '../../domain/UpdateSchedule'
import { prepareUpdate, SubscriptionUpdate } from './UpdateSubscription'

export interface UpdateJob {
  rows: UpdateSchedule[]
  allowed: () => boolean
  latest: () => Library
  read: (p: Profile) => Promise<Payload>
  backup: (data: Library, p: Profile) => void
  work: (task: () => Promise<void>) => Promise<void>
  save: (next: UpdateSchedule[]) => Promise<void>
  commit: (update: SubscriptionUpdate) => Promise<void>
  notify: (message: string) => void
}

export async function runDueUpdate(job: UpdateJob): Promise<void> {
  const rows = job.rows
  const p = dueUpdate(rows, job.latest().profiles, Date.now())
  if (!p) return
  const rule = scheduleFor(rows, p)
  if (!rule) return
  try {
    const original = await job.read(p)
    if (!job.allowed()) return
    const update = await prepareUpdate(p, original, job.latest, job.backup)
    if (!job.allowed()) return
    await job.work(async () => {
      if (!update || update.item.info.nodes.length === 0 ||
        Object.keys(p.picks).some((g: string) => update.item.picks[g] !== p.picks[g])) {
        await job.save(reschedule(rows, p, rule.hours, 0, 0, true))
        job.notify('订阅变化需要确认，已保留原版本。请单独检查更新。')
        return
      }
      if (update.baseline !== job.latest()) throw new Error('expired')
      try {
        await job.commit(update)
      } catch {
        await job.save(reschedule(rows, p, rule.hours, rule.failures + 1, Date.now()))
        return
      }
    })
  } catch (error) {
    if (job.allowed()) await job.work(async () => {
      const reason = (error as Error).message
      if (reason === 'selectionLoss' || reason === 'subscriptionReview') {
        await job.save(reschedule(rows, p, rule.hours, 0, 0, true))
        job.notify(reason === 'subscriptionReview' ? '高风险变更，已暂停自动更新。请单独检查更新。' : '选择或收藏将失效，已暂停自动更新。请单独检查更新。')
        return
      }
      await job.save(reschedule(rows, p, rule.hours, rule.failures + 1, Date.now()))
    })
  }
}
