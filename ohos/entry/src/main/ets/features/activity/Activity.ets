import { Flow, Snapshot, Layout, bytes, duration } from '../../domain/Dashboard'
import { EventRow } from '../../runtime/Observation'
import { glyph, caption, entryButton, overflowGlyph } from '../../ui/Controls'

import { advancePage, previousPage, resetPages, Listing, Condition, RequestHost, states, orders, fields, comparisons, requestAddress, requestRows,
  requestHosts, fieldValues, previewMatches, flowField } from './RequestList'

export { Listing }

const ink: Resource = $r('app.color.ink')
const muted: Resource = $r('app.color.muted')
const accent: Resource = $r('app.color.accent')
const card: Resource = $r('app.color.card')
const tint: Resource = $r('app.color.tint')

function failureLabel(kind: string): string {
  switch (kind) {
    case 'timeout': return '超时'
    case 'refused': return '连接被拒绝'
    case 'unreachable': return '网络不可达'
    case 'dns': return 'DNS 解析失败'
    case 'handshake': return '代理握手或 TLS 失败'
    case 'other': return '其他连接错误'
    default: return '未分类'
  }
}

@Component
export struct Connections {
  @Prop view: Snapshot
  @Prop layout: Layout
  @Prop privacy: boolean
  @Prop @Watch('forgetDraft') collecting: boolean = false
  @Prop available: boolean = false
  @Prop unavailable: boolean = false
  collect: (v: boolean) => void = () => {}
  @Link listing: Listing
  @Prop split: boolean
  @State private narrow: boolean = false
  @State private editing: boolean = false
  @State private field: number = 0
  @State private comparison: number = 0
  @State private value: string = ''
  selectFlow: (flow: Flow) => void = () => {}
  disconnect: (value: string) => void = () => {}

  private forgetDraft(): void {
    if (!this.collecting) {
      this.editing = false
      this.value = ''
    }
  }

  private fitList(width: number): void {
    if (width > 0) this.narrow = width < 316
  }

  // Leave the user's table preference intact while the same window is folded.
  private useTable(): boolean {
    return this.layout.table && (!this.narrow || this.layout.columns.length < 3)
  }

  private rows(): Flow[] {
    return requestRows(this.view, this.listing, this.privacy)
  }

  private resetResults(): void {
    this.listing.limit = 24
    this.listing.expandedHost = ''
  }

  private chooseState(i: number): void {
    this.listing.state = i
    if (i !== 1 && this.listing.sort >= 4) this.listing.sort = 0
    resetPages(this.listing)
    if (i === 3 && this.view.historyCount && this.view.offset === 0 && this.view.history.length === 0) {
      advancePage(this.listing, this.view, this.view.tracked)
    }
    this.resetResults()
  }

  private stateMenu(): MenuElement[] {
    return states.map((name: string, i: number): MenuElement => {
      return { value: name, icon: this.listing.state === i ? $r('app.media.ic_check') : undefined,
        action: () => this.chooseState(i) }
    })
  }

  private orderMenu(): MenuElement[] {
    return orders.slice(0, this.listing.state === 1 ? 6 : 4).map((name: string, i: number): MenuElement => {
      return { value: name, icon: this.listing.sort === i ? $r('app.media.ic_check') : undefined,
        action: () => { this.listing.sort = i; this.listing.limit = 24 } }
    })
  }

  private fieldMenu(compare: boolean): MenuElement[] {
    return (compare ? comparisons : fields).map((name: string, i: number): MenuElement => {
      return { value: name, icon: (compare ? this.comparison : this.field) === i ? $r('app.media.ic_check') : undefined, action: () => {
        if (compare) this.comparison = i
        else { this.field = i; this.value = '' }
      } }
    })
  }

  private clearFilters(): void {
    this.listing.filters = []
    this.listing.search = ''
    this.listing.sort = 0
    this.listing.state = 0
    this.resetResults()
    this.editing = false
    this.value = ''
  }

  private menu(): MenuElement[] {
    const items: MenuElement[] = [
      { value: '清除筛选', action: () => this.clearFilters() },
      { value: '关闭全部活跃连接', enabled: this.view.count > 0, action: () => this.disconnect('all') },
      { value: '清空关闭记录', enabled: !!this.view.history.length, action: () => this.disconnect('history') },
    ]
    return items
  }

  private add(): void {
    const item = new Condition(this.field, this.comparison, this.value)
    if (!item.value || this.listing.filters.some((v: Condition) => v.label() === item.label())) return
    this.listing.filters = this.listing.filters.concat([item])
    this.editing = false
    this.value = ''
    this.resetResults()
  }

  private previewLabel(): string {
    const count = previewMatches(this.view, this.listing, this.privacy,
      new Condition(this.field, this.comparison, this.value))
    return count < 0 ? '添加条件' : '添加条件 · 本批预计匹配 ' + count + ' 条'
  }

  private flowKey(f: Flow): string {
    return f.id + ':' + f.end + ':' + f.download + ':' + f.upload + ':' + f.up + ':' + f.down + ':' + f.failed
  }

  @Builder
  private cell(value: string, weight: number, color: ResourceColor) {
    Text(value).fontColor(color).fontSize(13).layoutWeight(weight).maxLines(2)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
  }

  @Builder
  private tableRow(f: Flow, header: boolean) {
    Row({ space: 7 }) {
      this.cell(header ? '目标和协议' : requestAddress(f) + '\n' + f.network +
        (f.failed ? ' · 失败' : ''), 4, f.failed ? $r('app.color.danger') : ink)
      if (this.layout.columns.includes('规则')) {
        this.cell(header ? '命中规则' : (f.line ? '#' + f.line + ' ' : '') + (f.rule || '—'), 3, muted)
      }
      if (this.layout.columns.includes('策略链')) { this.cell(header ? '策略链' : f.chain || '—', 3, accent) }
      if (this.layout.columns.includes('传输')) {
        this.cell(header ? '下载 / 上传' : bytes(f.download) + '\n' + bytes(f.upload), 3, ink)
        if (this.split && this.listing.state === 1) {
          this.cell(header ? '每秒速率' : '↓ ' + bytes(f.down) + '\n↑ ' + bytes(f.up), 3, muted)
        }
      }
    }.width('100%').constraintSize({ minHeight: header ? 38 : 52 }).padding({ left: 10, right: 10, top: 5, bottom: 5 })
      .backgroundColor(header ? tint : card).borderRadius(10).accessibilityGroup(true)
      .onClick(() => { if (!header) this.selectFlow(f) })
  }

  @Builder
  private line(f: Flow) {
    Column({ space: 5 }) {
      Row({ space: 8 }) {
        Text(f.network).fontSize(12).fontColor(accent).backgroundColor(tint).borderRadius(8).padding(6)
        Text(requestAddress(f)).fontSize(15).fontColor(ink).fontWeight(FontWeight.Medium)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
        if (f.failed) { Text('连接失败').fontColor($r('app.color.danger')).fontSize(12) }
        else if (f.end) { Text('已关闭').fontSize(12).fontColor(muted) }
        glyph($r('sys.symbol.chevron_right'), muted, 15)
      }.width('100%')
      Text(new Date(f.start).toLocaleString()).fontSize(12).fontColor(muted)
      if (this.layout.columns.includes('策略链')) {
        Text(f.chain || '未取得策略链').fontColor(accent).fontSize(14).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      if (this.layout.columns.includes('规则')) {
        Text(f.rule ? f.rule + '  ' + f.payload : '未返回规则').fontColor(muted).fontSize(13).maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      if (this.layout.columns.includes('传输')) {
        Text('↓ ' + bytes(f.download) + '     ↑ ' + bytes(f.upload) +
          (f.end ? '' : '     ' + bytes(f.down) + '/s  ·  ' + bytes(f.up) + '/s')).fontColor(muted).fontSize(12)
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(16)
      .backgroundColor(card).borderRadius(20).onClick(() => this.selectFlow(f)).accessibilityGroup(true)
  }

  @Builder
  private picker(name: () => string, options: () => MenuElement[]) {
    Row({ space: 4 }) {
      Text(name()).fontColor(ink).fontSize(14).maxFontScale(1.3)
      glyph($r('sys.symbol.chevron_down'), muted, 12)
    }.height(42).padding({ left: this.narrow ? 8 : 13, right: this.narrow ? 8 : 13 })
      .backgroundColor(card).borderRadius(21).bindMenu(options()).accessibilityGroup(true)
  }

  @Builder
  private suggestedValues(options: () => string[]) {
    if (options().length) {
      Scroll() {
        Row({ space: 8 }) {
          ForEach(options(), (s: string) => {
            Button(s).fontColor(accent).backgroundColor(card).height(42).fontSize(14)
              .constraintSize({ maxWidth: 220 }).onClick(() => { this.value = s })
          }, (s: string) => s)
        }
      }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start).scrollBar(BarState.Off)
    }
  }

  @Builder
  private controls() {
    Row({ space: this.narrow ? 4 : 7 }) {
      this.picker(() => states[this.listing.state], () => this.stateMenu())
      this.picker(() => orders[this.listing.sort], () => this.orderMenu())
      Blank()
      Stack() {
        if (this.editing) { glyph($r('sys.symbol.xmark'), ink, 18) }
        else { glyph($r('sys.symbol.plus'), ink, 18) }
      }
        .width(42).height(42).backgroundColor(card).borderRadius(21).accessibilityText(this.editing ? '取消添加' : '添加条件')
        .onClick(() => { this.editing = !this.editing; this.value = '' })
      Stack() { overflowGlyph(ink) }.width(42).height(42).backgroundColor(card)
        .borderRadius(21).bindMenu(this.menu()).accessibilityText('请求操作')
    }.width('100%')
    if (this.editing) {
      Column({ space: 9 }) {
        Row({ space: 9 }) {
          this.picker(() => fields[this.field], () => this.fieldMenu(false))
          this.picker(() => comparisons[this.comparison], () => this.fieldMenu(true))
        }.width('100%')
        TextInput({ text: this.value, placeholder: '输入条件或选择下方的值' })
          .fontColor(ink).backgroundColor(card).height(46).maxLength(256).onChange((v: string) => { this.value = v })
        this.suggestedValues(() => fieldValues(this.view, this.listing, this.privacy, this.field))
        caption(() => '同一字段符合任一条件即可，不同字段须同时满足。')
        Button(this.previewLabel()).fontSize(14).height(44).width('100%').backgroundColor($r('app.color.primary'))
          .enabled(!!this.value.trim() && !this.listing.filters.some((v: Condition) =>
            v.field === this.field && v.comparison === this.comparison && v.value === this.value.trim()))
          .onClick(() => this.add())
      }.width('100%').padding(12).backgroundColor(tint).borderRadius(19)
    }
    ForEach(this.listing.filters, (item: Condition, i: number) => {
      Row({ space: 8 }) {
        Text(item.label()).fontSize(14).fontColor(accent).layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        glyph($r('sys.symbol.xmark'), accent, 15)
      }.width('100%').constraintSize({ minHeight: 42 }).borderRadius(18).padding({ left: 13, right: 13 })
        .backgroundColor(tint).accessibilityText('移除条件 ' + item.label()).onClick(() => {
          this.listing.filters = this.listing.filters.filter((_: Condition, j: number) => j !== i)
          this.resetResults()
        })
    }, (v: Condition, i: number) => i + ':' + v.label())
    Search({ value: this.listing.search, placeholder: '搜索域名、协议、地址或策略' })
      .height(46).fontColor(ink).placeholderColor(muted).backgroundColor(card)
      .onChange((s: string) => { this.listing.search = s; this.resetResults() })
  }

  @Builder
  private flowRows(rows: () => Flow[]) {
    if (this.useTable() && rows().length) { this.tableRow(new Flow(), true) }
    ForEach(rows().slice(0, this.listing.limit), (f: Flow) => {
      if (f.limited) {
        Text('内容过长，明细已省略').width('100%').fontSize(15).fontColor(muted).padding(16)
          .backgroundColor(card).borderRadius(16).accessibilityGroup(true)
      } else if (this.useTable()) { this.tableRow(f, false) } else { this.line(f) }
    }, (f: Flow) => this.view.epoch + ':' + (f.limited ? 'limited:' + f.id : this.flowKey(f)) + ':' + this.useTable() + ':' +
      this.listing.state + ':' + this.layout.columns.join())
    if (rows().length > this.listing.limit) {
      entryButton('显示更多连接', () => { this.listing.limit += 24 })
    }
  }

  private hostKey(group: RequestHost): string {
    return this.view.epoch + ':' + this.listing.offset + ':' + group.host
  }

  private hostRowKey(group: RequestHost): string {
    const key = this.hostKey(group)
    if (key === this.listing.expandedHost) {
      const visible = group.rows.slice(0, this.listing.limit).map((f: Flow) => this.flowKey(f)).join(',')
      return key + ':open:' + group.rows.length + ':' + group.upload + ':' + group.download + ':' + visible
    }
    return key + ':' + group.rows.length + ':' + group.upload + ':' + group.download
  }

  @Builder
  private hostRows(groups: () => RequestHost[]) {
    caption(() => '按主机汇总本批筛选结果，点按查看关联连接。流量只统计这些连接。')
    ForEach(groups().slice(0, this.listing.limit), (group: RequestHost) => {
      Row({ space: 9 }) {
        Column({ space: 5 }) {
          Text(group.host || '未取得域名').fontSize(15).fontColor(ink).fontWeight(FontWeight.Medium)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text('↓ ' + bytes(group.download) + '     ↑ ' + bytes(group.upload)).fontSize(13).fontColor(muted)
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        Text(group.rows.length + ' 条').fontSize(14).fontColor(accent)
        if (this.listing.expandedHost === this.hostKey(group)) {
          glyph($r('sys.symbol.chevron_down'), accent, 15)
        } else { glyph($r('sys.symbol.chevron_right'), accent, 15) }
      }.width('100%').padding(15).borderRadius(20).accessibilityGroup(true)
        .backgroundColor(this.listing.expandedHost === this.hostKey(group) ? tint : card)
        .onClick(() => {
          const key = this.hostKey(group)
          this.listing.expandedHost = this.listing.expandedHost === key ? '' : key
        })
      if (this.listing.expandedHost === this.hostKey(group)) {
        this.flowRows(() => group.rows)
      }
    }, (group: RequestHost) => this.hostRowKey(group))
    if (groups().length > this.listing.limit) {
      entryButton('显示更多主机', () => { this.listing.limit += 24 })
    }
  }

  @Builder
  private results(rows: () => Flow[]) {
    if (this.view.gap === 'size') {
      caption(() => '已达到明细上限，部分记录已省略。已省略 ' + this.view.omitted + ' 条。')
    } else if (this.view.gap === 'resync') {
      caption(() => this.view.pageVersion === 0 ? '列表已变化，正在重新读取首批。' : '仅显示开启查看后捕获的连接。')
    }
    if (this.listing.offset > 0 || this.view.nextOffset > 0) {
      Row({ space: 7 }) {
        Button('上一批').height(44).fontSize(14).padding({ left: 12, right: 12 })
          .enabled(this.listing.offset > 0).onClick(() => previousPage(this.listing))
        Text('第 ' + (this.listing.previous.length + 1) + ' 批').fontColor(muted)
          .layoutWeight(1).textAlign(TextAlign.Center).maxLines(1).minFontSize(12).maxFontSize(16)
        Button('下一批').height(44).fontSize(14).padding({ left: 12, right: 12 })
          .enabled(this.view.details && this.view.offset === this.listing.offset && this.view.nextOffset > this.listing.offset)
          .onClick(() => { advancePage(this.listing, this.view, this.view.nextOffset) })
      }.width('100%')
    }
    if (!rows().length) {
      Text(this.view.count < 0 ? '连接 VPN 后可查看请求' : !this.view.details || this.listing.offset !== this.view.offset ?
        '正在读取连接' : '暂无匹配的连接').fontColor(ink).fontSize(16).padding(30)
    }
    if (this.view.details && this.listing.offset === this.view.offset) {
      Row({ space: 8 }) {
        Text('本批 ' + rows().length + ' 条连接').fontSize(14).fontColor(muted).layoutWeight(1)
        Button(this.listing.grouped ? '连接列表' : '主机概览').fontSize(14).height(42).backgroundColor(card).fontColor(accent)
          .onClick(() => { this.listing.grouped = !this.listing.grouped; this.resetResults() })
      }.width('100%')
      if (!rows().length && (this.listing.filters.length || this.listing.search)) {
        entryButton('清除筛选', () => this.clearFilters())
      } else if (rows().length > 0 && this.listing.grouped) {
        this.hostRows(() => requestHosts(rows()))
      } else { this.flowRows(rows) }
    }
    caption(() => '按批筛选和排序。最多保留最近 120 条关闭记录，离开页面即清除。')
  }

  build() {
    Column({ space: 10 }) {
      Row() {
        ForEach(['连接', 'DNS'], (label: string, index: number) => {
          Button(label).layoutWeight(1).height(40).fontSize(15)
            .fontColor(this.listing.dns === (index === 1) ? Color.White : muted)
            .backgroundColor(this.listing.dns === (index === 1) ? $r('app.color.primary') : Color.Transparent)
            .onClick(() => { if (index === 1 && this.collecting) this.collect(false)
              this.listing.dns = index === 1
              this.editing = false
              this.value = '' })
        })
      }.padding(4).borderRadius(26).backgroundColor(card).width('100%')
      if (this.privacy) { caption(() => '隐私模式下不显示访问记录。') }
      else if (this.listing.dns) {
        caption(() => '内核未提供逐条 DNS 查询记录，可在连接中查看已知域名和命中规则。')
        entryButton('查看连接', () => { this.listing.dns = false })
      } else if (!this.available) {
        caption(() => '连接 VPN 并核对会话后可查看请求。')
      } else if (this.unavailable) {
        caption(() => '安全的内存通道暂不可用。当前仅显示汇总，未保存连接明细。')
        if (this.collecting) { entryButton('停止查看', () => this.collect(false)) }
      } else if (!this.collecting) {
        caption(() => '查看期间会在内存中显示目标地址、主机和规则。离开页面、锁屏或切到后台后停止查看。')
        entryButton('开始查看新连接', () => this.collect(true), true)
      } else {
        entryButton('停止查看并清除', () => {
          this.editing = false
          this.value = ''
          this.collect(false)
        })
        this.controls()
        this.results(() => this.rows())
      }
    }.width('100%').onSizeChange((_old: SizeOptions, next: SizeOptions) => this.fitList(Number(next.width)))
  }
}

export function flowTime(f: Flow): string {
  return duration((f.end || Date.now()) - f.start)
}

@Component
export struct Logs {
  @Prop @Watch('clearSelection') revision: number
  @Prop rows: EventRow[]
  @Prop dropped: number
  @Prop privacy: boolean
  @State paused: boolean = false
  @State held: EventRow[] = []
  @State level: string = '全部'
  @State filter: string = ''
  @State reverse: boolean = false
  @State limit: number = 30
  @State expanded: number = -1

  private clearSelection(): void {
    this.held = []
    this.expanded = -1
    this.paused = false
  }

  private entries(): EventRow[] {
    const filtered = (this.paused ? this.held : this.rows).filter((r: EventRow) =>
      (this.level === '全部' || r.level === this.level) && r.message.includes(this.filter.trim()))
    return this.reverse ? filtered.reverse() : filtered
  }

  build() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Button(this.paused ? '继续' : '暂停').fontColor(accent).backgroundColor(tint).height(44)
          .onClick(() => { this.held = this.rows.slice(); this.paused = !this.paused })
        Button(this.reverse ? '最早在前' : '最新在前').fontSize(14).fontColor(accent).backgroundColor(card).height(44)
          .onClick(() => { this.reverse = !this.reverse })
        Blank()
        Text(this.entries().length + ' 条').fontColor(muted).fontSize(14)
      }.width('100%')
      TextInput({ placeholder: '筛选客户端诊断', text: this.filter }).backgroundColor(card).height(48)
        .fontColor(ink).onChange((s: string) => { this.filter = s })
      Row() {
        ForEach(['全部', 'Debug', 'Info', 'Warn', 'Error'], (value: string) => {
          Button(value).height(44).padding(1).fontSize(13).layoutWeight(1).fontColor(this.level === value ? accent : muted)
            .backgroundColor(this.level === value ? tint : Color.Transparent).onClick(() => { this.level = value })
        })
      }.width('100%')
      caption(() => '客户端事件 · 已截断 ' + this.dropped + ' 条。为保护订阅凭据，不采集原始内核日志。')
      if (this.privacy) { caption(() => '隐私模式下已隐藏日志。') }
      else if (!this.entries().length) { caption(() => '暂无符合条件的事件') }
      else {
        ForEach(this.entries().slice(0, this.limit), (r: EventRow, i: number) => {
          Column({ space: 7 }) {
            Text(new Date(r.at).toTimeString().slice(0, 8) + '   ·   ' + r.level).fontColor(r.level === 'Error' ?
              $r('app.color.danger') : accent).fontSize(13)
            Text(r.message).fontSize(15).fontColor(ink)
            if (this.expanded === i) { Text('FlClash 客户端 · ' + new Date(r.at).toLocaleString()).fontSize(13).fontColor(muted) }
          }.alignItems(HorizontalAlign.Start).width('100%').backgroundColor(card).borderRadius(18).padding(15)
            .onClick(() => { this.expanded = this.expanded === i ? -1 : i }).accessibilityGroup(true)
        })
        if (this.entries().length > this.limit) { entryButton('显示更多', () => { this.limit += 30 }) }
      }
    }.width('100%')
  }
}

@Component
export struct FlowDetails {
  @Prop flow: Flow
  @Prop canClose: boolean
  @State private info: boolean = false
  addRule: (ip: boolean) => void = () => {}
  disconnect: () => void = () => {}

  private time(at: number): string {
    return at > 0 ? new Date(at).toLocaleString() : '—'
  }

  private rule(): string {
    return ((this.flow.line ? '#' + this.flow.line + '  ' : '') + (this.flow.rule || '未返回规则') +
      ' ' + this.flow.payload).trim()
  }

  @Builder
  private event(name: () => string, detail: () => string) {
    Row({ space: 11 }) {
      Column() {
        Circle().width(10).height(10).fill(accent)
        Divider().vertical(true).height(32).strokeWidth(1).color($r('app.color.hair'))
      }.padding({ top: 5 })
      Column({ space: 5 }) {
        Text(name()).fontSize(14).fontWeight(FontWeight.Medium).fontColor(muted)
        Text(detail()).fontSize(16).fontColor(ink).copyOption(CopyOptions.InApp)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
    }.width('100%').alignItems(VerticalAlign.Top).accessibilityGroup(true)
  }

  @Builder
  private field(name: string, value: () => string) {
    Row({ space: 12 }) {
      Text(name).fontSize(14).fontColor(muted)
      Text(value() || '—').fontSize(15).fontColor(ink).layoutWeight(1).textAlign(TextAlign.End).copyOption(CopyOptions.InApp)
    }.width('100%').constraintSize({ minHeight: 44 }).padding({ top: 7, bottom: 7 }).accessibilityGroup(true)
  }

  build() {
    Column({ space: 12 }) {
      Text(requestAddress(this.flow)).fontSize(19).fontWeight(FontWeight.Bold).fontColor(ink).width('100%')
        .copyOption(CopyOptions.InApp)
      Row() {
        ForEach(['时间线', '信息'], (label: string, i: number) => {
          Button(label).layoutWeight(1).height(40).fontSize(15)
            .fontColor(this.info === (i === 1) ? Color.White : muted)
            .backgroundColor(this.info === (i === 1) ? $r('app.color.primary') : Color.Transparent)
            .onClick(() => { this.info = i === 1 })
        })
      }.width('100%').backgroundColor(card).borderRadius(24).padding(4)
      if (this.info) {
        Column() {
          this.field('协议', () => this.flow.network)
          this.field('主机', () => this.flow.host)
          this.field('来源', () => this.flow.source)
          this.field('目标 IP', () => this.flow.ip)
          this.field('端口', () => this.flow.port.toString())
          this.field('进程归属', () => '当前不可用')
          this.field('关联 DNS 查询', () => '当前不可用')
          this.field('命中规则', () => this.rule())
          this.field('策略链', () => this.flow.chain)
          this.field('链路出口', () => flowField(this.flow, 1) || '未返回')
          if (this.flow.failed) this.field('失败分类', () => failureLabel(this.flow.failureKind))
          this.field('总流量', () => bytes(this.flow.download + this.flow.upload))
          this.field('下载 / 上传', () => bytes(this.flow.download) + ' / ' + bytes(this.flow.upload))
          this.field('时长', () => this.flow.start > 0 && (this.flow.end || this.canClose) ? flowTime(this.flow) : '—')
          this.field('分段耗时', () => '当前不可用')
        }.width('100%').padding(16).borderRadius(20).backgroundColor(card)
      } else {
        Column({ space: 15 }) {
          this.event(() => '创建连接', () => this.time(this.flow.start))
          this.event(() => '命中规则', () => this.rule())
          this.event(() => '策略链', () => this.flow.chain || '未返回策略链')
          this.event(() => this.flow.failed ? '连接失败' : this.flow.end ? '已关闭' : this.canClose ? '活动中' : '最后记录',
            () => this.flow.end ? this.time(this.flow.end) : this.canClose && this.flow.start ? flowTime(this.flow) : '当前批次未返回结束时间')
          this.field('下载 / 上传', () => bytes(this.flow.download) + ' / ' + bytes(this.flow.upload))
        }.width('100%').backgroundColor(card).borderRadius(20).padding(17)
        caption(() => '规则和策略链取自这条连接的记录。修改规则后，请用新请求核对。')
      }
      if (this.flow.host && !/^[0-9.:]+$/.test(this.flow.host) && !this.flow.host.includes(':')) {
        entryButton('为此域名添加规则', () => this.addRule(false))
      } else {
        caption(() => '未取得可用域名。多个网站可能共用一个 IP，添加 IP 规则会影响它们。')
      }
      if (/^[0-9.]+$/.test(this.flow.ip)) {
        entryButton('为目标 IP 添加规则', () => this.addRule(true))
      }
      if (this.canClose && !this.flow.end) {
        Button('关闭此连接').width('100%').height(48).fontColor($r('app.color.danger')).backgroundColor(card)
          .onClick(() => this.disconnect())
      }
    }.width('100%')
  }
}
