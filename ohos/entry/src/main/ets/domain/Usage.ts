// Only cumulative counters enter the encrypted journal. No targets, nodes or application IDs.
export class UsageDay {
  day: string = ''
  up: number = 0
  down: number = 0
  direct?: number
  proxy?: number
}

export class UsageBook {
  days: UsageDay[] = []
  epoch: string = ''
  at: number = 0
  tx: number = 0
  rx: number = 0
  proxyTx?: number
  proxyRx?: number
}

function localDay(at: number): string {
  const d = new Date(at)
  return d.getFullYear() + '-' + (d.getMonth() + 1).toString().padStart(2, '0') + '-' + d.getDate().toString().padStart(2, '0')
}

function validCounter(part: number | undefined, total: number): boolean {
  return part !== undefined && Number.isSafeInteger(part) && part >= 0 && part <= total
}

function classified(total: number, proxy: number | undefined, last: number, prior: number | undefined,
  same: boolean): number {
  if (proxy === undefined || !validCounter(proxy, total)) return -1
  if (!same || total < last) return proxy
  if (prior === undefined || !validCounter(prior, last)) return -1
  const change = proxy - prior
  return change >= 0 && change <= total - last ? change : -1
}

// After a gap, attribute the unsplit difference to the day of the next valid receipt.
// Operation IDs can change while the VPN process (and its counters) stay alive.
export function addSample(book: UsageBook, epoch: string, at: number, tx: number, rx: number,
  proxyTx?: number, proxyRx?: number): boolean {
  if (!epoch || !Number.isSafeInteger(at) || at <= book.at || at > 8640000000000000 ||
    !Number.isSafeInteger(tx) || !Number.isSafeInteger(rx) || tx < 0 || rx < 0) return false
  const day = localDay(at)
  const same = epoch === book.epoch
  const up = same && tx >= book.tx ? tx - book.tx : tx
  const down = same && rx >= book.rx ? rx - book.rx : rx
  const pu = classified(tx, proxyTx, book.tx, book.proxyTx, same)
  const pd = classified(rx, proxyRx, book.rx, book.proxyRx, same)
  const nextTx = validCounter(proxyTx, tx) ? proxyTx : undefined
  const nextRx = validCounter(proxyRx, rx) ? proxyRx : undefined
  const changed = book.proxyTx !== nextTx || book.proxyRx !== nextRx
  book.proxyTx = nextTx
  book.proxyRx = nextRx
  book.at = at
  book.epoch = epoch
  book.tx = tx
  book.rx = rx
  const existing = book.days.find((v: UsageDay) => v.day === day)
  if (existing && !up && !down && same && !changed) return false
  const row = new UsageDay()
  row.day = day
  row.up = (existing?.up || 0) + up
  row.down = (existing?.down || 0) + down
  const known = (pu >= 0 ? up : 0) + (pd >= 0 ? down : 0)
  if (known || existing?.direct !== undefined || existing?.proxy !== undefined) {
    const proxy = Math.max(0, pu) + Math.max(0, pd)
    row.proxy = (existing?.proxy || 0) + proxy
    row.direct = (existing?.direct || 0) + known - proxy
  }
  book.days = book.days.filter((v: UsageDay) => v.day !== day).concat([row]).slice(-366)
  return true
}
