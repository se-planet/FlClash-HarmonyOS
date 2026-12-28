// Show only the canonical authority. The path/query may contain a subscription token.
export function providerHost(value: string): string {
  if (value.length > 4096 || !value.startsWith('https://') || /[^\x21-\x7e]|[#\\]/.test(value)) return ''
  const authority = value.slice(8).split(/[/?]/)[0].toLowerCase()
  const host = authority.endsWith(':443') ? authority.slice(0, -4) : authority
  const labels = host.split('.')
  if (host.length > 253 || labels.length < 2 || !/^[a-z]{2,63}$/.test(labels[labels.length - 1])) return ''
  if (labels.some((part: string) => !/^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/.test(part))) return ''
  const privateZones = ['localhost', 'local', 'internal', 'intranet', 'lan', 'test', 'home', 'arpa', 'invalid', 'onion', 'example']
  return privateZones.includes(labels[labels.length - 1]) ? '' : host
}

// Only pin a numeric public IPv4 address. Do not let a second DNS lookup change it.
export function publicV4(value: string): boolean {
  const parts = value.split('.')
  if (parts.length !== 4 || parts.some((part: string) => !/^(0|[1-9]\d{0,2})$/.test(part) || Number(part) > 255)) return false
  const a = Number(parts[0])
  const b = Number(parts[1])
  const c = Number(parts[2])
  if (a === 0 || a === 10 || a === 127 || a >= 224) return false
  if (a === 100 && b >= 64 && b < 128) return false
  if (a === 169 && b === 254) return false
  if (a === 172 && b >= 16 && b < 32) return false
  if (a === 192 && (b === 168 || (b === 0 && (c === 0 || c === 2)) || (b === 88 && c === 99))) return false
  if (a === 198 && (b === 18 || b === 19 || (b === 51 && c === 100))) return false
  return !(a === 203 && b === 0 && c === 113)
}

export function providerAddress(addresses: string[]): string {
  const ipv4 = addresses.filter((item: string) => !item.includes(':'))
  return ipv4.length > 0 && ipv4.every((item: string) => publicV4(item)) ? ipv4[0] : ''
}
