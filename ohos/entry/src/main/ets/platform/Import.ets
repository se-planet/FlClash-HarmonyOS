import { util } from '@kit.ArkTS'
import { fileIo as fs, picker } from '@kit.CoreFileKit'
import { http } from '@kit.NetworkKit'
import { inferSubscriptionName } from '../domain/SubscriptionName'
import { quotaInfo } from '../domain/State'
import { core } from './Core'

/** Import input categories. The original input is kept only in memory and is never logged. */
export type ImportSourceType = 'url' | 'clashInstallLink' | 'qr' | 'file' | 'clipboard' | 'text'

export class ImportSource {
  type: ImportSourceType = 'text'
  originalInput: string = ''
  constructor(type: ImportSourceType = 'text', originalInput: string = '') {
    this.type = type
    this.originalInput = originalInput
  }
}

export class ImportCandidate {
  sourceType: ImportSourceType = 'text'
  originalInput: string = ''
  subscriptionUrl?: string
  subscriptionUrls: string[] = []
  batchText: string = ''
  configText?: string
  nodeLinks: string[] = []
  titleHint?: string
  metadata: Record<string, string> = {}
  warnings: string[] = []
}

// Kept in sync with the Android client shareLinkSchemes list.
export const shareLinkSchemes: string[] = [
  'vmess', 'vless', 'trojan', 'ss', 'ssr', 'socks', 'socks5', 'socks5h',
  'hysteria', 'hysteria2', 'hy2', 'hysteria2+realm', 'hy2+realm', 'tuic',
  'anytls', 'mieru', 'mierus'
]

const installSchemes: string[] = ['clash', 'clashmeta', 'flclash']
const webSchemes: string[] = ['http', 'https', 'ftp']

function schemeOf(value: string): string {
  const match = /^([a-z][a-z0-9+.-]*):\/\//i.exec(value.trim())
  return match ? match[1].toLowerCase() : ''
}

function isShareLink(value: string): boolean {
  const scheme = schemeOf(value)
  return !!scheme && shareLinkSchemes.includes(scheme) && !/[\r\n]/.test(value)
}

function authorityOf(value: string): string {
  const match = /^[a-z][a-z0-9+.-]*:\/\/([^/?#]+)/i.exec(value.trim())
  if (!match) return ''
  const authority = match[1]
  const at = authority.lastIndexOf('@')
  return at >= 0 ? authority.slice(at + 1) : authority
}

// HarmonyOS http does not consistently turn URL userinfo into an
// Authorization header. Preserve the legacy client behavior by creating
// Basic credentials per request. The header is derived only in memory and is
// never included in logs or persisted metadata.
function basicAuthHeader(value: string): string {
  const match = /^[a-z][a-z0-9+.-]*:\/\/([^/?#]+)/i.exec(value.trim())
  if (!match) return ''
  const at = match[1].lastIndexOf('@')
  if (at <= 0) return ''
  const userInfo = match[1].slice(0, at)
  const parts = userInfo.split(':')
  try {
    const decoded = parts.map((part: string) => decodeURIComponent(part)).join(':')
    const bytes = new util.TextEncoder().encodeInto(decoded)
    return 'Basic ' + bytesToBase64(bytes)
  } catch { return '' }
}

function withoutUserInfo(value: string): string {
  const match = /^([a-z][a-z0-9+.-]*:\/\/)([^/?#]+)(.*)$/i.exec(value.trim())
  if (!match) return value
  const at = match[2].lastIndexOf('@')
  return at >= 0 ? match[1] + match[2].slice(at + 1) + match[3] : value
}

function hostOf(value: string): string {
  let authority = authorityOf(value)
  if (!authority) return ''
  if (authority.startsWith('[')) {
    const end = authority.indexOf(']')
    return end >= 0 ? authority.slice(1, end) : ''
  }
  const colon = authority.indexOf(':')
  return colon >= 0 ? authority.slice(0, colon) : authority
}

function isWebLink(value: string): boolean {
  const scheme = schemeOf(value)
  return webSchemes.includes(scheme) && !!hostOf(value) && !/[\r\n\s]/.test(value)
}

function isPrivateHost(host: string): boolean {
  let h = host.trim().toLowerCase().replace(/^\[|\]$/g, '')
  while (h.endsWith('.')) h = h.slice(0, -1)
  if (!h || h === 'localhost' || h === 'local' || h.endsWith('.localhost') || h.endsWith('.local') ||
    h.endsWith('.lan') || h.endsWith('.internal') || h.endsWith('.home')) return true
  if (h.includes('%')) return true
  // Avoid legacy integer/hex IPv4 spellings that can resolve to loopback or
  // other private ranges while looking like an ordinary hostname.
  if (/^(?:0x[0-9a-f]+|\d+)$/.test(h)) return true
  if (h.includes(':')) {
    // Reject IPv6 loopback, unspecified, ULA, link-local, multicast and
    // IPv4-mapped private addresses before any network request is made.
    if (h === '::' || h === '::1' || h === '0:0:0:0:0:0:0:1') return true
    const first = Number.parseInt(h.split(':')[0] || '0', 16)
    if (!Number.isFinite(first) || first === 0 || first >= 0xff00 ||
      (first >= 0xfc00 && first <= 0xfdff) || (first >= 0xfe80 && first <= 0xfebf)) return true
    const mapped = /(?:^|:)ffff:(\d+\.\d+\.\d+\.\d+)$/.exec(h)
    if (mapped) return isPrivateHost(mapped[1])
    return false
  }
  const parts = h.split('.')
  if (parts.length !== 4 || parts.some((part: string) => !/^\d+$/.test(part))) return false
  const n = parts.map((part: string) => Number(part))
  if (n.some((part: number) => part < 0 || part > 255)) return true
  return n[0] === 0 || n[0] === 10 || n[0] === 127 || n[0] === 169 && n[1] === 254 ||
    n[0] === 192 && n[1] === 168 || n[0] === 172 && n[1] >= 16 && n[1] <= 31 ||
    n[0] === 100 && n[1] >= 64 && n[1] <= 127
}

function safeHttpUrl(value: string): boolean {
  if (!isWebLink(value)) return false
  const scheme = schemeOf(value)
  if (scheme !== 'http' && scheme !== 'https') return false
  const authority = authorityOf(value)
  const fields = /^(\[[0-9A-Fa-f:.]+\]|[a-zA-Z0-9.-]+)(?::([0-9]{1,5}))?$/.exec(authority)
  if (!fields || /[\\\u0000-\u001F\u007F]/.test(value)) return false
  if (fields[2] && (Number(fields[2]) < 1 || Number(fields[2]) > 65535)) return false
  const host = hostOf(value)
  if (/^(?:0x[\da-f]+|\d+)(?:\.(?:0x[\da-f]+|\d+)){0,3}\.?$/i.test(host) &&
    !/^(?:0|[1-9]\d{0,2})(?:\.(?:0|[1-9]\d{0,2})){3}\.?$/.test(host)) return false
  return !isPrivateHost(host)
}

function queryValue(url: string, key: string): string {
  const mark = url.indexOf('?')
  if (mark < 0) return ''
  const query = url.slice(mark + 1).split('#')[0]
  let found = false
  let result = ''
  for (const item of query.split('&')) {
    const pair = item.split('=')
    if (pair.length < 2) continue
    try {
      if (decodeURIComponent(pair[0].replace(/\+/g, ' ')) === key) {
        if (found) return ''
        found = true
        result = decodeURIComponent(pair.slice(1).join('=').replace(/\+/g, ' '))
        if (/[\u0000-\u001F\u007F\u202A-\u202E\u2066-\u2069]/.test(result)) return ''
      }
    } catch { return '' }
  }
  return result.trim()
}

/** Convert clash://install-config?url=... links to the actual HTTP(S) subscription. */
export function installConfigUrl(value: string): string {
  const text = value.trim()
  const scheme = schemeOf(text)
  if (!installSchemes.includes(scheme)) return ''
  if (!/^[a-z]+:\/\/install-config\?/i.test(text)) return ''
  const url = queryValue(text, 'url')
  // Keep node share links in the same classifier.  The caller will route
  // them to Concord instead of attempting an HTTP download.
  return (safeHttpUrl(url) || isShareLink(url)) ? url : ''
}

function likelyYaml(value: string): boolean {
  return /(^|\n)\s*(proxies|proxy-groups|proxy-providers|rule-providers|rules|mixed-port|redir-port|socks-port|mode|dns|tun|log-level)\s*:/i.test(value)
}

function extractLines(value: string): string[] {
  const out: string[] = []
  const token = /[a-z][a-z0-9+.-]{0,31}:\/\/[^\s"'<>]+/gi
  for (const raw of value.split(/\r\n?|\n/)) {
    const line = raw.trim()
    if (!line) continue
    const matches = line.match(token) || []
    if (!matches.length) out.push(line)
    for (const match of matches) {
      out.push(line === match ? match : match.replace(/[\]),.;}>]+$/g, ''))
    }
  }
  return out
}

/**
 * Classify a QR/file/clipboard/custom text input without downloading or decoding nodes.
 * Node links are returned for the Concord core to decode. HTTP(S) links are returned for
 * the network importer. A mixed text input stays one candidate so the preview can explain
 * every recognized item before the Journal transaction is committed.
 */
export function recognizeImport(input: string, source: ImportSource = new ImportSource()): ImportCandidate {
  const candidate = new ImportCandidate()
  candidate.sourceType = source.type
  candidate.originalInput = source.originalInput || input
  const text = input.trim()
  if (!text) {
    candidate.warnings.push('empty')
    return candidate
  }
  const yamlInput = likelyYaml(text)
  const lines: string[] = yamlInput ? [] : extractLines(text)
  const nodes = new Set<string>()
  const subscriptions = new Set<string>()
  const unsupported = new Set<string>()
  const entries: string[] = []
  for (const line of lines) {
    const install = installConfigUrl(line)
    const value = install || line
    const scheme = schemeOf(value)
    if (!scheme) continue
    entries.push(value)
    if (install) candidate.metadata.installScheme = schemeOf(line)
    if (isShareLink(value)) nodes.add(value)
    else if (safeHttpUrl(value)) subscriptions.add(value)
    else if (installSchemes.includes(scheme) || shareLinkSchemes.includes(scheme)) candidate.warnings.push('link-parse')
    else if (scheme === 'http' || scheme === 'https') candidate.warnings.push('unsafe-url')
    else unsupported.add(scheme)
  }
  candidate.subscriptionUrls = Array.from(subscriptions)
  candidate.subscriptionUrl = candidate.subscriptionUrls[0]
  candidate.nodeLinks = Array.from(nodes)
  if (unsupported.size) candidate.warnings.push('unsupported:' + Array.from(unsupported).join(','))
  if (entries.length === 0) candidate.configText = text
  if ((subscriptions.size > 0 && entries.length > 1) || (nodes.size > 0 && candidate.warnings.length > 0)) {
    candidate.batchText = entries.join('\n')
    candidate.metadata.batchCount = String(subscriptions.size + (nodes.size ? 1 : 0))
  }
  candidate.metadata.lineCount = String(lines.length)
  candidate.metadata.hasSubscription = candidate.subscriptionUrl ? 'true' : 'false'
  candidate.metadata.subscriptionCount = String(candidate.subscriptionUrls.length)
  candidate.metadata.hasNodes = candidate.nodeLinks.length ? 'true' : 'false'
  candidate.metadata.hasConfig = candidate.configText ? 'true' : 'false'
  if (!candidate.subscriptionUrl && !candidate.configText && !candidate.nodeLinks.length) candidate.warnings.push('unrecognized')
  return candidate
}

export function classifyImport(input: string, sourceType: ImportSourceType = 'text'): ImportCandidate {
  return recognizeImport(input, new ImportSource(sourceType, input))
}

export function sample(alt: boolean): string {
  const a = alt ? '青山' : '海岸'
  return 'proxies:\n  - { name: ' + a + ' 01, type: socks5, server: 192.0.2.1, port: 1080 }\n' +
    '  - { name: ' + a + ' 02, type: http, server: 192.0.2.2, port: 8080 }\n' +
    'proxy-groups:\n  - { name: 默认出口, type: select, proxies: [' + a + ' 01, ' + a + ' 02, DIRECT] }\n' +
    '  - { name: 媒体, type: select, proxies: [默认出口, ' + a + ' 02] }\n' +
    'rules:\n  - DOMAIN-SUFFIX,example.org,媒体\n  - MATCH,默认出口\n'
}

export async function localFile(): Promise<string> {
  const p = new picker.DocumentViewPicker()
  let opt = new picker.DocumentSelectOptions()
  opt.maxSelectNumber = 1
  // Keep the common YAML/TXT filters while allowing content-based import of other files.
  opt.fileSuffixFilters = ['YAML|.yaml,.yml,.txt', '所有文件|.*']
  const files = await p.select(opt)
  if (files.length === 0) return ''
  const f = await fs.open(files[0], fs.OpenMode.READ_ONLY)
  try {
    const length = (await fs.stat(f.fd)).size
    if (length <= 0 || length > 2097152) throw new Error('size')
    const buf = new ArrayBuffer(length)
    if (await fs.read(f.fd, buf) !== length) throw new Error('size')
    return util.TextDecoder.create('utf-8', { fatal: true }).decodeToString(new Uint8Array(buf))
  } finally {
    await fs.close(f)
  }
}

export class Download {
  title: string = ''
  text: string = ''
  usage: string = ''
  finalUrl: string = ''
  redirects: number = 0
}

/** Detect the two encodings used by providers that omit Content-Encoding. */
export function compressionKind(bytes: Uint8Array): string {
  if (bytes.length >= 2 && bytes[0] === 0x1f && bytes[1] === 0x8b) return 'gzip'
  if (bytes.length >= 2 && (bytes[0] & 0x0f) === 8 &&
    ((bytes[0] << 8 | bytes[1]) % 31) === 0) return 'zlib'
  return ''
}

function bytesToBase64(bytes: Uint8Array): string {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  const chunks: string[] = []
  for (let index = 0; index < bytes.length; index += 3) {
    const first = bytes[index]
    const second = index + 1 < bytes.length ? bytes[index + 1] : 0
    const third = index + 2 < bytes.length ? bytes[index + 2] : 0
    chunks.push(alphabet.charAt(first >> 2))
    chunks.push(alphabet.charAt(((first & 3) << 4) | (second >> 4)))
    chunks.push(index + 1 < bytes.length ? alphabet.charAt(((second & 15) << 2) | (third >> 6)) : '=')
    chunks.push(index + 2 < bytes.length ? alphabet.charAt(third & 63) : '=')
  }
  return chunks.join('')
}

async function decodeSubscriptionBody(buffer: ArrayBuffer): Promise<string> {
  let bytes = new Uint8Array(buffer)
  const kind = compressionKind(bytes)
  if (kind) {
    // Rust owns the bounded gzip/zlib decoder. Keeping binary as base64 here
    // avoids lossy string conversion before decompression.
    const codec = new util.Base64Helper()
    const encoded = await core<string>({ op: 'inflate', data: await codec.encodeToString(bytes) })
    bytes = await codec.decode(encoded)
  }
  if (!bytes.length) throw new Error('encoding')
  if (bytes.length > 2097152) throw new Error('size')
  try {
    return util.TextDecoder.create('utf-8', { fatal: true }).decodeToString(bytes)
  } catch { throw new Error('encoding') }
}

function headerValue(headers: Record<string, string>, name: string): string {
  const expected = name.toLowerCase()
  for (const key of Object.keys(headers)) if (key.toLowerCase() === expected) return String(headers[key] || '')
  return ''
}

function normalizePath(path: string): string {
  const trailing = path.endsWith('/')
  const stack: string[] = []
  for (const part of path.split('/')) {
    if (!part || part === '.') continue
    if (part === '..') { if (stack.length) stack.pop(); continue }
    stack.push(part)
  }
  const result = '/' + stack.join('/')
  return trailing && result !== '/' ? result + '/' : result
}

function resolveUrl(location: string, base: string): string {
  const target = location.trim()
  if (/^https?:\/\//i.test(target)) return target
  if (!target || /^[a-z][a-z0-9+.-]*:/i.test(target)) return ''
  const baseMatch = /^(https?):\/\/([^/?#]+)([^?#]*)?/i.exec(base)
  if (!baseMatch) return ''
  const prefix = baseMatch[1].toLowerCase() + '://' + baseMatch[2]
  if (target.startsWith('//')) return baseMatch[1].toLowerCase() + ':' + target
  if (target.startsWith('/')) return prefix + target
  const path = baseMatch[3] || '/'
  if (target.startsWith('?') || target.startsWith('#')) return prefix + path + target
  const slash = path.lastIndexOf('/')
  const suffix = /^([^?#]*)([?#].*)?$/.exec(target)
  if (!suffix) return ''
  return prefix + normalizePath(path.slice(0, slash + 1) + suffix[1]) + (suffix[2] || '')
}

/** Download an HTTP(S) subscription with bounded, policy-checked redirects. */
export async function download(url: string): Promise<Download> {
  if (!safeHttpUrl(url)) throw new Error('url')
  const client = http.createHttp()
  let current = url
  let redirects = 0
  try {
    while (true) {
      const requestHeaders: Record<string, string> = {
        'User-Agent': 'FlClash/0.9.6 HarmonyOS', 'Accept-Encoding': 'gzip, deflate'
      }
      const authorization = basicAuthHeader(current)
      if (authorization) requestHeaders.Authorization = authorization
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET, expectDataType: http.HttpDataType.ARRAY_BUFFER, maxRedirects: 0,
        usingCache: false, maxLimit: 2097152, connectTimeout: 8000, readTimeout: 15000,
        header: requestHeaders
      }
      // Send credentials via the header only. Avoid handing a URL containing
      // userinfo to the platform request layer, which may expose it in traces.
      const response = await client.request(withoutUserInfo(current), options)
      if ([301, 302, 303, 307, 308].includes(response.responseCode)) {
        if (redirects >= 3) throw new Error('redirect')
        const location = headerValue(response.header as Record<string, string>, 'location').trim()
        if (!location) throw new Error('redirect')
        const target = resolveUrl(location, current)
        if (!safeHttpUrl(target) || (schemeOf(current) === 'https' && schemeOf(target) !== 'https')) {
          throw new Error('redirectPolicy')
        }
        current = target
        redirects++
        continue
      }
      if (response.responseCode !== 200) throw new Error('http')
      if (!(response.result instanceof ArrayBuffer) || response.result.byteLength === 0) throw new Error('encoding')
      const data = new Download()
      data.text = await decodeSubscriptionBody(response.result as ArrayBuffer)
      const headers = response.header as Record<string, string>
      const quota = headerValue(headers, 'subscription-userinfo')
      data.usage = quotaInfo(quota)
      data.title = inferSubscriptionName(headers, [], current)
      data.finalUrl = withoutUserInfo(current)
      data.redirects = redirects
      return data
    }
  } catch (err) {
    const code = (err as Error).message
    if (['url', 'redirect', 'redirectPolicy', 'http', 'encoding', 'size'].includes(code)) throw new Error(code)
    throw new Error('download')
  } finally {
    client.destroy()
  }
}
