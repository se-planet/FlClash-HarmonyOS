export class Group {
  name: string = ''
  kind: string = ''
  nodes: string[] = []
}

export class Rule {
  kind: string = 'DOMAIN-SUFFIX'
  value: string = ''
  target: string = 'DIRECT'
  enabled: boolean = true
}

export class Scope {
  mode: string = 'all'
  bundles: string[] = []
}

export class Routing {
  rules: Rule[] = []
  muted: string[] = []
  fallback: string = ''
  scope: Scope = new Scope()
}

export class Trace {
  number: number = 0
  line: string = ''
  target: string = ''
  uncertain: number = 0
}

export const kinds: string[] = ['DOMAIN-SUFFIX', 'DOMAIN', 'DOMAIN-KEYWORD', 'IP-CIDR', 'DST-PORT']

function ipv4(s: string): boolean {
  const parts = s.split('.')
  return parts.length === 4 && parts.every((part: string) => /^(0|[1-9][0-9]{0,2})$/.test(part) && Number(part) <= 255)
}

export function delayLabel(delay: number): string {
  if (Number.isSafeInteger(delay) && delay > 0) return delay + ' ms'
  return delay === -1 ? '检测超时' : '检测失败'
}

// The trace reports the address seen by the service. It cannot attest to a tunnel route.
export function traceRegion(response: string, _dual: boolean = false): string {
  if (response.length > 8192) throw new Error('trace')
  const loc = /^loc=([A-Z]{2})\r?$/m.exec(response)
  const ip = /^ip=([0-9A-Fa-f.:]+)\r?$/m.exec(response)
  if (!loc || !ip || ip[1].length > 45) throw new Error('trace')
  if (ipv4(ip[1])) return loc[1] + ' · IPv4'
  let address = ip[1]
  if (address.includes('.')) {
    const colon = address.lastIndexOf(':')
    if (colon < 0 || !ipv4(address.slice(colon + 1))) throw new Error('trace')
    address = address.slice(0, colon + 1) + '0:0'
  }
  const halves = address.split('::')
  const words = halves.filter((part: string) => !!part).join(':').split(':')
  if (address !== '::' && (halves.length > 2 || (halves.length === 2 ? words.length >= 8 : words.length !== 8) ||
    words.some((word: string) => !/^[a-fA-F0-9]{1,4}$/.test(word)))) throw new Error('trace')
  return loc[1] + ' · IPv6'
}

export function maskedExit(response: string, dual: boolean = false): string {
  return traceRegion(response, dual)
}

export function hostname(value: string, allowIp: boolean): string {
  const s = value.trim().toLowerCase().replace(/\.$/, '')
  if (/^[0-9.]+$/.test(s)) {
    if (allowIp && ipv4(s)) return s
    throw new Error('host')
  }
  if (!s || s.length > 253 || !s.split('.').every((v: string) =>
    /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/.test(v))) throw new Error('host')
  return s
}

export function normalizeRule(r: Rule): Rule {
  const result = new Rule()
  const value = r.value.trim().toLowerCase()
  result.target = r.target.trim()
  result.kind = r.kind
  result.enabled = r.enabled
  if (!kinds.includes(r.kind) || !value || !result.target || /[,\r\n]/.test(result.target)) throw new Error('format')
  if (r.kind === 'IP-CIDR') {
    const parts = value.split('/')
    if (parts.length !== 2 || !ipv4(parts[0]) || !/^(0|[1-9][0-9]?)$/.test(parts[1]) || Number(parts[1]) > 32) throw new Error('cidr')
    result.value = value
  } else if (r.kind === 'DST-PORT') {
    if (!/^[1-9][0-9]{0,4}$/.test(value) || Number(value) > 65535) throw new Error('port')
    result.value = value
  } else if (r.kind === 'DOMAIN-KEYWORD') {
    if (!/^[a-z0-9._-]{1,253}$/.test(value)) throw new Error('format')
    result.value = value
  } else {
    result.value = hostname(value, false)
  }
  return result
}

export function ruleText(r: Rule): string {
  return r.kind + ',' + r.value + ',' + r.target
}

export function enabledLines(routing: Routing): string[] {
  return routing.rules.filter((r: Rule) => r.enabled).map((r: Rule) => ruleText(normalizeRule(r)))
}

export function validAppBundle(name: string): boolean {
  return name.length <= 128 && /^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)+$/.test(name) &&
    !/^cn\.seplanet\.flclash(?:\.lab)?$/.test(name)
}

export function scopeOf(mode: string, text: string): Scope {
  const out = new Scope()
  if (mode === 'all') return out
  if (mode !== 'only' && mode !== 'except') throw new Error('scope')
  out.mode = mode
  const names = text.split(/[\s,，;；]+/).filter((v: string) => !!v)
  for (const name of names) {
    if (!validAppBundle(name)) throw new Error('bundle')
    if (!out.bundles.includes(name)) out.bundles.push(name)
    if (out.bundles.length > 256) throw new Error('scope')
  }
  if (!out.bundles.length) throw new Error('scope')
  return out
}

// Only the editor splits free text. A stored list must agree with the native request verbatim.
export function storedScope(scope: Scope): Scope {
  if (!scope || Object.keys(scope).length !== 2 || !Array.isArray(scope.bundles) ||
    !['all', 'only', 'except'].includes(scope.mode) || scope.bundles.length > 256 ||
    (scope.mode === 'all') !== (scope.bundles.length === 0)) throw new Error('endpointScope')
  const result = new Scope()
  result.mode = scope.mode
  for (const name of scope.bundles) {
    if (typeof name !== 'string' || !validAppBundle(name) || result.bundles.includes(name)) {
      throw new Error('endpointScope')
    }
    result.bundles.push(name)
  }
  return result
}

export class AppFilter {
  trustedApplications?: string[]
  blockedApplications?: string[]
}

export function vpnFilter(scope: Scope): AppFilter {
  const list = storedScope(scope)
  const filter = new AppFilter()
  if (scope.mode === 'only') filter.trustedApplications = list.bundles
  if (scope.mode === 'except') filter.blockedApplications = list.bundles
  return filter
}

export function scopeLabel(scope: Scope): string {
  return scope.mode === 'all' ? '全部应用' : (scope.mode === 'only' ? '仅接管 ' : '绕过 ') + scope.bundles.length + ' 个应用'
}

export class Details {
  nodeSkipCount?: number
  nodeDnsCount?: number
  globalGroup?: Group
  counts: Record<string, number> = {}
  protocols: Record<string, string> = {}
  originalExit: string = ''
  exitIndex: number = -1
  effective: number = 0
  priority: number = 0
  suppressed: number = 0
  trace?: Trace
  revision: string = ''
  groups: Group[] = []
  nodes: string[] = []
  rules: number = 0
  warnings: number = 0
  stripped: boolean = false
}

export class Profile {
  payloadKey?: string
  routing: Routing = new Routing()
  id: string = ''
  name: string = ''
  autoName?: string
  manualName?: boolean
  source: string = ''
  updated: number = 0
  usage: string = ''
  info: Details = new Details()
  mode: string = 'rule'
  pinned: boolean = false
  note: string = ''
  favorites: string[] = []
  picks: Record<string, string> = {}
}

export function setSubscriptionName(p: Profile, title: string): void {
  const value = title.trim()
  p.manualName = !!value
  p.name = value || p.autoName || '我的订阅'
}

// State.quotaInfo may contain only an expiry, or a total without a usage value.
export function quotaPercent(usage: string): number {
  const fields = /^已用 (\d+(?:\.\d+)?) \/ (\d+(?:\.\d+)?) GB(?: · |$)/.exec(usage)
  if (!fields || Number(fields[2]) <= 0) return -1
  const percent = Number(fields[1]) / Number(fields[2]) * 100
  return Number.isFinite(percent) ? Math.min(100, percent) : -1
}

export function groupRules(p: Profile, name: string): number {
  const count = p.info.counts?.[name]
  return typeof count === 'number' ? count : 0
}

export function pickedNode(group: Group, picks: Record<string, string>, active: boolean): string {
  const name = picks[group.name]
  if (typeof name === 'string' && name) return name
  if (active) return '待确认'
  return group.kind === 'select' ? group.nodes[0] || '未指定' : '自动选择'
}

export class HomeProfile {
  id: string
  source: string
  usage: string
  exit: string
  groupRules: number
  nodes: number
  groups: number
  rules: number
  scope: string
  scopeMode: string

  constructor(p: Profile, group: string) {
    this.id = p.id
    this.source = p.source
    this.usage = p.usage
    this.exit = ruleExit(p)
    this.groupRules = groupRules(p, group)
    this.nodes = p.info.nodes.length
    this.groups = p.info.groups.length
    this.rules = p.info.effective
    this.scope = scopeLabel(p.routing.scope)
    this.scopeMode = p.routing.scope.mode
  }
}

export class Payload {
  template?: string
  text: string = ''
  url: string = ''
}

export class Library {
  ipv6: boolean = false
  dnsServers: string[] = []
  profiles: Profile[] = []
  selected: string = ''
  privacy: boolean = false
  material: boolean = true
  follow: boolean = false
  appliedOp: string = ''
  previous: Profile[] = []
  history: string[] = []
}

// Details is a read-only parser snapshot. Replacing it leaves the active revision intact.
export function editProfile(source: Profile): Profile {
  const next = Object.assign(new Profile(), source)
  next.favorites = (source.favorites || []).slice()
  next.picks = JSON.parse(JSON.stringify(source.picks || {})) as Record<string, string>
  next.routing = source.routing ? JSON.parse(JSON.stringify(source.routing)) as Routing : new Routing()
  return next
}

export function editLibrary(source: Library, profileId: string = ''): Library {
  const next = Object.assign(new Library(), source)
  const draft = (p: Profile): Profile => profileId && p.id === profileId ? editProfile(p) : p
  next.profiles = source.profiles.map(draft)
  next.previous = source.previous.map(draft)
  next.history = source.history.slice()
  next.dnsServers = (source.dnsServers || []).slice()
  return next
}

export class Intent {
  seq: number = 0
  attemptId: string = ''
  requestRejected?: boolean
  epoch: string = ''
  op: string = ''
  at: number = 0
  action: string = ''
  id: string = ''
  revision: string = ''
  mode: string = 'rule'
  group: string = ''
  node: string = ''
  failure: string = ''
}

export class SessionQuery {
  epoch: string = ''
  queryId: string = ''
  lastReceiptVersion: number = 0
  op: string = ''
  seq: number = 0
  issuedAt: number = 0
}

export class Summary {
  seq: number = 0
  mode: string = ''
  picks: Record<string, string> = {}
  running: boolean = false
  faults: number = 0
}

export class ResourceReceipt {
  original: string = 'unused'
  copy: string = 'unused'
  connection: string = 'unused'
  engine: string = 'unused'
}

export function resourcesReleased(resources?: ResourceReceipt): boolean {
  if (!resources || !['unused', 'returned'].includes(resources.original) ||
    !['unused', 'released'].includes(resources.copy) || !['unused', 'released'].includes(resources.connection) ||
    !['unused', 'drained'].includes(resources.engine)) return false
  if (resources.copy === 'released' && resources.original !== 'returned') return false
  if (resources.original === 'returned' && resources.connection !== 'released') return false
  return resources.connection !== 'released' || resources.engine === 'drained'
}

export class Receipt {
  resources?: ResourceReceipt
  platformCode?: number
  primaryCause?: string
  seq: number = 0
  receiptVersion: number = 0
  resourcesClosed: boolean = false
  serviceSettled: boolean = false
  queryId: string = ''
  netGen: number = 0
  ipv6: boolean = false
  dnsServers: string[] = []
  epoch: string = ''
  op: string = ''
  at: number = 0
  phase: string = 'idle'
  reason: string = ''
  id: string = ''
  revision: string = ''
  state: Summary = new Summary()
  delay: number = -1
  tested: string = ''
  since: number = 0
  measured: number = 0
  stage: string = ''
  elapsed: number = 0
}

export class ExitEvidence {
  epoch: string = ''
  cutoffSeq: number = 0
  lastReceiptVersion: number = 0
  queryId: string = ''
  launchFenced: boolean = false
  authorizationSettled: boolean = false
  componentSettled: boolean = false
  extensionGone: boolean = false
  engineGone: boolean = false
  ownVpnAbsent: boolean = false
  allVpnAbsent: boolean = false
  stableObservation: boolean = false
  recheckedForeground: boolean = false
}

export function exceptionalExitBasis(c: Intent, r: Receipt, proof: ExitEvidence, expectedQuery: string,
  ownershipVerified: boolean, absenceVerified: boolean): string {
  if (c.action !== 'stop' || !c.epoch || !c.op || !Number.isSafeInteger(c.seq) || c.seq < 1 ||
    !expectedQuery || proof.queryId !== expectedQuery || proof.epoch !== c.epoch || proof.cutoffSeq !== c.seq ||
    proof.lastReceiptVersion !== (r.epoch === c.epoch ? r.receiptVersion : 0) || !proof.launchFenced ||
    !proof.authorizationSettled || !proof.componentSettled || !proof.extensionGone || !proof.engineGone ||
    !proof.recheckedForeground) return ''
  if (r.epoch === c.epoch && (r.seq > c.seq || (r.seq === c.seq && r.op !== c.op) ||
    ['idle', 'failed'].includes(r.phase))) return ''
  if (ownershipVerified && proof.ownVpnAbsent) return 'noOwner'
  if (absenceVerified && proof.allVpnAbsent && proof.stableObservation) return 'noVpn'
  return ''
}

export function phase(c: Intent, r: Receipt, now: number): string {
  if (!c.epoch) return 'idle'
  if (!['start', 'mode', 'pick', 'delay', 'stop', 'failed'].includes(c.action) ||
    !Number.isSafeInteger(c.at) || c.at <= 0 || c.at > now + 1000) return 'unknown'
  if (c.action === 'failed') {
    if (r.epoch === c.epoch && r.phase !== 'idle' && r.phase !== 'failed') return 'unknown'
    return 'failed'
  }
  const matching = r.epoch === c.epoch && r.op === c.op && (c.seq ?? 0) === (r.seq ?? 0)
  // The extension withdraws its active receipt before releasing the tunnel.
  // This bounded transition never authorizes a new session or asserts release.
  if (matching && r.phase === 'unknown' && r.reason === 'stop' && r.stage === '回收网卡与内核' &&
    r.state?.running === false && !r.resources && !r.primaryCause && !r.resourcesClosed && !r.serviceSettled &&
    Number.isSafeInteger(r.at) && r.at >= c.at && r.at <= now && now - r.at <= 12000) return 'stopping'
  if (matching && (r.phase === 'failed' || r.phase === 'idle' || r.phase === 'unknown')) return r.phase
  if (c.action === 'stop') return now - c.at > 12000 ? 'unknown' : 'stopping'
  if (!matching) return now - c.at > 30000 ? 'unknown' : c.action === 'start' ? 'starting' : 'changing'
  if (!['starting', 'active', 'stopping'].includes(r.phase) ||
    !Number.isSafeInteger(r.at) || r.at <= 0 || r.at > now + 1000 || now - r.at > 12000) return 'unknown'
  if (r.phase === 'active' && (!c.id || !c.revision || r.id !== c.id || r.revision !== c.revision ||
    r.resourcesClosed !== false || r.serviceSettled !== false || r.state?.running !== true || r.state.faults !== 0 ||
    !Number.isSafeInteger(r.state.seq) || r.state.seq < 0)) return 'unknown'
  return r.phase
}

export function sessionProblem(phase: string, c: Intent, r: Receipt, detail: string): string {
  if (phase === 'idle') return ''
  if (phase === 'unknown') return detail || (c.action === 'stop' || r.reason === 'stop' ? 'stop' : 'sessionEvidence')
  if (c.action === 'failed') return c.failure
  if (r.epoch !== c.epoch || r.op !== c.op) return ''
  // publishClosing marks teardown with 'stop' before the 'drained' checkpoint.
  // Only a current in-progress stop is informational. Expiry and uncertain
  // release still go through the unknown branch above.
  if (phase === 'stopping' && r.seq === c.seq &&
    (r.reason === 'drained' || (r.reason === 'stop' && !r.primaryCause))) return ''
  return r.reason
}

export interface SessionView {
  phase: string
  reason: string
}

export function sessionView(state: string, c: Intent, r: Receipt, lib: Library, selected: Profile,
  restarting: string, detail: string): SessionView {
  const visible = selectedPhase(state, c, selected, restarting)
  if (visible === 'active' && (!canApply(c, r) || r.phase !== 'active' || r.id !== c.id || r.revision !== c.revision ||
    !runtimeProfile(lib, r.id, r.revision))) return { phase: 'unknown', reason: 'sessionEvidence' }
  return { phase: visible, reason: sessionProblem(visible, c, r, detail) }
}

export function selectedPhase(state: string, c: Intent, p: Profile, restarting: string = ''): string {
  if (restarting && restarting === c.op) return state
  if (state === 'failed' && (c.id !== p.id || c.revision !== p.info.revision)) return 'idle'
  return state
}

export function current(items: Profile[], id: string, revision: string = ''): Profile | undefined {
  return items.find((item: Profile) => item.id === id && (!revision || item.info.revision === revision))
}

export function incomingAllowed(c: Intent, epoch: string, now: number): boolean {
  return c.epoch === epoch && epoch.length > 0 && c.action === 'start' && now >= c.at && now - c.at <= 30000
}

export function launchEpoch(c: Intent, r: Receipt, supplied: string, now: number): string {
  if (!supplied || supplied !== c.epoch) return ''
  if (!c.op || !c.id || !c.revision || !c.attemptId || c.seq !== 1 || r.epoch === c.epoch) return ''
  return incomingAllowed(c, c.epoch, now) ? c.epoch : ''
}

export function canApply(c: Intent, r: Receipt): boolean {
  return !!c.epoch && c.epoch === r.epoch && !!c.op && c.op === r.op && (c.seq ?? 0) === (r.seq ?? 0) &&
    ['start', 'mode', 'pick', 'delay'].includes(c.action)
}

export function reconcile(lib: Library, c: Intent, r: Receipt, now: number): boolean {
  if (lib.appliedOp === c.op || r.reason || !c.attemptId || !Number.isSafeInteger(c.seq) || c.seq < 1 ||
    !Number.isSafeInteger(r.receiptVersion) || r.receiptVersion < 1 ||
    !canApply(c, r) || phase(c, r, now) !== 'active') return false
  const currentVersion = current(lib.profiles, c.id, c.revision)
  const previous = current(lib.previous, c.id, c.revision)
  if (currentVersion && previous && (currentVersion.payloadKey || c.id) !== (previous.payloadKey || c.id)) return false
  const p = currentVersion || previous
  if (!p) return false
  if (c.action === 'mode' && r.state.mode === c.mode && ['rule', 'global', 'direct'].includes(c.mode)) {
    p.mode = c.mode
  } else if (c.action === 'pick' && c.group && c.node && c.node === r.state.picks?.[c.group] &&
    validPick(p.info, c.group, c.node)) {
    const shares = (other: Profile): boolean => other !== p && other.picks === p.picks
    if (lib.profiles.some(shares) || lib.previous.some(shares)) {
      p.picks = JSON.parse(JSON.stringify(p.picks)) as Record<string, string>
    }
    Object.defineProperty(p.picks, c.group, {
      value: c.node, writable: true, configurable: true, enumerable: true
    })
  } else return false
  lib.appliedOp = c.op
  return true
}

export function describe(reason: string): string {
  const messages: Record<string, string> = {
    'transportTrust': '节点包含不安全的证书设置或外部凭据。请换用可信配置。',
    'subscriptionTrust': '配置含不支持的证书或身份设置。请检查节点和加密 DNS 配置。',
    'transportPin': '节点的证书指纹无法验证，请核对服务端证书与配置。',
    'transportIdentity': '节点依赖当前无法核验的身份材料，请检查客户端证书与密钥配置。',
    'endpointDenied': '目标地址受限或本次授权已失效，请核对服务地址与授权。',
    'nodeDnsPolicy': '节点 DNS 策略无效或超出限制，请检查后重试。',
    'endpointScope': '接管的应用范围不合法，请重新选择应用。',
    'revoked': '系统已断开 VPN。请检查授权和网络，再手动连接。',
    'authorizationPending': '请先处理系统 VPN 授权，再检查连接状态。',
    'sessionOwner': '系统显示有 VPN 运行。请在系统设置中检查是哪一个连接。',
    'sessionEvidence': '旧连接状态待确认，流量可能直连。请检查系统 VPN。',
    'sessionCheck': '系统网络或进程状态暂时不可用。请恢复网络后重新核对。',
    'sessionUnavailable': '当前系统未提供应用需要的 VPN 能力。',
    'createDenied': '系统拒绝创建 VPN，请核对当前用户类型和 VPN 授权。',
    'descriptor': '虚拟网卡交接失败，请核对网络后重新连接。',
    'release': '资源已核实，解除记录待确认。请重新核对连接状态。',
    'probeUrl': '请输入 HTTPS 网址，不要带账号、参数或片段。',
    'host': '请输入域名或 IPv4 地址，无需协议、端口或路径。国际化域名请用 Punycode。',
    'format': '请检查规则类型、匹配内容和目标策略。',
    'port': '请输入 1 到 65535 之间的端口。',
    'cidr': '请填写 IPv4 网段，例如 192.0.2.0/24。',
    'globalTarget': '更新移除了当前全局出口，已保留原配置。请先选择仍可用的出口或改用规则模式。',
    'target': '目标节点或策略组不存在。请先调整本地规则或默认出口，原配置已保留。',
    'scope': '请填写 1 至 256 个不同的应用包名。',
    'bundle': '请输入鸿蒙应用包名，例如 com.example.reader。不能填写 FlClash 自身。',
    'limit': '单份配置最多保存 1024 条本地规则和 1024 条停用记录。',
    'repeat': '已有相同的匹配条件，请编辑现有规则。',
    'ruleCheck': '内核返回的规则顺序与预期不符。',
    'previewChanged': '配置与预览不一致，未保存。请重新预览。',
    'revision': '配置已变更，请重新进入规则页。',
    'yaml': 'YAML 格式有误，请检查缩进和引号。',
    'empty': '配置需要同时包含节点和分流规则。',
    'size': '配置为空或超过限制。请核对 YAML 大小（最多 2 MiB）、节点数（最多 4,096 个）和规则数量。',
    'protocol': '这份配置包含当前版本未支持的协议。',
    'unsupported': '暂不接受外部插件、路由标记或证书文件。',
    'transfer': '未能导入电脑配置，请重新传输并确认文件完整。',
    'provider': '含外部集合，请在「代理集合与链式代理」选择模板并确认下载。',
    'quarantined': '内核拒绝了部分节点或策略组，原配置已保留。',
    'rules': '内核无法识别部分规则或策略组。',
    'denied': '未允许 VPN，可以重新申请。',
    'dialog': '未收到 VPN 启动确认。请检查系统授权后重试。',
    'conflict': '系统已有 VPN，请先确认并断开原连接。',
    'subscriptionReview': '高风险变更，已保留原版本。请单独检查更新并查看差异。',
    'selectionLoss': '原选择或收藏将失效。已保留原版本，请单独更新并查看差异。',
    'url': '链接格式错误或指向了不允许访问的地址。',
    'redirect': '订阅重定向超过限制或缺少 Location。',
    'redirectPolicy': '重定向目标被安全策略拒绝，只允许继续访问公开的 HTTP(S) 地址。',
    'http': '订阅服务返回了错误的 HTTP 状态码。',
    'download': '订阅下载失败，请检查网络和访问权限。',
    'encoding': '订阅内容不是有效的 UTF-8 文本。',
    'ftp': '暂不支持 FTP。请使用 HTTP 或 HTTPS 链接。',
    'file': '文件读取失败，请确认文件仍可访问。',
    'clipboard': '读取剪贴板失败或其中没有可识别内容。',
    'unrecognized': '没有识别到有效配置、订阅地址、安装链接或节点分享链接。',
    'share': '无法读取节点。请检查分享链接是否完整。',
    'guard': '系统未完成网络保护，已取消接管。',
    'vpnRoute': '未能确认本次 VPN 网络，请检查系统 VPN 状态后重试。',
    'routeRead': '系统网络信息暂不可用，未能核对 VPN 路由。请稍后重试。',
    'routeOwner': '无法确认虚拟网卡属于本次连接，请检查系统 VPN 状态。',
    'routeFamily': '未能确认所需的 IPv4 或 IPv6 默认路由，请核对网络设置。',
    'routeDefault': 'VPN 路由已可见，但扩展读取到其他默认网络，尚未确认流量接管。',
    'runtimeExit': '运行中的服务意外退出，已核实资源释放。请检查内核与配置后手动连接。',
    'interrupted': '上次连接已结束，未收到完整的结束回执。可重新连接。',
    'dnsInput': '请检查自定义 DNS 地址。',
    'dnsCheck': '自定义 DNS 未通过解析检查，请更换地址或恢复系统 DNS。',
    'ipv6': '双栈配置失败，请关闭 IPv6 后重试。',
    'backup': '无法解密，请检查加密短语和备份文件。',
    'passphrase': '加密短语长度需为 8 到 128 字节。',
    'script': '脚本未执行成功，请检查 main 函数、语法和返回值。',
    'scriptResult': '请返回只包含 rules 字符串数组的对象，并检查规则数量、格式和策略。',
    'scriptSubRules': '该配置含子规则，当前脚本只能修改顶层规则。',
    'scriptTimeout': '脚本运行超时，已中止。',
    'dns': '没有可用的物理网络 DNS，请检查 WLAN 或移动数据。',
    'tun': '系统未能建立虚拟网卡，请检查是否有其他 VPN 正在运行。',
    'handover': '正在等待网络恢复，恢复后将重新核对 VPN 路由。',
    'physicalGone': '原物理网络已断开，请确认 WLAN 或移动数据后重新连接。',
    'physicalSwitch': '默认网络已切换，请重新连接。',
    'resolverChanged': '系统 DNS 已变化，请重新连接以应用新地址。',
    'networkRead': '重试后仍无法核对物理网络，已停止连接。请检查网络后重试。',
    'network': '物理网络发生变化，请重新连接。',
    'fallback': '内核已回退，当前没有生效配置，流量可能直连。',
    'expired': '操作已取消或过期。',
    'scheduleWrite': '更新计划未保存，本次已暂停自动更新。重新打开后请核对计划。',
    'catalogRead': '本机备份无法读取。请选择其他备份。',
    'catalogRevision': '备份中的配置未通过核验。请选择其他备份。',
    'readonly': '配置库已进入只读保护。请解锁设备后重试，勿清除应用数据。',
    'store': '无法解锁本地配置，已有数据未覆盖。',
    'key': '系统密钥暂不可用，请解锁设备后重试。',
    'config.apply': '配置未被内核接受，可能需要额外的规则数据库。',
    'timeout': '等待内核响应超时。请停止连接后重试。',
    'stop': '未能确认系统已断开，请在系统 VPN 设置中核对。',
    'delay.test': '节点检测失败，可检查网络或选择其他节点。'
  }
  return Object.keys(messages).includes(reason) ? messages[reason] : '操作未完成，请重试。'
}

export function ruleExit(p: Profile): string {
  return p.routing.fallback || p.info.originalExit || ''
}

export function routePath(p: Profile, target: string, picks: Record<string, string>, active: boolean): string[] {
  const path: string[] = []
  let next = target
  while (next) {
    if (path.includes(next)) { path.push('存在循环'); break }
    path.push(next)
    const g = p.info.groups.find((v: Group) => v.name === next)
    if (!g && next !== 'GLOBAL') break
    if (Object.prototype.hasOwnProperty.call(picks, next) && picks[next]) next = picks[next]
    else if (active) { path.push('待确认'); break }
    else if (next === 'GLOBAL') {
      const global = globalGroup(p.info)
      path.push(global.kind === 'select' ? global.nodes[0] || '待选择' : '自动选择')
      break
    }
    else if (g && g.kind === 'select' && g.nodes.length) next = g.nodes[0]
    else { path.push('自动选择'); break }
  }
  return path
}

export function updatedRouting(previous: Routing, line: Rule, index: number): Routing {
  const next = JSON.parse(JSON.stringify(previous)) as Routing
  const rule = normalizeRule(line)
  if (next.rules.some((r: Rule, i: number) => i !== index && r.kind === rule.kind && r.value === rule.value)) throw new Error('repeat')
  if (index === -1) next.rules.unshift(rule)
  else if (index >= 0 && index < next.rules.length) next.rules[index] = rule
  else throw new Error('revision')
  if (next.rules.length > 1024) throw new Error('limit')
  return next
}

export function runtimeProfile(lib: Library, id: string, revision: string): Profile | undefined {
  if (!revision) return undefined
  return current(lib.profiles, id, revision) || current(lib.previous, id, revision)
}

export function keepVersion(lib: Library, source: Profile, liveId: string, revision: string): void {
  if (source.id === liveId && source.info.revision !== revision) {
    if (!current(lib.previous, liveId, revision)) throw new Error('revision')
    return
  }
  const snapshot = JSON.parse(JSON.stringify(source)) as Profile
  lib.previous = [snapshot].concat(lib.previous.filter((v: Profile) => v.id !== source.id))
}

export function inspectGroup(p: Profile, name: string): number {
  const groups = p.info.groups
  const selected = groups.findIndex((g: Group) => g.name === name)
  if (selected >= 0) return selected
  const fallback = groups.findIndex((g: Group) => g.name === ruleExit(p))
  return fallback >= 0 ? fallback : 0
}

export function globalGroup(info: Details): Group {
  if (info.globalGroup) return info.globalGroup
  const group = new Group()
  group.name = 'GLOBAL'
  group.kind = 'select'
  group.nodes = ['DIRECT', 'REJECT'].concat(info.nodes, info.groups.map((g: Group) => g.name))
  return group
}

export function validPick(info: Details, group: string, node: string): boolean {
  const target = group === 'GLOBAL' ? globalGroup(info) : info.groups.find((g: Group) => g.name === group)
  return !!target && target.nodes.includes(node)
}

export function retainedPicks(info: Details, previous: Record<string, string>, mode: string): Record<string, string> {
  const result: Record<string, string> = {}
  for (const group of Object.keys(previous)) {
    if (validPick(info, group, previous[group])) result[group] = previous[group]
    else if (group === 'GLOBAL' && mode === 'global') throw new Error('globalTarget')
  }
  return result
}

export function routesChanged(old: Receipt, next: Receipt, profile?: Profile, target: string = ''): boolean {
  if (old.epoch !== next.epoch || old.op !== next.op) return true
  const a = old.state.picks
  const b = next.state.picks
  if (old.state.mode !== next.state.mode) return true
  if (profile && target) {
    const first = routePath(profile, target, a, true)
    const second = routePath(profile, target, b, true)
    return first.length !== second.length || first.some((name: string, index: number) => second[index] !== name)
  }
  return Object.keys(a).length !== Object.keys(b).length ||
    Object.keys(a).some((key: string) => a[key] !== b[key])
}

export function favoriteTarget(p: Profile, name: string): boolean {
  return name === 'DIRECT' || name === 'REJECT' || p.info.nodes.includes(name) ||
    p.info.groups.some((group: Group) => group.name === name || group.nodes.includes(name))
}

export function quotaInfo(text: string): string {
  const upload = /\bupload=(\d+)\b/i.exec(text)
  const download = /\bdownload=(\d+)\b/i.exec(text)
  const total = Number(/\btotal=(\d+)\b/i.exec(text)?.[1] || 0)
  const expiry = Number(/\bexpire=(\d+)\b/i.exec(text)?.[1] || 0)
  const used = upload && download ? ((Number(upload[1]) + Number(download[1])) / 1073741824).toFixed(1) : '—'
  const amount = total > 0 ? '已用 ' + used + ' / ' + (total / 1073741824).toFixed(1) + ' GB' : ''
  const until = expiry > 0 && expiry < 253402300800 ? new Date(expiry * 1000).toISOString().slice(0, 10) + ' 到期' : ''
  return [amount, until].filter((s: string) => !!s).join(' · ')
}
