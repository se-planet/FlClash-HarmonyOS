// Treat provider metadata as untrusted. Empty means the caller should keep its existing fallback.
function header(headers: Record<string, string>, key: string): string {
  const keys = Object.keys(headers).filter((k: string) => k.toLowerCase() === key)
  if (keys.length !== 1) return ''
  const value = headers[keys[0]]
  if (typeof value !== 'string' || value.length > 2048 ||
    /[\x00-\x1f\x7f-\x9f\u200b-\u200f\u202a-\u202e\u2060-\u206f\ufeff]/.test(value)) return ''
  return value.trim()
}

function decode(value: string): string {
  try { return decodeURIComponent(value) } catch { return '' }
}

// Decode both padded and unpadded UTF-8 without depending on a browser or platform codec.
function base64Title(value: string): string {
  if (!/^[a-zA-Z0-9+/_-]+={0,2}$/.test(value) || (value.includes('=') && value.length % 4 !== 0)) return ''
  const data = value.replace(/=+$/, '').replace(/-/g, '+').replace(/_/g, '/')
  if (data.length % 4 === 1) return ''
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  let bits = 0
  let carry = 0
  let bytes = ''
  for (let i = 0; i < data.length; i++) {
    carry = (carry << 6) | alphabet.indexOf(data[i])
    bits += 6
    if (bits >= 8) {
      bits -= 8
      bytes += '%' + (carry >> bits).toString(16).padStart(2, '0')
      carry &= (1 << bits) - 1
    }
  }
  return carry === 0 ? decode(bytes) : ''
}

function unquote(value: string): string {
  return value.length > 1 && value.startsWith('"') && value.endsWith('"') ? value.slice(1, -1) : value
}

function privateText(value: string): boolean {
  return /token|secret|password|passwd|session|authorization|api[-_ ]?key|access[-_ ]?key|user[-_ ]?id|\b(uid|auth|key|bearer)\b/i.test(value) ||
    /账号|帐号|邮箱|邀请|密码|密钥|令牌|验证码|到期|过期|剩余|流量|重置|有效期|套餐|客服|官网|公告/.test(value) ||
    /\d{6}|[a-f0-9]{12,}|[a-z0-9_-]{20,}/i.test(value) || /^[0-9 ._-]+$/.test(value)
}

function brandedDomain(name: string): boolean {
  return /[\u3400-\u9fff]/.test(name) && /\.(com|net|org|cn|io|cc|cloud)$/i.test(name)
}

function display(value: string): string {
  // Reject rather than truncate a path, encoded secret, or directional/invisible characters.
  if (!value || value.length > 160 || /[^A-Za-z0-9\u3400-\u9fff\u3041-\u3096\u30a1-\u30fa\uac00-\ud7a3 ._+&·()（）-]/.test(value)) return ''
  const stem = value.trim().replace(/ +/g, ' ').replace(/\.(ya?ml|txt|conf|json)$/i, '').trim()
  if (/\..*\./.test(stem) || privateText(stem)) return ''
  const name = brandedDomain(stem) ? stem.slice(0, stem.lastIndexOf('.')).trim() : stem
  if (name.length < 2 || name.length > 50 || /^[ ._+&·-]|[ ._&·-]$/.test(name)) return ''
  if (/^(config(uration)?|profile|sub(scription)?|proxies|proxy|default|untitled|clash|订阅|订阅配置|配置文件|配置|默认|未命名|节点选择)$/i.test(name)) return ''
  return name
}

function title(raw: string): string {
  const value = decode(unquote(raw))
  if (/[\x00-\x1f\x7f-\x9f]/.test(value)) return ''
  if (/^base64:/i.test(value)) return display(base64Title(value.slice(7).trim()))
  if (/^[A-Za-z0-9+/_-]{8,}={0,2}$/.test(value)) {
    const plain = base64Title(value)
    if (/[\u3400-\u9fff\u3041-\u30fa\uac00-\ud7a3]/.test(plain)) return display(plain)
  }
  return display(value)
}

function filename(value: string): string {
  // Split parameters outside quoted strings, so another field cannot inject a filename.
  if (!value || value.includes('\\')) return ''
  let quoted = false
  let start = 0
  const parts: string[] = []
  for (let i = 0; i <= value.length; i++) {
    if (value[i] === '"') quoted = !quoted
    if (!quoted && (i === value.length || value[i] === ';')) {
      parts.push(value.slice(start, i).trim())
      start = i + 1
    }
  }
  if (quoted) return ''
  let plain = ''
  let extended = ''
  const seen: string[] = []
  for (const part of parts) {
    const pair = /^(filename\*?)\s*=\s*(.+)$/i.exec(part)
    if (!pair) continue
    const key = pair[1].toLowerCase()
    if (seen.includes(key)) return ''
    seen.push(key)
    const field = unquote(pair[2])
    if (pair[1].endsWith('*')) {
      const utf8 = /^utf-8'[a-z0-9-]*'(.+)$/i.exec(field)
      if (utf8) extended = display(decode(utf8[1]))
    } else plain = display(decode(field))
  }
  return extended || plain
}

function site(url: string): string {
  // Consider the HTTPS authority only. Even a DNS label on the left may be an account ID.
  if (url.length > 4096 || !/^https:\/\//i.test(url) || /[\x00-\x20\x7f\\]/.test(url)) return ''
  const authority = url.slice(8).split(/[/?#]/)[0].toLowerCase()
  const match = /^([a-z0-9.-]+)(?::([0-9]{1,5}))?$/.exec(authority)
  if (!match || match[1].length > 253 || (match[2] && (Number(match[2]) < 1 || Number(match[2]) > 65535))) return ''
  const labels = match[1].split('.')
  if (labels.length < 2 || labels.some((s: string) => !/^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/.test(s))) return ''
  const zone = labels[labels.length - 1]
  if (!/^[a-z]{2,24}$/.test(zone) || /^(local|localhost|internal|intranet|lan|arpa|home|invalid|onion)$/.test(zone)) return ''
  const compound = zone.length === 2 && /^(com|net|org|edu|gov|co|ac)$/.test(labels[labels.length - 2])
  const count = compound ? 3 : 2
  if (labels.length < count) return ''
  const root = labels[labels.length - count]
  const name = labels.slice(-count).join('.')
  if (root.startsWith('xn--') || privateText(root) || name.length > 50) return ''
  return name
}

function groupBrand(groups: string[], domain: string): string {
  // Require a positive provider signal. Arbitrary policy, app and region names are not identities.
  let fallback = ''
  for (const group of groups) {
    if (typeof group !== 'string' || group.length > 54) continue
    const brand = display(group)
    if (!brand || brand.includes('.') || /节点|策略|选择|切换|自动|手动|直连|分流|代理|故障|负载|测速|回退|漏网|广告|屏蔽|媒体|视频|社交|游戏|地区|线路|香港|台湾|日本|新加坡|美国|韩国|英国|德国|欧洲|亚洲/.test(brand)) continue
    if (/^(global|direct|reject|proxy|select|auto|fallback|default|manual|cloud|vpn|network|加速器|机场|网络)$/i.test(brand)) continue
    if (brandedDomain(group.trim())) return brand
    if (domain && brand.toLowerCase() === domain.split('.')[0]) return brand
    if (!fallback && /[a-z0-9\u3400-\u9fff](机场|加速器?|云|网络|互联|vpn)$/i.test(brand)) fallback = brand
  }
  return fallback
}

export function inferSubscriptionName(headers: Record<string, string>, groups: string[], url: string): string {
  const explicit = title(header(headers, 'profile-title')) || filename(header(headers, 'content-disposition'))
  if (explicit) return explicit
  const domain = site(url)
  return groupBrand(groups, domain) || domain
}

export function isLegacySubscriptionName(name: string, id: string): boolean {
  return name === '' || name === '电脑导入 · 订阅' || (id.length >= 6 && name === '订阅 ' + id.slice(0, 6))
}
