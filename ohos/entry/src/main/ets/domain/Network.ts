// Must match the inherited TUN endpoints in tools/harmony/host/src/network.rs.
export class TunnelLink {
  family: number = 1
  address: string = '172.19.0.1'
  prefix: number = 30
  dns: string = '172.19.0.2'
}

export function tunnelLinks(ipv6: boolean): TunnelLink[] {
  const links = [new TunnelLink()]
  if (ipv6) {
    const v6: TunnelLink = { family: 2, address: 'fdfe:dcba:9876::1', prefix: 126, dns: 'fdfe:dcba:9876::2' }
    links.push(v6)
  }
  return links
}

export class TunnelRoute {
  family: number = 1
  destination: string = '0.0.0.0'
  prefix: number = 0
  gateway: string = ''
}

export function tunnelRoutes(ipv6: boolean): TunnelRoute[] {
  // Huawei's HarmonyOS routing guidance uses one explicit full default route
  // for internal VPN mode. The empty gateway is resolved to vpn-tun.
  const routes = [new TunnelRoute()]
  if (ipv6) {
    routes.push({ family: 2, destination: '::', prefix: 0, gateway: '' })
  }
  return routes
}

function dnsV4(value: string): string {
  const parts = value.split('.')
  if (parts.length !== 4 || parts.some((v: string) => !/^(0|[1-9]\d{0,2})$/.test(v) || Number(v) > 255)) return ''
  const first = Number(parts[0])
  if (!first || first === 127 || first >= 224 || value.startsWith('169.254.') ||
    (value.startsWith('172.19.0.') && Number(parts[3]) <= 3)) return ''
  return value
}

function dnsV6(value: string): string {
  // Accept full or compressed IPv6 literals, never ports, scoped or IPv4-mapped addresses.
  const halves = value.split('::')
  if (halves.length > 2) return ''
  const head = halves[0] ? halves[0].split(':') : []
  const tail = halves[1] ? halves[1].split(':') : []
  const gap = 8 - head.length - tail.length
  if (halves.length === 1 ? gap !== 0 : gap < 1) return ''
  for (let i = 0; i < gap; i++) head.push('0')
  const groups = head.concat(tail)
  if (groups.some((v: string) => !/^[0-9a-f]{1,4}$/i.test(v))) return ''
  const words = groups.map((v: string) => Number.parseInt(v, 16))
  if (words[0] >= 0xff00 || (words[0] >= 0xfe80 && words[0] < 0xfec0)) return ''
  if (words.slice(0, 5).every((v: number) => v === 0) && (words[5] === 0 || words[5] === 0xffff)) return ''
  if (words[0] === 0xfdfe && words[1] === 0xdcba && words[2] === 0x9876 &&
    words.slice(3, 7).every((v: number) => v === 0) && words[7] <= 3) return ''
  // Keep equivalent spellings from creating duplicate resolver requests.
  const hex = words.map((v: number) => v.toString(16))
  let start = -1
  let length = 1
  let run = 0
  for (let i = 0; i < hex.length; i++) {
    run = hex[i] === '0' ? run + 1 : 0
    if (run > length) { start = i + 1 - run; length = run }
  }
  return start < 0 ? hex.join(':') : hex.slice(0, start).join(':') + '::' + hex.slice(start + length).join(':')
}

function addresses(input: string[], ipv6: boolean, strict: boolean): string[] {
  const result: string[] = []
  for (const value of input) {
    const ip = value.includes(':') ? (ipv6 ? dnsV6(value) : '') : dnsV4(value)
    if (!ip && strict) throw new Error('dnsInput')
    if (ip && !result.includes(ip)) result.push(ip)
  }
  if (strict && (!result.length || result.length > 4)) throw new Error('dnsInput')
  return result
}

export function customResolvers(text: string, ipv6: boolean): string[] {
  if (text.length > 512) throw new Error('dnsInput')
  return addresses(text.trim().split(/[\s,，;；]+/).filter((v: string) => !!v), ipv6, true)
}

export function resolverSockets(system: string[], custom: string[], ipv6: boolean): string[] {
  // A bad override must never quietly fall back to a different resolver.
  const servers = custom.length ? addresses(custom, ipv6, true) : addresses(system, ipv6, false)
  if (!servers.length) throw new Error('dns')
  return servers.map((ip: string) => ip.includes(':') ? '[' + ip + ']:53' : ip + ':53')
}
