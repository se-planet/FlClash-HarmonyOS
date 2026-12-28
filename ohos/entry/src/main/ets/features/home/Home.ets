import { nodeTone } from '../../domain/NodeResults'
import { HomeProfile, quotaPercent } from '../../domain/State'
import { glyph } from '../../ui/Controls'
import { services, serviceTitles, Layout, TrafficSummary, Point, ProbeItem, visible, duration, bytes, probeLabel, siteLimit, siteTitle } from '../../domain/Dashboard'
import { TrafficCard } from './TrafficCard'
import { PowerControl, powerControl } from './PowerControl'

const ink: Resource = $r('app.color.ink')
const muted: Resource = $r('app.color.muted')
const accent: Resource = $r('app.color.accent')
const card: Resource = $r('app.color.card')
const tint: Resource = $r('app.color.tint')
const surface: Resource = $r('app.color.surface')
const good: Resource = $r('app.color.good')
const hair: Resource = $r('app.color.hair')
const modes: string[] = ['rule', 'global', 'direct']
const labels: string[] = ['规则', '全局', '直连']

// Use only the flag already present in the node's label. No lookup or inferred location.
function nodeBadge(name: string): string {
  const flag = /(?:\uD83C[\uDDE6-\uDDFF]){2}/.exec(name)
  if (!flag) return ''
  return String.fromCharCode(flag[0].charCodeAt(1) - 0xDDE6 + 65, flag[0].charCodeAt(3) - 0xDDE6 + 65)
}

function exitSummary(value: string): string[] {
  const result = /^(IPv[46]) 请求 · 网站看到 ([A-Z]{2}) · (IPv[46]) · (.+)$/.exec(value)
  return result ? [result[1], result[2], result[3], result[4]] : []
}

@Component
export struct Home {
  @Prop editing: boolean = false
  @Prop localAddress: string = ''
  removeCard: (name: string) => void = () => {}
  @Prop profile: HomeProfile
  @Prop dual: boolean
  @Prop nickname: string
  @Prop nextName: string
  @Prop privacy: boolean
  @Prop draft: boolean
  @Prop phase: string
  @Prop status: string
  @Prop since: number
  @Prop problem: string
  @Prop group: string
  @Prop node: string
  @Prop leaf: string
  @Prop mode: string
  @Prop delay: string
  @Prop lastExit: string
  @Prop checking: boolean
  @Prop network: string
  @Prop system: string
  @Prop layout: Layout
  @Prop view: TrafficSummary
  @Prop points: Point[]
  @Prop platformResults: ProbeItem[]
  checkPlatforms: (items: string[]) => void = () => {}
  @Prop websites: ProbeItem[]
  @Prop split: boolean
  @Prop compact: boolean = false
  @State private contentWidth: number = 0
  @Prop busy: boolean
  @Prop progress: string
  @Prop siteAction: string
  @Prop serviceAction: string
  toggleTests: (kind: string) => void = () => {}
  navigate: (key: string) => void = () => {}
  choose: (seconds: number) => void = () => {}
  change: (mode: string) => void = () => {}
  test: (sites: string[]) => void = () => {}

  private show(name: string): boolean { return visible(this.layout, name) }
  private label(name: string): string { return this.privacy ? '已隐藏' : name }
  private fitCards(width: number): void {
    if (width > 0) this.contentWidth = width
  }

  // The rail and outer padding already occupy part of the unfolded window.
  private tight(): boolean {
    const width = this.split ? this.contentWidth * 0.49 : this.contentWidth
    return this.compact || (width > 0 && width < 312)
  }
  private marginX(): number { return this.tight() ? 11 : this.split ? 18 : 15 }
  private heroSize(): number { return this.tight() ? 12 : 14 }
  private ringSize(): number { return this.tight() ? 64 : this.split ? 86 : 76 }

  private control(): PowerControl {
    return powerControl(this.phase, !!this.profile.id, this.profile.source === '示例')
  }

  private powerColor(): Resource {
    if (this.phase === 'active') return good
    if (this.control().icon === 'warning') return $r('app.color.moderate')
    return this.control().enabled ? accent : muted
  }

  private caption(): string {
    if (this.phase === 'unknown') return '请检查系统 VPN 状态'
    if (this.phase === 'starting') return this.status === '等待网络恢复' ? '网络恢复后会尝试重连' : '正在连接，请稍候'
    if (this.phase === 'stopping' || this.phase === 'changing') return '请等待系统确认'
    if (!this.profile.id) return '导入订阅或本地文件'
    if (this.profile.source === '示例') return '示例仅供离线自检'
    return this.phase === 'failed' ? '请检查网络后重试' : '点击查看配置详情'
  }

  private usage(): string {
    if (this.privacy || this.profile.source !== '订阅') return ''
    return this.profile.usage || ''
  }

  private amount(): string {
    if (this.privacy) return '用量已隐藏'
    if (this.profile.source !== '订阅') return this.profile.nodes + ' 个节点'
    return this.usage().startsWith('已用 ') ? this.usage().split(' · ')[0] : '未提供用量'
  }

  private expiry(): string {
    if (this.privacy) return ''
    if (this.profile.source !== '订阅') return this.profile.rules + ' 条规则'
    const items = this.usage().split(' · ')
    return this.usage().endsWith('到期') ? items[items.length - 1] : ''
  }

  private siteResult(name: string): string {
    const row = this.websites.find((p: ProbeItem) => p.name === name)
    return row ? probeLabel(row, false) : '未测试'
  }

  private exitPart(index: number): string {
    return this.privacy ? '已隐藏' : exitSummary(this.lastExit)[index] || '—'
  }

  private canCheck(): boolean {
    return this.phase === 'active' && !this.checking && !this.privacy && this.profile.scopeMode !== 'only'
  }

  @Builder
  private heading(icon: Resource, name: string) {
    glyph(icon, accent, this.compact ? 16 : 18)
    Text(name).fontColor(ink).fontSize(this.compact ? 15 : 16).fontWeight(FontWeight.Bold).layoutWeight(1)
      .minFontSize(12).maxFontSize(this.compact ? 15 : 16).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
  }

  @Builder
  private action(text: string, target: string, arrow: boolean = false) {
    Row({ space: 2 }) {
      if (target === '切换配置') { glyph($r('sys.symbol.arrow_left_arrow_right'), accent, 14) }
      Text(text).fontColor(accent).fontSize(this.heroSize()).fontWeight(FontWeight.Medium).maxLines(1)
      if (arrow) { glyph($r('sys.symbol.chevron_right'), accent, 11) }
    }.height(40).constraintSize({ minWidth: 40 }).justifyContent(FlexAlign.Center)
      .onClick(() => this.navigate(target)).accessibilityGroup(true).accessibilityText(text)
  }

  @Builder
  private title(icon: Resource, name: string, action: string, target: string, arrow: boolean = false) {
    Row({ space: 6 }) {
      this.heading(icon, name)
      this.action(action, target, arrow)
    }.width('100%')
  }

  @Builder
  private subtitle(text: () => string) {
    Text(text()).fontColor(muted).fontSize(this.compact ? 11 : 12).maxLines(3)
      .textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%').lineHeight(this.compact ? 16 : 18)
  }

  @Builder
  private power() {
    Button({ type: ButtonType.Normal }) {
      Column({ space: 5 }) {
        Stack() {
          if (this.control().icon === 'stop') {
            Stack() {}.width(this.tight() ? 20 : 24).height(this.tight() ? 20 : 24).borderRadius(5).backgroundColor(surface)
          } else if (this.control().icon === 'progress') {
            LoadingProgress().color(this.powerColor()).width(28).height(28)
          } else if (this.control().icon === 'warning') {
            glyph($r('sys.symbol.exclamationmark_circle'), this.powerColor(), this.tight() ? 26 : 32)
          } else if (this.control().icon === 'plus') {
            glyph($r('sys.symbol.plus'), accent, this.tight() ? 24 : 30)
          } else if (this.layout.playButton) {
            glyph($r('sys.symbol.play_fill'), accent, this.tight() ? 21 : 26)
          } else { glyph($r('sys.symbol.power'), accent, this.tight() ? 26 : 32) }
        }.width(this.ringSize() - 8).height(this.ringSize() - 8)
          .backgroundColor(this.phase === 'active' ? good : this.control().icon === 'warning' || !this.control().enabled ? surface : tint)
          .border({ width: this.phase === 'active' ? 0 : 2, radius: this.ringSize(), color: this.powerColor() })
        Text(this.control().label).fontSize(13).fontColor(this.powerColor()).fontWeight(FontWeight.Medium)
          .width('100%').textAlign(TextAlign.Center).minFontSize(11).maxFontSize(14).maxLines(1)
      }.width('100%')
    }.width(this.ringSize()).height(this.ringSize() + 18).padding(0).borderRadius(18).backgroundColor(Color.Transparent)
      .enabled(!this.busy && this.control().enabled)
      .accessibilityGroup(true).accessibilityText(this.control().enabled ? this.status + '，' + this.control().label : this.status)
      .onClick(() => this.navigate('power'))
  }

  private exitTitle(): string {
    if (!this.profile.id) return this.control().icon === 'plus' ? '添加配置' : 'VPN 连接'
    if (this.phase !== 'active') return this.nickname
    if (this.privacy) return '出口已隐藏'
    if (this.layout.showExit === false) return this.leaf || this.nickname
    if (this.checking) return '正在检测出口'
    if (this.profile.scopeMode === 'only') return '仅接管所选应用'
    if (this.exitPart(1) !== '—') return this.exitPart(1) + ' · ' + this.exitPart(2)
    return this.lastExit ? '检测失败，轻触重试' : '检测出口'
  }

  @Builder
  private hero() {
    Column() {
      Row({ space: 8 }) {
        Column({ space: 6 }) {
          Row({ space: 6 }) {
            glyph($r('sys.symbol.average_speed'), muted, 15)
            Text('状态').fontSize(14).fontWeight(FontWeight.Bold).fontColor(ink)
            Row({ space: 4 }) {
              Circle().width(6).height(6).fill(this.phase === 'active' ? good : muted)
              Text(this.phase === 'active' ? '运行中' : this.status).fontSize(11).fontWeight(FontWeight.Medium)
                .fontColor(this.phase === 'active' ? good : muted).maxLines(1)
            }.backgroundColor(this.phase === 'active' ? '#201FB885' : surface).borderRadius(12)
              .padding({ left: 7, right: 7, top: 3, bottom: 3 })
          }
          Row({ space: 9 }) {
            Stack() {
              if (this.phase !== 'active' && !this.privacy && nodeBadge(this.leaf)) {
                Text(nodeBadge(this.leaf)).fontSize(13).fontColor(accent).fontWeight(FontWeight.Bold)
              } else if (this.phase === 'active' && this.layout.showExit !== false && this.exitPart(1) !== '—' && !this.privacy) {
                Text(this.exitPart(1)).fontSize(13).fontColor(accent).fontWeight(FontWeight.Bold)
              } else { glyph($r('sys.symbol.worldclock'), accent, 19) }
            }.width(36).height(36).borderRadius(18).backgroundColor(tint)
            Column({ space: 2 }) {
              Text(this.exitTitle()).fontSize(this.tight() ? 16 : 18).fontWeight(FontWeight.Bold).fontColor(ink)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(this.phase === 'active' ? this.layout.showExit === false ? this.nickname : this.label(this.leaf) + (this.exitPart(1) !== '—' && !this.privacy ?
                ' · Cloudflare' : '') : this.caption()).fontColor(muted).fontSize(12).maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          }.width('100%').constraintSize({ minHeight: 44 }).accessibilityGroup(true)
            .onClick(() => this.navigate(!this.profile.id ? this.control().icon === 'plus' ? '添加配置' : '连接诊断' :
              this.canCheck() && this.layout.showExit !== false ? '检查出口' :
              this.phase === 'active' ? '连接诊断' : '当前配置详情'))
          Text((this.phase === 'active' && this.since && this.view.at >= this.since ?
            '已连接 ' + duration(this.view.at - this.since) + '  ·  ' : '') + (this.profile.id ? this.profile.scope : '未配置'))
            .fontColor(muted).fontSize(12).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        if (this.editing) {
          this.tool($r('sys.symbol.gearshape'), '状态卡设置', '状态卡设置', () => true)
        } else { this.power() }
      }.padding({ left: this.marginX(), right: this.marginX(), top: 11, bottom: 11 }).width('100%')
      if (this.nextName) { this.banner(() => '下次使用 · ' + this.nextName, '取消预选', 'cancelNext') }
      if (this.draft) { this.banner(() => '新版本待生效', '查看更改', '待生效配置') }
      if (this.problem) { this.banner(() => this.problem, '诊断', '连接诊断') }
    }.width('100%')
  }

  @Builder
  private smallTitle(icon: Resource, title: string) {
    Row({ space: 6 }) {
      glyph(icon, muted, 15)
      Text(title).fontColor(ink).fontWeight(FontWeight.Bold).fontSize(14).layoutWeight(1)
      if (title === '配置' && this.profile.source === '订阅' && !this.editing) {
        Stack() { glyph($r('sys.symbol.arrow_clockwise'), muted, 16) }.width(38).height(22)
          .responseRegion({ x: -2, y: -10, width: 42, height: 42 })
          .onClick(() => this.navigate('单独更新')).enabled(!this.busy).accessibilityText('更新当前订阅')
      }
      if (title === '配置' || title === '策略组') { glyph($r('sys.symbol.chevron_right'), muted, 13) }
    }.width('100%').constraintSize({ minHeight: 20 })
  }

  @Builder
  private speed() {
    Column({ space: 8 }) {
      this.smallTitle($r('sys.symbol.average_speed'), '网络速度')
      Row({ space: 8 }) {
        TrafficCard({ view: this.view, points: this.points, period: this.layout.period, split: this.split,
          offline: this.phase === 'idle' || this.phase === 'failed', directionIndex: 1 }).layoutWeight(1)
        TrafficCard({ view: this.view, points: this.points, period: this.layout.period, split: this.split,
          offline: this.phase === 'idle' || this.phase === 'failed', directionIndex: 2 }).layoutWeight(1)
      }.width('100%')
    }.width('100%').padding({ left: this.marginX(), right: this.marginX(), top: 10, bottom: 11 })
      .onClick(() => this.navigate('流量统计'))
  }

  @Builder
  private config() {
    Column({ space: 5 }) {
      this.smallTitle($r('sys.symbol.doc_text'), '配置')
      Row({ space: 4 }) {
        Text(this.profile.id ? this.nickname : '添加配置').fontSize(16).fontWeight(FontWeight.Bold).fontColor(ink)
          .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(!this.profile.id ? '' : this.phase === 'active' ? '使用中' : '已选择').fontSize(12).fontColor(muted)
      }.width('100%')
      if (this.profile.id) {
        this.detailLine(() => this.expiry() || this.profile.source, () => this.amount())
        if (quotaPercent(this.usage()) >= 0) {
          Stack({ alignContent: Alignment.Start }) {
            Row().width(quotaPercent(this.usage()) + '%').height(4).borderRadius(2)
              .linearGradient({ angle: 90, colors: [['#8871F6', 0], ['#E698C4', 0.54], ['#FF9B7F', 1]] })
          }.width('100%').height(4).borderRadius(2).backgroundColor(hair)
            .accessibilityGroup(true).accessibilityText('已用 ' + quotaPercent(this.usage()).toFixed(1) + '%')
        }
      } else { this.subtitle(() => '从链接、文件或二维码导入') }
    }.width('100%').padding({ left: this.marginX(), right: this.marginX(), top: 9, bottom: 11 })
      .onClick(() => this.navigate('配置摘要'))
  }

  @Builder
  private strategy() {
    Column({ space: 6 }) {
      this.smallTitle($r('sys.symbol.arrow_triangle_divide'), '策略组')
      Row({ space: 6 }) {
        Text(this.profile.groups + ' 个').fontSize(21).fontWeight(FontWeight.Bold).fontColor(ink)
        Column({ space: 2 }) {
          Text(this.mode === 'direct' ? '直连' : this.label(this.leaf || this.node)).fontSize(15)
            .fontColor(ink).fontWeight(FontWeight.Bold).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.mode === 'direct' ? '已暂停分流' : this.label(this.group) + ' · ' + (this.delay || '未测速'))
            .fontColor(muted).fontSize(12).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.alignItems(HorizontalAlign.End).layoutWeight(1)
      }.width('100%')
    }.width('100%').padding({ left: this.marginX(), right: this.marginX(), top: 10, bottom: 11 })
      .onClick(() => this.navigate('快捷代理')).accessibilityGroup(true)
  }

  @Builder
  private detailLine(left: () => string, right: () => string) {
    Row({ space: 4 }) {
      Text(left()).fontColor(muted).fontSize(this.compact ? 11 : 12).layoutWeight(1).maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(right()).fontColor(ink).fontSize(this.tight() ? 11 : 12).fontWeight(FontWeight.Medium)
        .constraintSize({ maxWidth: '62%' }).maxLines(2).textAlign(TextAlign.End).textOverflow({ overflow: TextOverflow.Ellipsis })
    }.width('100%').constraintSize({ minHeight: 17 }).accessibilityGroup(true)
  }

  @Builder
  private banner(message: () => string, action: string, target: string) {
    Row({ space: 8 }) {
      Text(message()).fontSize(this.heroSize()).fontColor(ink).layoutWeight(1).maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(action).fontSize(this.heroSize()).fontColor(accent).fontWeight(FontWeight.Medium)
      glyph($r('sys.symbol.chevron_right'), accent, 11)
    }.padding({ left: this.marginX(), right: this.marginX(), top: 6, bottom: 6 }).constraintSize({ minHeight: 44 })
      .width('100%').backgroundColor(tint).onClick(() => this.navigate(target)).accessibilityGroup(true)
  }

  private badgeTone(value: string): string {
    if (!value.endsWith(' ms')) return 'none'
    return nodeTone(Number.parseInt(value))
  }

  private badgeColor(value: string): ResourceColor {
    const tone = this.badgeTone(value)
    if (tone === 'fast') return $r('app.color.fast')
    if (tone === 'moderate') return $r('app.color.moderate')
    return tone === 'slow' ? $r('app.color.slow') : muted
  }

  private badgeTint(value: string): ResourceColor {
    const tone = this.badgeTone(value)
    if (tone === 'fast') return '#191FB885'
    if (tone === 'moderate') return '#1FDF970F'
    return tone === 'slow' ? '#19E55642' : surface
  }

  @Builder
  private badge(value: () => string) {
    Row({ space: 4 }) {
      if (value().endsWith(' ms')) { Circle().width(6).height(6).fill(this.badgeColor(value())) }
      Text(value()).fontColor(this.badgeColor(value())).fontWeight(FontWeight.Medium)
        .fontSize(this.compact ? 11 : 13).maxLines(1)
    }.padding({ left: this.compact ? 7 : 10, right: this.compact ? 7 : 10, top: 5, bottom: 5 }).borderRadius(16)
      .backgroundColor(this.badgeTint(value())).accessibilityGroup(true)
  }

  @Builder
  private tool(icon: Resource, label: string, target: string, enabled: () => boolean) {
    Stack() { glyph(icon, accent, this.compact ? 16 : 18) }
      .width(this.compact ? 32 : 36).height(this.compact ? 32 : 36).borderRadius(20).backgroundColor(surface)
      .onClick(() => this.navigate(target)).accessibilityText(label).enabled(enabled()).opacity(enabled() ? 1 : 0.52)
      .responseRegion({ x: -2, y: -4, width: this.compact ? 36 : 40, height: this.compact ? 40 : 44 })
  }

  @Builder
  private networkButton(icon: Resource, name: string, target: string) {
    Row({ space: this.compact ? 3 : 5 }) {
      glyph(icon, accent, this.compact ? 14 : 16)
      Text(name).fontColor(accent).minFontSize(11).maxFontSize(this.heroSize()).maxLines(1).fontWeight(FontWeight.Medium)
        .flexShrink(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    }.layoutWeight(1).height(44).borderRadius(22).backgroundColor(tint).justifyContent(FlexAlign.Center)
      .onClick(() => this.navigate(target)).enabled(target !== 'power' || (!this.busy && this.phase !== 'stopping'))
      .accessibilityGroup(true).accessibilityText(name)
  }

  @Builder
  private networkCard() {
    Column({ space: 6 }) {
      this.title($r('sys.symbol.network_acceleration'), 'VPN', '连接诊断', '连接诊断')
      Row({ space: 7 }) {
        this.networkButton($r('sys.symbol.checkmark_shield'), 'VPN 隧道', 'power')
        this.networkButton($r('sys.symbol.square_grid_2x2'), '按应用分流', '按应用分流')
      }.width('100%')
      this.subtitle(() => this.profile.scope + (this.dual ? ' · 可检测实际出口' : ' · 部分流量可能不经过 VPN'))
    }.padding({ left: this.marginX(), right: this.marginX(), top: 8, bottom: 13 }).width('100%')
  }

  @Builder
  private modeCard() {
    Column({ space: 7 }) {
      this.smallTitle($r('sys.symbol.arrow_triangle_divide'), '出站')
      Row({ space: 6 }) {
        ForEach(labels, (name: string, i: number) => {
          Column({ space: 2 }) {
            SymbolGlyph(i === 0 ? $r('sys.symbol.arrow_triangle_divide') : i === 1 ? $r('sys.symbol.worldclock') :
              $r('sys.symbol.arrow_right')).fontSize(16).fontColor([this.mode === modes[i] ? accent : ink])
              .accessibilityLevel('no')
            Text(name).fontSize(12).fontWeight(FontWeight.Medium).fontColor(this.mode === modes[i] ? accent : ink)
          }.layoutWeight(1).constraintSize({ minHeight: 45 }).justifyContent(FlexAlign.Center)
            .backgroundColor(this.mode === modes[i] ? tint : surface)
            .border({ width: 1, color: this.mode === modes[i] ? '#558F6DEA' : Color.Transparent, radius: 17 })
            .onClick(() => { if (this.mode !== modes[i]) this.change(modes[i]) })
            .enabled(!this.busy && !!this.profile.id).accessibilityGroup(true).accessibilitySelected(this.mode === modes[i])
            .accessibilityText(name + '模式')
        })
      }.width('100%')
    }.padding({ left: this.marginX(), right: this.marginX(), top: 10, bottom: 11 }).width('100%')
  }

  private memoryLabel(): string {
    if (this.view.rss <= 0 || !this.view.rssAt || this.view.at < this.view.rssAt || this.view.at - this.view.rssAt > 15000) return '—'
    const time = new Date(this.view.rssAt)
    return bytes(this.view.rss) + ' · ' + time.getHours().toString().padStart(2, '0') + ':' +
      time.getMinutes().toString().padStart(2, '0') + ':' + time.getSeconds().toString().padStart(2, '0')
  }

  @Builder
  private detail(key: string, value: () => string, target: string = '', line: boolean = true) {
    Row({ space: 6 }) {
      Text(key).fontSize(this.heroSize()).fontColor(ink).fontWeight(FontWeight.Medium)
      Text(value()).layoutWeight(1).fontSize(this.heroSize()).fontColor(muted).textAlign(TextAlign.End)
        .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (target) { glyph($r('sys.symbol.chevron_right'), muted, 12) }
    }.width('100%').constraintSize({ minHeight: this.compact ? 42 : 46 }).accessibilityGroup(true)
      .onClick(() => { if (target) this.navigate(target) })
    if (line) { Divider().color(hair).strokeWidth(0.7) }
  }

  @Builder
  private sites() {
    Row({ space: 6 }) {
      this.heading($r('sys.symbol.waveform_path_ecg_magnifyingglass'), '网站测试')
      if (!this.privacy) {
        Text(this.siteAction === 'cancel' ? '取消检测' : '全部测试').fontColor(accent).fontSize(this.heroSize()).height(42)
          .fontWeight(FontWeight.Medium).enabled(!!this.siteAction)
          .opacity(this.siteAction ? 1 : 0.45).onClick(() => this.toggleTests('site'))
        this.tool($r('sys.symbol.plus'), '添加测试网站', '添加网站',
          () => !this.progress && this.layout.websites.length < siteLimit)
      }
    }.width('100%').constraintSize({ minHeight: 42 })
    if (this.privacy) { this.subtitle(() => '已隐藏测试目标') }
    else {
      if (this.siteAction === 'cancel') { this.subtitle(() => this.progress) }
      else if (this.phase !== 'active') { this.subtitle(() => '请连接 VPN 后再检测') }
      ForEach(this.layout.websites.slice(0, 4), (url: string) => {
        Row({ space: 7 }) {
          Text(siteTitle(url)).fontSize(this.heroSize()).fontColor(ink).fontWeight(FontWeight.Medium).layoutWeight(1)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          this.badge(() => this.siteResult(url))
          Stack() { glyph($r('sys.symbol.arrow_clockwise'), accent, this.compact ? 16 : 18) }
            .width(this.compact ? 32 : 36).height(this.compact ? 32 : 36).borderRadius(20).backgroundColor(surface)
            .opacity(this.siteAction === 'start' ? 1 : 0.45)
        }.width('100%').height(this.compact ? 44 : 46).onClick(() => this.test([url]))
          .enabled(this.siteAction === 'start').accessibilityGroup(true)
          .accessibilityText('测试 ' + siteTitle(url) + '，' + this.siteResult(url))
      }, (url: string) => url)
      if (!this.layout.websites.length) { this.subtitle(() => '点右上角的加号添加测试网站') }
    }
    Row({ space: 3 }) {
      Text(!this.privacy && this.layout.websites.length > 4 ? '查看全部 ' + this.layout.websites.length + ' 项' : '管理网站与解锁测试')
        .fontSize(this.heroSize()).fontColor(accent).fontWeight(FontWeight.Medium)
      glyph($r('sys.symbol.chevron_right'), accent, 11)
    }.width('100%').height(42).onClick(() => this.navigate('全部网站')).accessibilityGroup(true)
  }

  @Builder
  private ip() {
    this.title($r('sys.symbol.network_acceleration'), 'IP 信息', '诊断', '连接诊断', true)
    if (this.privacy) { this.subtitle(() => '已隐藏出口信息') }
    else {
      this.detail('出口协议', () => this.exitPart(2))
      this.detail('所在地区', () => this.exitPart(1))
      this.detail('检测时间', () => this.exitPart(3), '', false)
      if (this.profile.scopeMode === 'only') {
        this.subtitle(() => '仅接管所选应用时，请在对应应用中验证。')
      } else {
        this.subtitle(() => this.lastExit && !exitSummary(this.lastExit).length ? this.lastExit :
          this.phase !== 'active' ? '启动 VPN 后可手动检测本应用的出口。' :
            (this.exitPart(0) === '—' ? '手动请求 www.cloudflare.com，查看出口地区和 IP 版本。' :
              '上次为 ' + this.exitPart(0) + ' 请求，仅反映 Cloudflare 看到的出口。'))
      }
      Row({ space: 6 }) {
        Button(this.checking ? '检测中' : this.dual ? '检测 IPv4' : '检测 IPv4 出口').fontSize(this.heroSize())
          .padding({ left: 5, right: 5 }).fontColor(accent).height(44).layoutWeight(1).backgroundColor(tint)
          .enabled(this.canCheck()).onClick(() => this.navigate('检查出口'))
        if (this.dual && !this.checking) {
          Button('检测 IPv6').fontSize(this.heroSize()).padding({ left: 5, right: 5 })
            .fontColor(accent).height(44).layoutWeight(1).backgroundColor(tint)
            .enabled(this.canCheck()).onClick(() => this.navigate('检查IPv6出口'))
        }
      }.width('100%').margin({ top: 10 })
    }
  }

  @Builder
  private info(which: string) {
    Column() {
      if (which === '网站测试') { this.sites() }
      else if (which === 'IP 信息') { this.ip() }
      else if (which === '内核信息') {
        this.title($r('sys.symbol.slider_horizontal_2'), which, '运行时', '运行时配置', true)
        this.detail('Concord', () => this.status)
        this.detail('活跃连接', () => this.view.count >= 0 ? this.view.count + ' 条' : '—', '连接管理')
        this.detail('内核进程内存', () => this.memoryLabel(), '', false)
      } else {
        this.title($r('sys.symbol.info_circle'), which, '诊断', '诊断预览', true)
        this.detail('系统', () => this.system.split('·')[0].trim())
        this.detail('应用', () => this.system.split('·')[1]?.trim() || 'FlClash', '关于 FlClash')
        this.detail('网络类型', () => this.network, '', false)
      }
    }.padding({ left: this.marginX(), right: this.marginX(), top: 10, bottom: 12 }).width('100%')
  }

  private serviceText(key: string): string {
    const row = this.platformResults.find((p: ProbeItem) => p.name === key)
    return row ? probeLabel(row, true) : '未检测'
  }

  @Builder
  private extra(name: string) {
    Column() {
      this.title($r('sys.symbol.waveform'), name, name === '服务状态' ? '检测' : name === '连接统计' ? '请求' : '诊断',
        name === '服务状态' ? '服务状态' : name === '连接统计' ? '连接管理' : '诊断预览', true)
      if (name === '内网 IP') {
        this.detail(this.network, () => this.privacy ? '已隐藏' : this.localAddress || '暂未取得', '', false)
      } else if (name === '内存信息') {
        this.detail('内核进程', () => this.memoryLabel(), '', false)
      } else if (name === '连接统计') {
        this.detail('活跃连接', () => this.view.count >= 0 ? this.view.count + ' 条' : '—', '连接管理', false)
      } else if (this.privacy) {
        this.subtitle(() => '已隐藏检测目标')
      } else {
        if (this.serviceAction === 'cancel') { this.subtitle(() => this.progress) }
        else if (this.phase !== 'active') { this.subtitle(() => '请连接 VPN 后再检测') }
        ForEach(services.slice(0, 4), (key: string, i: number) => {
          Row() {
            Text(serviceTitles[i]).fontSize(14).fontColor(ink).layoutWeight(1)
            Text(this.serviceText(key)).fontSize(13).fontColor(muted)
            glyph($r('sys.symbol.arrow_clockwise'), this.serviceAction === 'start' ? accent : muted, 16)
          }.width('100%').height(44).onClick(() => this.checkPlatforms([key])).enabled(this.serviceAction === 'start')
        }, (key: string) => key)
        Button(this.serviceAction === 'cancel' ? '取消检测' : '全部检测').width('100%').height(44).fontSize(14)
          .backgroundColor(tint).fontColor(accent).enabled(!!this.serviceAction).onClick(() => this.toggleTests('service'))
      }
    }.padding({ left: this.marginX(), right: this.marginX(), top: 8, bottom: 10 }).width('100%')
  }

  @Builder
  private cell(name: string) {
    if (name === '状态') { this.hero() }
    else if (name === '网络速度') { this.speed() }
    else if (name === '配置') { this.config() }
    else if (name === '策略组') { this.strategy() }
    else if (name === 'VPN') { this.networkCard() }
    else if (name === '出站') { this.modeCard() }
    else if (name === '流量统计') {
      TrafficCard({ view: this.view, points: this.points, period: this.layout.period, split: this.split,
        choose: this.choose, connections: () => this.navigate('连接管理') })
    } else if (['服务状态', '连接统计', '内网 IP', '内存信息'].includes(name)) { this.extra(name) }
    else { this.info(name) }
  }

  @Builder
  private single(name: string, half: boolean = false) {
    Stack({ alignContent: Alignment.TopEnd }) {
      Column() { this.cell(name) }.width('100%').enabled(!this.editing || name === '状态')
        .padding({ right: this.editing && name !== '状态' ? 35 : 0 })
      if (this.editing && name !== '状态') {
        Stack() { glyph($r('sys.symbol.minus_circle'), $r('app.color.dialog_destructive'), 22) }
          .width(44).height(44).onClick(() => this.removeCard(name)).accessibilityText('移除' + name)
      }
    }.width(half ? '49%' : '100%').backgroundColor(card).borderRadius(22).clip(true)
      .shadow({ radius: 10, color: '#09383267', offsetY: 3 })
  }

  private shown(name: string): boolean {
    if (name === '状态') return true
    if (!this.profile.id && (name === '策略组' || name === '出站') && !this.editing) return false
    return this.show(name)
  }

  @Builder
  private pair(a: string, b: string) {
    if (this.split && this.shown(a) && this.shown(b)) {
      Flex({ direction: FlexDirection.Row, justifyContent: FlexAlign.SpaceBetween, alignItems: ItemAlign.Stretch }) {
        this.single(a, true)
        this.single(b, true)
      }.width('100%')
    } else {
      if (this.shown(a)) { this.single(a) }
      if (this.shown(b)) { this.single(b) }
    }
  }

  build() {
    Column({ space: this.split ? 14 : 10 }) {
      this.pair('状态', '网络速度')
      this.pair('出站', '配置')
      this.pair('策略组', 'VPN')
      this.pair('服务状态', '连接统计')
      this.pair('内网 IP', '内存信息')
      if (this.show('流量统计')) { this.single('流量统计') }
      this.pair('网站测试', 'IP 信息')
      this.pair('内核信息', '系统信息')
      if (this.editing) {
        Button('添加卡片').fontSize(15).fontColor(accent).height(46).backgroundColor(tint).width('100%')
          .onClick(() => this.navigate('添加卡片'))
      }
    }.width('100%').onSizeChange((_old: SizeOptions, next: SizeOptions) => this.fitCards(Number(next.width)))
  }
}
