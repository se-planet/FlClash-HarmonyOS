// The cross-process files are for leases and aggregate counters. The request
// parameters, probe results and connection rows travel over the live channel.
const ID: RegExp = /^[a-f0-9]{32}$/
const WATCH_NUMBERS: string[] = ['at', 'offset', 'until', 'nodeTimeoutMs', 'pageVersion']
const SAMPLE_NUMBERS: string[] = ['at', 'version', 'offset', 'up', 'down', 'tx', 'rx', 'proxyTx', 'proxyRx', 'count',
  'rss', 'rssAt', 'tracked', 'omitted', 'nextOffset']

function emptyReply(value: Object): boolean {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return false
  const reply = value as Record<string, Object>
  const items = reply['items']
  return Object.keys(reply).length === 2 && typeof reply['done'] === 'boolean' && Array.isArray(items) && items.length === 0
}

export function exchangeSummary(name: string, row: Record<string, Object>): boolean {
  if (!row || typeof row !== 'object' || Array.isArray(row) || (name !== 'watch' && name !== 'monitor')) return false
  const epoch = row['epoch']
  const op = row['op']
  if (typeof epoch !== 'string' || typeof op !== 'string' || !ID.test(epoch) || !ID.test(op) ||
    !Number.isSafeInteger(row['at'])) return false
  const watch = name === 'watch'
  for (const key of Object.keys(row)) {
    const value = row[key]
    if (key === 'epoch' || key === 'op') continue
    if (key === 'details' && typeof value === 'boolean') continue
    if ((watch ? WATCH_NUMBERS : SAMPLE_NUMBERS).includes(key) && Number.isSafeInteger(value)) continue
    if (watch) {
      if (key === 'names' && Array.isArray(value) && value.length === 0) continue
      if (value === '' && ['node', 'target', 'url'].includes(key)) continue
      if (key === 'kind' && typeof value === 'string' &&
        ['', 'delay', 'site', 'service', 'disconnect', 'cancel'].includes(value)) continue
    } else {
      if ((key === 'pageVersion' || key === 'historyCount') && value === 0) continue
      if (['flows', 'history'].includes(key) && Array.isArray(value) && value.length === 0) continue
      if (key === 'result' && emptyReply(value)) continue
      if (key === 'gap' && typeof value === 'string' && ['', 'resync', 'privacy', 'size', 'channel'].includes(value)) continue
      if (key === 'error' && typeof value === 'string' &&
        ['', 'input', 'timeout', 'expired', 'reply', 'channel', 'unsupported', 'busy'].includes(value)) continue
    }
    if ((key === 'token' || (watch ? key === 'detailToken' : key === 'pageId' || key === 'replyId')) &&
      typeof value === 'string' && (value === '' || ID.test(value))) continue
    return false
  }
  return true
}
