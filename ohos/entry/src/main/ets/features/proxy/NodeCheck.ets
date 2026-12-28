import { EndpointChecks, EndpointResult } from '../../platform/Reachability'
import { Profile } from '../../domain/State'
import { Vault } from '../../storage/Vault'
import { entryButton, caption } from '../../ui/Controls'

@Component
export struct NodeCheck {
  @Prop @Watch('changed') profile: Profile
  @Prop @Watch('changed') privacy: boolean
  @Prop @Watch('changed') locked: boolean
  vault: Vault = new Vault()
  choose: () => void = () => {}
  @State private running: boolean = false
  @State private report: string = ''
  @State private results: EndpointResult[] = []
  @State private sampleOffset: number = 0
  @State private total: number = 0
  @State private kind: string = ''
  @State private target: string = ''
  @State private picking: boolean = false
  @State private query: string = ''
  @State private limit: number = 8
  private job?: EndpointChecks
  private checked: string = ''

  private checkKey(): string {
    return this.profile.id + '/' + this.profile.updated + '/' + this.profile.info.revision
  }

  private changed(): void {
    if (this.privacy || this.locked || this.checkKey() !== this.checked) {
      this.filter('', '')
      this.checked = this.checkKey()
    }
  }

  aboutToAppear(): void { this.checked = this.checkKey() }
  aboutToDisappear(): void { this.cancel() }

  private cancel(message: string = ''): void {
    this.job?.cancel()
    this.job = undefined
    this.running = false
    this.report = message
    this.results = []
    this.total = 0
    this.sampleOffset = 0
  }

  private protocol(name: string): string {
    const value = this.profile.info.protocols?.[name]
    return typeof value === 'string' ? value.split(' ')[0] : ''
  }

  private kinds(): string[] {
    const available: string[] = ['']
    for (const name of this.profile.info.nodes) {
      const kind = this.protocol(name)
      if (kind && !available.includes(kind)) available.push(kind)
    }
    return available
  }

  private label(name: string): string {
    return name.length > 64 || /[.:\/@。．?=\u0000-\u001f]/.test(name) ?
      '节点 #' + (this.profile.info.nodes.indexOf(name) + 1) : name
  }

  private matches(): string[] {
    const query = this.query.trim().toLowerCase()
    return this.profile.info.nodes.filter((name: string) => (!this.kind || this.kind === this.protocol(name)) &&
      (!query || this.label(name).toLowerCase().includes(query) || this.protocol(name).toLowerCase().includes(query)))
  }

  private filter(kind: string, target: string): void {
    if (target && (!this.profile.info.nodes.includes(target) || (kind && this.protocol(target) !== kind))) return
    this.cancel()
    this.kind = kind
    this.target = target
    this.query = ''
    this.limit = 8
    this.picking = false
  }

  private page(delta: number): void {
    const offset = this.sampleOffset + delta * 5
    if (this.running || this.target || this.picking || Math.abs(delta) !== 1 || offset < 0 || offset >= this.total) return
    this.start(offset)
  }

  private async start(offset: number = 0): Promise<void> {
    if (this.running || this.privacy || this.locked || !this.profile.id || this.profile.source === '示例') return
    this.checked = this.checkKey()
    const job = new EndpointChecks()
    this.job = job
    this.running = true
    this.results = []
    this.sampleOffset = offset
    this.total = 0
    this.report = '正在核对当前网络'
    try {
      const saved = await this.vault.payload(this.profile)
      if (this.job !== job || this.privacy || this.locked || this.checked !== this.checkKey()) return
      const results = await job.check(saved.text, (done: number, total: number) => {
        if (this.job === job) this.report = '已检查 ' + done + ' / ' + total
      }, offset, this.kind, this.target)
      if (this.job !== job || this.locked || this.privacy || this.checked !== this.checkKey()) return
      this.results = results
      this.total = job.total
      const passed = results.filter((entry: EndpointResult) => entry.connected).length
      const skipped = results.filter((entry: EndpointResult) => entry.status.startsWith('已跳过')).length
      const group = this.total > 5 ? '第 ' + (offset + 1) + '–' + (offset + results.length) + ' 个，共 ' + this.total + ' 个主机。' : ''
      this.report = results.length ? group + '已接通 ' + passed + ' 个，未接通 ' + (results.length - skipped - passed) +
        ' 个' + (skipped ? '，跳过 ' + skipped + ' 个' : '') : '此范围没有可直连预检的 TCP 节点。UDP、QUIC 或链式节点请连接后测试网站。'
    } catch (e) {
      if (this.job !== job) return
      const code = (e as Error).message
      this.report = code === 'conflict' ? '请先断开系统 VPN。' :
        code === 'network' ? '网络发生变化，已丢弃结果，请重试。' :
        code === 'store' || code === 'key' ? '无法读取配置，请解锁后重试。' : '检查未完成，请确认当前网络和配置后重试。'
    } finally {
      if (this.job === job) {
        this.job = undefined
        this.running = false
      }
    }
  }

  @Builder
  private scopePicker() {
    entryButton(this.picking ? '收起选择' : '范围  ·  ' +
      (this.target ? this.label(this.target) : this.kind ? this.kind.toUpperCase() : '跨协议抽查'), () => {
      this.picking = !this.picking
    })
    if (this.picking) {
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.kinds(), (kind: string) => {
          Button(kind ? kind.toUpperCase() : '全部协议').fontSize(14).height(44).margin({ right: 6, bottom: 6 })
            .backgroundColor(!this.target && this.kind === kind ? $r('app.color.tint') : $r('app.color.card'))
            .fontColor(!this.target && this.kind === kind ? $r('app.color.accent') : $r('app.color.ink'))
            .onClick(() => this.filter(kind, ''))
        }, (kind: string) => 'protocol-' + kind)
      }.width('100%')
      if (this.target) {
        entryButton('清除单选 · ' + this.label(this.target), () => this.filter(this.kind, ''))
      }
      TextInput({ placeholder: '搜索节点名称或协议', text: this.query }).height(48)
        .fontColor($r('app.color.ink')).backgroundColor($r('app.color.card'))
        .maxLength(64).onChange((v: string) => { this.query = v; this.limit = 8 })
      ForEach(this.matches().slice(0, this.limit), (name: string) => {
        Row({ space: 8 }) {
          Text(this.label(name)).fontSize(15).fontColor($r('app.color.ink')).layoutWeight(1)
          Text(this.protocol(name).toUpperCase()).fontSize(13).fontColor($r('app.color.muted'))
          if (name === this.target) { Text('已选').fontSize(13).fontColor($r('app.color.accent')) }
        }.constraintSize({ minHeight: 48 }).width('100%').padding({ left: 14, right: 14 })
          .borderRadius(20).backgroundColor(name === this.target ? $r('app.color.tint') : $r('app.color.card')).accessibilityGroup(true)
          .onClick(() => this.filter(this.kind, name))
      }, (name: string) => this.profile.info.nodes.indexOf(name).toString())
      if (!this.matches().length) { caption(() => '没有匹配的节点。') }
      if (this.matches().length > this.limit) { entryButton('显示更多节点', () => { this.limit += 12 }) }
    }
  }

  build() {
    Column({ space: 10 }) {
      Text('不同主机抽查').fontSize(17).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.ink')).width('100%')
      if (this.privacy) {
        caption(() => '隐私模式下不检查节点。')
      } else if (this.locked) {
        caption(() => '断开 VPN 后可通过当前网络检查。')
      } else if (!this.profile.id || this.profile.source === '示例') {
        caption(() => '请先选择已保存的非示例配置。')
      } else if (!this.profile.info.nodes.length) {
        caption(() => '当前配置没有可检查的节点。')
      } else {
        caption(() => '每次最多 5 个不同主机，优先覆盖不同协议。仅连接配置中的公网 IPv4 TCP 端口，不发送认证信息，不切换节点。')
        if (!this.running) { this.scopePicker() }
        if (this.report) { caption(() => this.report) }
        if (this.results.length) {
          Column({ space: 12 }) {
            ForEach(this.results, (entry: EndpointResult) => {
              Column({ space: 4 }) {
                Text(entry.label).fontSize(15).fontColor($r('app.color.ink')).width('100%')
                Text(entry.status).fontSize(14).width('100%')
                  .fontColor(entry.connected ? $r('app.color.accent') : $r('app.color.muted'))
              }.width('100%')
            }, (entry: EndpointResult, index: number) => index + entry.label + entry.status)
          }.padding(16).borderRadius(22).backgroundColor($r('app.color.card')).width('100%')
          if (this.results.every((row: EndpointResult) => row.status === 'TCP 连接超时')) {
            caption(() => '抽查的端口均未响应。建议换网络后再试，或向服务商确认入口地址和端口。')
          } else {
            caption(() => '耗时包含域名解析与网络核对。TCP 接通后还需要验证认证和代理出口。')
          }
        }
        if (this.running) {
          entryButton('中止检查', () => this.cancel('已中止，未更改节点。'))
        } else if (!this.picking) {
          if (this.sampleOffset > 0 && this.total) {
            entryButton('检查上一组主机', () => this.page(-1))
          }
          if (this.sampleOffset + 5 < this.total) {
            entryButton('检查下一组主机', () => this.page(1), true)
          }
          entryButton(this.results.length ? '复查本组' : this.target ? '检查这个节点' : '检查不同主机',
            () => this.start(this.sampleOffset))
          if (this.sampleOffset > 0) { entryButton('重新检查首组', () => this.start(0)) }
          if (this.results.some((entry: EndpointResult) => entry.connected)) {
            entryButton('去代理页手选节点', () => this.choose(), true)
          }
        }
      }
    }.width('100%')
  }
}
