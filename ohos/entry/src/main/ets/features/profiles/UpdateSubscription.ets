import { current, Details, editLibrary, favoriteTarget, Library, Payload, Profile, retainedPicks } from '../../domain/State'
import { identifySubscription } from '../../domain/Subscription'
import { assessUpdate } from '../../domain/UpdateRisk'
import { profileChanges } from '../../domain/ProfileChanges'
import { compareParameters, core, id, profileRequest, SanitizedSubscription } from '../../platform/Core'
import { download } from '../../platform/Import'

export class SubscriptionUpdate {
  baseline: Library
  data: Library
  item: Profile
  payload: Payload

  constructor(baseline: Library, data: Library, item: Profile, payload: Payload) {
    this.baseline = baseline
    this.data = data
    this.item = item
    this.payload = payload
  }
}

export async function prepareUpdate(source: Profile, original: Payload, latest: () => Library,
  backup: (data: Library, profile: Profile) => void): Promise<SubscriptionUpdate | undefined> {
  const remote = await download(original.url)
  const sanitized = await core<SanitizedSubscription>({ op: 'sanitize', text: remote.text })
  if (!Number.isSafeInteger(sanitized.nodeSkipCount) || sanitized.nodeSkipCount < 0) throw new Error('reply')
  const changed = sanitized.text !== original.text
  if (sanitized.nodeSkipCount > 0 && changed) return undefined
  const details = await core<Details>(profileRequest(sanitized.text, source.routing))
  const delta = changed ? await compareParameters(original.text, sanitized.text) : undefined
  const baseline = latest()
  const data = editLibrary(baseline, source.id)
  const item = current(data.profiles, source.id, source.info.revision)
  if (!item || item.source !== '订阅' || item.payloadKey !== source.payloadKey || item.updated !== source.updated ||
    JSON.stringify(item.routing) !== JSON.stringify(source.routing)) throw new Error('expired')
  const payload = new Payload()
  payload.url = original.url
  payload.text = sanitized.text
  if (changed || details.revision !== item.info.revision) backup(data, item)
  if (changed) item.payloadKey = id()
  item.info = details
  item.updated = Date.now()
  item.usage = remote.usage
  identifySubscription(item, payload.url, remote.title, item)
  const picks = item.picks
  const favorites = item.favorites.length
  item.favorites = item.favorites.filter((n: string) => favoriteTarget(item, n))
  item.picks = retainedPicks(details, item.picks, item.mode)
  if (favorites !== item.favorites.length || Object.keys(picks).some((key: string) => picks[key] !== item.picks[key])) {
    throw new Error('selectionLoss')
  }
  if (changed && assessUpdate(source, item, profileChanges(source, item), false, sanitized.nodeSkipCount, delta).high) {
    throw new Error('subscriptionReview')
  }
  return new SubscriptionUpdate(baseline, data, item, payload)
}
