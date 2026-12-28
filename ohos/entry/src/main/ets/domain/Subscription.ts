import { Group, Profile, setSubscriptionName } from './State'
import { inferSubscriptionName, isLegacySubscriptionName } from './SubscriptionName'

export function validSubscriptionUrl(url: string): boolean {
  if (url.length <= 0 || url.length > 4096 || /[^\x21-\x7e]/.test(url)) return false
  // Keep the legacy FlClash contract. FTP is accepted as an import source,
  // while redirect handling in Import.ets only follows HTTP(S).
  return /^(?:https?|ftp):\/\/[a-zA-Z0-9.-]+(?::\d{1,5})?(?:[/?][^\s#]*)?$/i.test(url)
}

export const shareLinkSchemes: string[] = [
  'vmess', 'vless', 'trojan', 'ss', 'ssr', 'socks', 'socks5', 'socks5h',
  'hysteria', 'hysteria2', 'hy2', 'hysteria2+realm', 'hy2+realm', 'tuic',
  'anytls', 'mieru', 'mierus'
]

export const installLinkSchemes: string[] = ['clash', 'clashmeta', 'flclash']

export function isShareLink(value: string): boolean {
  const text = value.trim()
  const match = /^([a-z][a-z0-9+.-]*):\/\/([^\s]+)$/i.exec(text)
  return !!match && shareLinkSchemes.includes(match[1].toLowerCase())
}

export function installConfigUrl(value: string): string {
  const text = value.trim()
  const match = /^([a-z][a-z0-9+.-]*):\/\/install-config\?([^#]*)$/i.exec(text)
  if (!match || !installLinkSchemes.includes(match[1].toLowerCase())) return ''
  for (const part of match[2].split('&')) {
    const [key, ...rest] = part.split('=')
    if (key.toLowerCase() !== 'url' || rest.length === 0) continue
    try {
      const decoded = decodeURIComponent(rest.join('=').replace(/\+/g, '%20')).trim()
      return validSubscriptionUrl(decoded) || isShareLink(decoded) ? decoded : ''
    } catch { return '' }
  }
  return ''
}

export function identifySubscription(p: Profile, url: string, headerName: string, previous?: Profile): void {
  const manual = previous && (previous.manualName ?? !isLegacySubscriptionName(previous.name, previous.id))
  p.autoName = headerName || inferSubscriptionName({}, p.info.groups.map((g: Group) => g.name), url) ||
    previous?.autoName || '我的订阅'
  setSubscriptionName(p, manual && previous ? previous.name : '')
}
