import { Vault } from './Vault'
import { id } from '../platform/Core'
import { TrafficHistory, TrafficBatch, mergeHistory, pruneHistory } from '../domain/TrafficHistory'

const gate = 'traffic-opt-in'
const file = 'traffic-history'

export class HistoryView {
  enabled: boolean = false
  book: TrafficHistory = new TrafficHistory()
}

export async function historyToken(vault: Vault): Promise<string> {
  const token = await vault.read<string>(gate, '')
  if (token !== '' && !/^[a-f0-9]{32}$/.test(token)) throw new Error('store')
  return token
}

export async function changeHistory(vault: Vault, enabled: boolean, clear: boolean = false): Promise<void> {
  await vault.withStoreLock<void>('usage', async () => {
    if (enabled && !clear && (await vault.library()).privacy) throw new Error('privacy')
    // Rotate before removal so a late VPN write cannot recreate cleared rows.
    await vault.save(gate, enabled && !clear ? id() : '')
    if (clear) await vault.save(file, new TrafficHistory())
  })
}

export async function readHistory(vault: Vault): Promise<HistoryView> {
  return vault.withStoreLock<HistoryView>('usage', async () => {
    const view = new HistoryView()
    view.enabled = !!await historyToken(vault)
    view.book = await vault.read<TrafficHistory>(file, new TrafficHistory())
    if (pruneHistory(view.book, Date.now())) await vault.save(file, view.book)
    return view
  })
}

export async function recordHistory(vault: Vault, token: string, epoch: string, batch: TrafficBatch,
  current: () => boolean): Promise<boolean> {
  return vault.withStoreLock<boolean>('usage', async () => {
    if (!token || await historyToken(vault) !== token || !current()) return false
    const book = await vault.read<TrafficHistory>(file, new TrafficHistory())
    if (mergeHistory(book, epoch, batch, Date.now())) await vault.save(file, book, async () => current())
    return true
  })
}
