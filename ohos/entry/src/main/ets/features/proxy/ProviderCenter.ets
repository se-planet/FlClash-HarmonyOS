import { FeedbackCard } from '../../ui/Feedback'
import { connection } from '@kit.NetworkKit'
import { rcp } from '@kit.RemoteCommunicationKit'
import { util } from '@kit.ArkTS'
import { core, Request } from '../../platform/Core'
import { localFile } from '../../platform/Import'
import { Vault } from '../../storage/Vault'
import { providerAddress, providerHost } from '../../domain/ProviderPolicy'
import { describe, Profile } from '../../domain/State'
import { AppDialog } from '../../ui/AppDialog'
import { caption, entryButton } from '../../ui/Controls'

const ink: Resource = $r('app.color.ink')
const accent: Resource = $r('app.color.accent')
const card: Resource = $r('app.color.card')
const tint: Resource = $r('app.color.tint')
const muted: Resource = $r('app.color.muted')
// Keep in sync with chain() in host/src/snapshot.rs. The core always revalidates the raw YAML.
const chainProtocols: string[] = ['http', 'socks5', 'ss', 'ssr', 'vmess', 'vless', 'trojan', 'anytls', 'snell', 'naive']

class SnapshotRequest extends Request {
  snapshot: string = ''
  bodies?: string[]
}

class Source {
  url: string = ''
  kind: string = ''
}

class Link {
  via: string = ''
  node: string = ''
}

class SnapshotResult {
  sources: Source[] = []
  links: Link[] = []
  nodes: number = 0
  rules: number = 0
  text: string = ''
}

async function snapshot(yaml: string, action: string, names: string[] = [], bodies: string[] = []): Promise<SnapshotResult> {
  const req = new SnapshotRequest()
  req.op = 'parse'
  req.text = yaml
  req.snapshot = action
  req.names = names
  req.bodies = bodies
  return core<SnapshotResult>(req)
}

function reason(code: string): string {
  const descriptions: Record<string, string> = {
    'templateSize': '模板最多 262144 个字符。请拆分集合后再试。',
    'sourceMissing': '未找到集合。请检查模板里引用的节点和规则集合名称。',
    'sourceUnsupported': '该模板或集合含不支持的选项。请移除脚本、插件、过滤器或二进制规则。',
    'sourceFormat': '集合内容与模板声明的类型不符，请检查 YAML 或文本格式。',
    'sourceDuplicate': '节点名称重复，或与策略组重名。请先调整来源。',
    'sourceSize': '超出限制或内容为空。最多 12 个集合，单个 512 KiB，合计 1.5 MiB，展开后最多 2 MiB。',
    'sourceHost': '仅接受可解析到公网 IPv4 的 HTTPS 域名，端口须为 443。',
    'sourceDns': '域名解析失败，请检查网络后重试。',
    'sourceVirtual': '网络返回了虚拟地址。请换用能解析公网 IPv4 的网络。',
    'sourceNetwork': '下载失败。请检查网络、证书和来源权限，不支持重定向。',
    'chainTarget': '请选择当前配置内的具体节点。',
    'chainCycle': '请按入口到出口顺序选择 2 至 5 个不同的节点。',
    'chainExisting': '当前已有链路，请先生成无链路副本。',
    'chainProtocol': '所选协议暂不支持链式编排。请使用支持 TCP 转发的节点。'
  }
  return descriptions[code] || describe(code)
}

@Component
export struct ProviderCenter {
  @Prop @Watch('contextChanged') profile: Profile
  @Prop @Watch('contextChanged') privacy: boolean
  loadSaved: boolean = false
  vault: Vault = new Vault()
  preview: (yaml: string, title: string, source: Profile, template?: string) => void = () => {}
  @State private refreshing: boolean = false
  @State private chainTab: boolean = false
  @State private progress: string = ''
  @State private error: string = ''
  @State private origins: string[] = []
  @State private summary: string = ''
  @State private links: Link[] = []
  @State private steps: string[] = []
  @State private query: string = ''
  @State private limit: number = 16
  @State private loaded: boolean = false
  private ticket: number = 0
  private session?: rcp.Session
  private sources: Source[] = []
  private template: string = ''
  private expanded: string = ''
  private chainId: string = ''
  private contextId: string = ''

  aboutToAppear(): void {
    this.contextId = this.identity()
    if (this.loadSaved && this.profile.source === '集合快照') this.chooseTemplate(true)
  }

  private contextChanged(): void {
    if (!this.privacy && this.contextId === this.identity()) return
    this.contextId = this.identity()
    this.resetSession()
  }

  aboutToDisappear(): void { this.resetSession() }

  private resetSession(): void {
    this.stop()
    this.clearTemplate()
    this.chainTab = false
    this.chainId = ''
    this.loaded = false
    this.query = ''
    this.limit = 16
    this.links = []
    this.steps = []
  }

  private stop(): void {
    this.ticket++
    try { this.session?.cancel() } catch {}
    this.session = undefined
    this.progress = ''
  }

  private clearTemplate(): void {
    this.refreshing = false
    this.origins = []
    this.sources = []
    this.template = ''
    this.expanded = ''
    this.summary = ''
    this.error = ''
  }

  private async chooseTemplate(saved: boolean = false): Promise<void> {
    if (this.privacy || this.progress) return
    const ticket = ++this.ticket
    this.progress = '正在检查模板'
    this.error = ''
    try {
      const yaml = saved ? (await this.vault.payload(this.profile)).template : await localFile()
      if (saved && !yaml) throw new Error('sourceMissing')
      if (yaml && yaml.length > 262144) throw new Error('templateSize')
      if (!yaml || ticket !== this.ticket || this.privacy) return
      const list = (await snapshot(yaml, 'sources')).sources
      if (ticket !== this.ticket || this.privacy) return
      if (!list.length) throw new Error('sourceMissing')
      const labels = list.map((source: Source) => {
        const host = providerHost(source.url)
        if (!host) throw new Error('sourceHost')
        return (source.kind === 'proxy' ? '节点' : '规则') + '  ·  ' + host
      })
      this.clearTemplate()
      this.refreshing = saved
      this.template = yaml
      this.sources = list
      this.origins = labels
    } catch (e) {
      if (ticket === this.ticket) this.error = reason((e as Error).message)
    } finally {
      if (ticket === this.ticket) this.progress = ''
    }
  }

  private async download(source: Source, ticket: number, remaining: number): Promise<Uint8Array> {
    const host = providerHost(source.url)
    if (!host) throw new Error('sourceHost')
    let addresses: connection.NetAddress[]
    try { addresses = await connection.getAddressesByName(host) } catch { throw new Error('sourceDns') }
    const ips = addresses.map((entry: connection.NetAddress) => entry.address)
    let ip = providerAddress(ips)
    // Only fixed public rule files, with no user-supplied path, query or credentials.
    // A synthetic DNS answer is still pinned for this request. TLS checks the original hostname.
    if (!ip && ips.length && ips.every((v: string) => /^198\.(18|19)\.(0|[1-9]\d{0,2})\.(0|[1-9]\d{0,2})$/.test(v) &&
      v.split('.').every((n: string) => Number(n) <= 255))) {
      if (source.kind !== 'rule' ||
        !/^https:\/\/raw\.githubusercontent\.com\/Loyalsoldier\/clash-rules\/release\/(icloud|apple|google|reject|proxy|direct|private|gfw|tld-not-cn|telegramcidr|cncidr|lancidr|applications)\.txt$/.test(source.url)) {
        throw new Error('sourceVirtual')
      }
      ip = ips[0]
    }
    if (!ip) throw new Error('sourceHost')
    if (ticket !== this.ticket || this.privacy) throw new Error('expired')
    const rule: rcp.StaticDnsRule = { host: host, port: 443, ipAddresses: [ip] }
    const client = rcp.createSession({ requestConfiguration: {
      proxy: 'no-proxy', dns: { dnsRules: [rule] },
      transfer: { autoRedirect: false, timeout: { connectMs: 5000, transferMs: 10000 } }
    } })
    this.session = client
    const buffer = new Uint8Array(Math.min(524288, remaining))
    let used = 0
    let overflow = false
    try {
      const response = await client.get(source.url, (chunk: ArrayBuffer) => {
        if (overflow || ticket !== this.ticket) return
        if (used + chunk.byteLength > buffer.length) {
          overflow = true
          client.cancel()
          return
        }
        buffer.set(new Uint8Array(chunk), used)
        used += chunk.byteLength
      })
      if (response.statusCode !== 200) throw new Error('sourceNetwork')
      if (overflow || used === 0) throw new Error('sourceSize')
      return buffer.slice(0, used)
    } catch {
      throw new Error(overflow ? 'sourceSize' : 'sourceNetwork')
    } finally {
      if (this.session === client) this.session = undefined
      try { client.close() } catch {}
    }
  }

  private previewSnapshot(): void {
    if (this.privacy || this.progress || !this.expanded || !this.template) return
    this.preview(this.expanded, this.refreshing ? this.profile.name : '集合快照',
      this.refreshing ? this.profile : new Profile(), this.template)
  }

  private sourceCount(): string {
    const proxies = this.sources.filter((source: Source) => source.kind === 'proxy').length
    return '节点集合 ' + proxies + ' 个  ·  规则集合 ' + (this.sources.length - proxies) + ' 个'
  }

  private confirm(): void {
    if (this.privacy || this.progress || !this.template || !this.sources.length) return
    const ticket = this.ticket
    AppDialog.show(this.getUIContext(), {
      title: '下载 ' + this.sources.length + ' 个集合来源？',
      message: '请求可能包含订阅令牌。请核对以下域名，再下载。\n\n' + this.origins.join('\n'),
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '下载并检查', action: () => {
        if (ticket === this.ticket && !this.privacy) this.expand()
      } }
    })
  }

  private async expand(): Promise<void> {
    if (this.privacy || this.progress || !this.template || !this.sources.length) return
    const ticket = ++this.ticket
    this.error = ''
    if (this.refreshing) {
      this.expanded = ''
      this.summary = ''
    }
    const bodies: string[] = []
    let remaining = 1572864
    let current = ''
    try {
      for (let i = 0; i < this.sources.length; i++) {
        current = this.origins[i]
        this.progress = '正在下载 ' + (i + 1) + ' / ' + this.sources.length + '  ·  ' + current
        if (remaining <= 0) throw new Error('sourceSize')
        const bytes = await this.download(this.sources[i], ticket, remaining)
        if (ticket !== this.ticket || this.privacy) return
        remaining -= bytes.length
        try {
          bodies.push(util.TextDecoder.create('utf-8', { fatal: true }).decodeToString(bytes))
        } catch { throw new Error('sourceFormat') }
      }
      current = ''
      this.progress = '正在合并并检查配置'
      const result = await snapshot(this.template, 'expand', [], bodies)
      if (ticket !== this.ticket || this.privacy) return
      this.expanded = result.text
      this.summary = '已检查  ·  ' + result.nodes + ' 个节点，' + result.rules + ' 条规则'
    } catch (e) {
      if (ticket !== this.ticket) return
      const code = (e as Error).message
      const safe = current && !['sourceHost', 'sourceDns', 'sourceVirtual', 'sourceSize', 'sourceFormat'].includes(code) ? 'sourceNetwork' : code
      this.error = (current ? current + '\n' : '') + reason(safe) + (this.refreshing ? '\n已保留原配置。' : this.summary ? '\n上次成功的快照已保留。' : '')
    } finally {
      if (ticket === this.ticket) this.progress = ''
    }
  }

  private identity(): string {
    return this.profile.id + '/' + this.profile.updated + '/' + this.profile.info.revision
  }

  private async editChain(action: string): Promise<void> {
    if (this.privacy || this.progress || !this.profile.id) return
    if (action !== 'links' && !this.loaded) return
    if (action === 'chain' && (this.links.length || this.steps.length < 2 || this.steps.length > 5)) return
    if (action === 'unlink' && !this.links.length) return
    const ticket = ++this.ticket
    this.error = ''
    this.progress = '正在检查链路'
    try {
      if (action === 'links') {
        this.loaded = false
        if (this.chainId !== this.identity()) this.steps = []
        this.chainId = this.identity()
      }
      if (this.chainId !== this.identity()) throw new Error('revision')
      const payload = await this.vault.payload(this.profile)
      if (ticket !== this.ticket || this.privacy) return
      if (this.chainId !== this.identity()) throw new Error('revision')
      const result = await snapshot(payload.text, action, this.steps.slice())
      if (ticket !== this.ticket || this.privacy) return
      if (this.chainId !== this.identity()) throw new Error('revision')
      if (action === 'links') {
        this.links = result.links
        this.loaded = true
      } else {
        const prefix = action === 'chain' ? '链式 · ' : '无链路 · '
        this.preview(result.text, prefix + this.profile.name, this.profile)
      }
    } catch (e) {
      if (ticket === this.ticket) this.error = reason((e as Error).message)
    } finally {
      if (ticket === this.ticket) this.progress = ''
    }
  }

  private protocol(name: string): string {
    const value = this.profile.info.protocols?.[name]
    return typeof value === 'string' ? value.split(' ')[0] : ''
  }

  private canChain(name: string): boolean {
    const kind = this.protocol(name)
    // Older profiles have no protocol labels. Leave the final check to the parser.
    return !kind || chainProtocols.includes(kind)
  }

  private updatePath(action: string, name: string): void {
    if (this.privacy || this.progress || !this.loaded || this.links.length || this.chainId !== this.identity()) return
    const next = this.steps.slice()
    const index = next.indexOf(name)
    if (action === 'add') {
      if (index >= 0 || next.length >= 5 || !this.profile.info.nodes.includes(name) || !this.canChain(name)) return
      next.push(name)
      this.query = ''
      this.limit = 16
    } else if (action === 'up' && index > 0) {
      next[index] = next[index - 1]
      next[index - 1] = name
    } else if (action === 'remove' && index >= 0) {
      next.splice(index, 1)
    } else if (action === 'clear') {
      next.length = 0
    } else return
    this.error = ''
    this.steps = next
  }

  private stepLabel(i: number): string {
    return i === 0 ? '入口' : i === this.steps.length - 1 ? '出口' : '中继'
  }

  private candidates(): string[] {
    const q = this.query.trim().toLowerCase()
    return this.profile.info.nodes.filter((name: string) => !this.steps.includes(name) &&
      (!q || name.toLowerCase().includes(q) || this.protocol(name).toLowerCase().includes(q)))
  }

  @Builder
  private tab(label: string, chain: boolean) {
    Button(label).fontSize(16).fontColor(this.chainTab === chain ? accent : ink)
      .backgroundColor(this.chainTab === chain ? tint : card).layoutWeight(1).height(46)
      .enabled(!this.progress).onClick(() => {
        if (this.chainTab === chain) return
        this.error = ''
        this.chainTab = chain
        if (chain && this.profile.id) {
          this.editChain('links')
        }
      })
  }

  @Builder
  private providers() {
    if (this.profile.source === '集合快照' && !this.refreshing) {
      entryButton('刷新「' + this.profile.name + '」', () => this.chooseTemplate(true), true, () => !this.progress)
    }
    caption(() => this.refreshing ? '确认来源后下载。预览并保存才会替换原配置。' :
      '选择包含节点或规则集合的 YAML。模板随配置加密保存，方便下次刷新。')
    entryButton('选择本地模板', () => this.chooseTemplate(), !this.origins.length, () => !this.progress)
    if (this.origins.length) {
      Column({ space: 10 }) {
        Text(this.sourceCount()).fontSize(16).fontWeight(FontWeight.Medium).fontColor(ink).width('100%')
        ForEach(this.origins, (label: string) => {
          Text(label).fontSize(15).width('100%').fontColor(ink)
        }, (label: string, i: number) => i + label)
      }.width('100%').backgroundColor(card).padding(16).borderRadius(22)
      if (this.summary) {
        Text(this.summary).fontSize(15).fontColor(accent).width('100%')
        entryButton(this.error ? '预览上次成功的快照' : this.refreshing ? '预览更新' : '预览集合快照', () => this.previewSnapshot(), true, () => !this.progress)
      }
      entryButton(this.summary ? '重新下载' : '核对来源并下载', () => this.confirm(), !this.summary, () => !this.progress)
      entryButton('清除临时内容', () => { this.stop(); this.clearTemplate() }, false, () => !this.progress)
    }
    caption(() => '支持 YAML 节点和 YAML / 文本规则。仅访问 HTTPS 公网域名，不跟随跳转。虚拟地址仅支持指定的 Loyalsoldier 公开规则。最多 12 个集合，每个 512 KiB，合计 1.5 MiB。')
  }

  @Builder
  private stepRow(name: string, i: number) {
    Row({ space: 6 }) {
      Column({ space: 3 }) {
        Text((i + 1) + ' · ' + this.stepLabel(i) + '  ' + this.protocol(name).toUpperCase())
          .fontSize(13).fontColor(accent).width('100%')
        Text(name).fontSize(16).fontColor(ink).width('100%')
      }.layoutWeight(1)
      if (i > 0) {
        Button('上移').fontSize(14).fontColor(accent).backgroundColor(card).height(44)
          .accessibilityText('上移第 ' + (i + 1) + ' 跳').onClick(() => this.updatePath('up', name))
      }
      Button('移除').fontSize(14).fontColor(ink).backgroundColor(card).height(44)
        .accessibilityText('移除第 ' + (i + 1) + ' 跳').onClick(() => this.updatePath('remove', name))
    }.padding(12).width('100%').backgroundColor(tint).borderRadius(20).enabled(!this.progress)
  }

  @Builder
  private chain() {
    if (!this.profile.id || !this.profile.info.nodes.length) {
      caption(() => '请先导入含节点的配置。')
    } else if (!this.loaded && !this.progress) {
      entryButton('重新读取当前链路', () => this.editChain('links'))
    } else if (this.loaded && this.links.length) {
      caption(() => this.profile.name + '  ·  当前链路，箭头指向下一跳')
      ForEach(this.links.slice(0, this.limit), (link: Link) => {
        Text(link.via + '  →  ' + link.node).fontSize(16).fontColor(ink)
          .width('100%').backgroundColor(card).padding(16).borderRadius(22)
      }, (link: Link) => link.node)
      if (this.links.length > this.limit) {
        entryButton('显示更多链路', () => { this.limit += 16 })
      }
      caption(() => '如需重新编排，请先保存并选择无链路副本。原配置保持不变。')
      entryButton('预览移除全部链路的副本', () => this.editChain('unlink'), true, () => !this.progress)
    } else if (this.loaded && this.profile.info.nodes.length < 2) {
      caption(() => '编排链路至少需要 2 个不同的代理节点。')
    } else if (this.loaded) {
      caption(() => this.profile.name + '  ·  按入口、中继、出口依次选择 2 至 5 个节点。只编排 TCP 链路。')
      if (this.steps.length) {
        ForEach(this.steps, (name: string, i: number) => {
          this.stepRow(name, i)
        }, (name: string, i: number) => i + ':' + name)
        Row({ space: 10 }) {
          Button('撤销上一步').fontColor(accent).backgroundColor(card).layoutWeight(1).height(46)
            .onClick(() => this.updatePath('remove', this.steps[this.steps.length - 1]))
          Button('清空').fontColor(accent).backgroundColor(card).layoutWeight(1).height(46)
            .onClick(() => this.updatePath('clear', ''))
        }.width('100%').enabled(!this.progress)
      }
      if (this.steps.length >= 2) {
        caption(() => '保存后需启用副本，并在策略组中选择最后一个节点，命中该出口的连接才经过完整链路。')
        entryButton('预览链式副本', () => this.editChain('chain'), true, () => !this.progress)
      }
      if (this.steps.length < 5) {
        TextInput({ placeholder: '搜索节点或协议', text: this.query }).fontSize(16).height(48).maxLength(128)
          .backgroundColor(card).fontColor(ink).onChange((value: string) => { this.query = value; this.limit = 16 })
        ForEach(this.candidates().slice(0, this.limit), (name: string) => {
          Row({ space: 8 }) {
            Column({ space: 3 }) {
              Text(name).fontSize(16).fontColor(ink).width('100%')
              Text(this.protocol(name).toUpperCase() || '协议待预览确认').fontSize(13).fontColor(muted).width('100%')
            }.layoutWeight(1)
            Text(this.canChain(name) ? '加入' : '该协议不支持').fontSize(14).fontColor(this.canChain(name) ? accent : muted)
          }.padding(16).width('100%').backgroundColor(card).borderRadius(22).enabled(!this.progress && this.canChain(name))
            .accessibilityGroup(true).onClick(() => this.updatePath('add', name))
        }, (name: string) => name)
        if (this.candidates().length > this.limit) {
          entryButton('显示更多节点', () => { this.limit += 16 })
        } else if (!this.candidates().length && this.query) {
          caption(() => '未找到匹配的可选节点。')
        } else if (!this.candidates().length) {
          caption(() => '当前配置中的节点已全部加入。')
        }
      } else {
        caption(() => '已达 5 跳上限。移除一跳后可继续添加。')
      }
    }
  }

  build() {
    Column({ space: 12 }) {
      if (this.privacy) {
        caption(() => '隐私模式已隐藏来源与节点。关闭隐私模式后可以继续。')
      } else {
        Row({ space: 8 }) {
          this.tab('节点与规则集合', false)
          this.tab('链式代理', true)
        }.width('100%')
        if (this.error) {
          FeedbackCard({ kind: 'error', message: this.error })
        }
        if (this.progress) {
          caption(() => this.progress)
          entryButton('取消', () => this.stop())
        }
        if (this.chainTab) { this.chain() } else { this.providers() }
      }
    }.width('100%')
  }
}
