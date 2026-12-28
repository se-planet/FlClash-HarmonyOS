import { Vault } from '../../storage/Vault'
import { HistoryPanel } from './HistoryPanel'
import { FeedbackCard } from '../../ui/Feedback'
import { Flow, TrafficSummary, bytes } from '../../domain/Dashboard'
import { UsageDay } from '../../domain/Usage'
import { UsageBin, UsageWindow, TrafficRank, rankTraffic, dayAt, localDay, shiftDay, usageWindow } from './UsageWindow'
import { entryButton, caption, glyph } from '../../ui/Controls'

const ink: Resource = $r('app.color.ink')
const muted: Resource = $r('app.color.muted')
const accent: Resource = $r('app.color.accent')
const tint: Resource = $r('app.color.tint')
const card: Resource = $r('app.color.card')
const upload: Resource = $r('app.color.fast')

@Component
export struct TrafficStats {
  vault: Vault = new Vault()
  @Prop privacy: boolean = true
  @Prop available: boolean = false
  @Prop collecting: boolean = false
  @Prop rows: Flow[] = []
  collect: (enabled: boolean) => void = () => {}
  @State private field: number = 0
  @Prop sample: TrafficSummary
  @Prop @Watch('refreshRange') history: UsageDay[]
  @State @Watch('refreshRange') private period: number = 0
  @State @Watch('refreshRange') private anchor: string = ''
  private firstDetail: string = ''
  @State private picked: string = ''

  @State private report: UsageWindow = new UsageWindow()

  aboutToAppear(): void {
    this.refreshRange()
  }

  private today(): string {
    return localDay(new Date())
  }

  private refreshRange(): void {
    const today = this.today()
    const next = usageWindow(this.history, this.anchor || today, this.period, today)
    if (!this.privacy && this.firstDetail && this.firstDetail < next.first) {
      next.first = this.firstDetail
      next.earlier = next.first < next.start
    }
    this.report = next
  }

  private step(delta: number): void {
    const day = shiftDay(this.anchor || this.today(), this.period, delta)
    this.anchor = day >= shiftDay(this.today(), this.period, 0) ? '' : day
    this.picked = ''
  }

  private label(range: UsageWindow): string {
    if (range.start === range.end) return range.start
    return range.start + ' 至 ' + range.end
  }

  private chooseDate(range: UsageWindow): void {
    const today = this.today()
    this.getUIContext().showDatePickerDialog({
      start: dayAt(range.first), end: dayAt(today), selected: dayAt(this.anchor || today),
      onDateAccept: (value: Date) => {
        const next = localDay(value)
        if (next < range.first || next > this.today()) return
        this.anchor = next === this.today() ? '' : next
        this.picked = ''
      }
    })
  }

  @Builder
  private metric(title: string, value: () => number, color: ResourceColor) {
    Column({ space: 4 }) {
      Text(title).fontSize(13).fontColor(muted)
      Text(bytes(value())).fontSize(17).fontWeight(FontWeight.Medium).fontColor(color)
    }.layoutWeight(1).alignItems(HorizontalAlign.Start).accessibilityGroup(true)
  }

  @Builder
  private stepButton(delta: number, available: () => boolean) {
    Stack() {
      glyph(delta < 0 ? $r('sys.symbol.chevron_left') : $r('sys.symbol.chevron_right'), ink, 15)
    }.width(40).height(40).borderRadius(20).backgroundColor(tint).enabled(available()).opacity(available() ? 1 : 0.4)
      .onClick(() => this.step(delta)).accessibilityText((delta < 0 ? '上一' : '下一') + ['天', '周', '月'][this.period])
  }

  @Builder
  private graph() {
    Row({ space: 2 }) {
      ForEach(this.report.bins, (bin: UsageBin) => {
        Column() {
          if (bin.known) {
            if (bin.up > 0) { Row().width('100%').height(90 * bin.up / this.report.peak).backgroundColor(upload) }
            if (bin.down > 0) { Row().width('100%').height(90 * bin.down / this.report.peak).backgroundColor(accent) }
            if (!bin.total()) { Row().width('100%').height(2).backgroundColor(accent) }
          } else { Text('·').fontColor(muted).fontSize(12) }
        }.layoutWeight(1).height(100).justifyContent(FlexAlign.End).borderRadius(4)
          .backgroundColor(this.picked === bin.day ? tint : Color.Transparent)
          .onClick(() => { this.picked = this.picked === bin.day ? '' : bin.day })
          .accessibilityText(bin.day + ' ' + (bin.known ? bytes(bin.total()) : '未记录'))
      }, (bin: UsageBin) => bin.day + ':' + bin.up + ':' + bin.down + ':' + bin.known + ':' + this.report.peak)
    }.width('100%')
    Row() {
      Text(this.report.start.slice(5)).fontSize(12).fontColor(muted)
      Blank()
      Text(this.report.end.slice(5)).fontSize(12).fontColor(muted)
    }.width('100%')
  }

  private ratio(value: number): string {
    const total = this.report.up + this.report.down
    return total ? (value * 100 / total).toFixed(1) + '%' : '—'
  }

  @Builder
  private portion(label: string, amount: () => number, color: ResourceColor) {
    Row({ space: 10 }) {
      Row().height(10).width(10).borderRadius(5).backgroundColor(color)
      Text(label).fontSize(15).fontColor(ink)
      Blank()
      Text(bytes(amount())).fontSize(15).fontColor(ink)
      Text(this.ratio(amount())).fontSize(14).fontColor(muted).textAlign(TextAlign.End).width(68)
    }.width('100%').accessibilityGroup(true)
  }

  @Builder
  private ranking() {
    Column({ space: 12 }) {
      Text('新连接排行').fontWeight(FontWeight.Medium).fontSize(16).fontColor(ink).width('100%')
      if (this.collecting) {
        entryButton('停止并清除排行', () => this.collect(false))
        Row({ space: 6 }) {
          ForEach(['域名', '目标 IP', '出口'], (label: string, index: number) => {
            Button(label).layoutWeight(1).height(40).fontSize(14).fontColor(index === this.field ? Color.White : ink)
              .backgroundColor(index === this.field ? $r('app.color.primary') : tint)
              .onClick(() => { this.field = index })
          })
        }.width('100%')
        if (!this.available) { caption(() => '明细通道不可用。请停止后重试。') }
        else if (!rankTraffic(this.rows, this.field).length) { caption(() => '暂未记录到该项流量。') }
        ForEach(rankTraffic(this.rows, this.field), (item: TrafficRank) => {
          Row({ space: 10 }) {
            Text(item.name).layoutWeight(1).fontColor(ink).fontSize(14).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(bytes(item.total)).fontColor(accent).fontSize(14)
          }.width('100%')
        }, (item: TrafficRank) => item.name + ':' + item.total)
        caption(() => '仅统计当前明细页内的新连接，显示前 10 项。离开或锁屏后清除。')
      } else if (this.available) {
        caption(() => '开启后在内存中查看域名、目标 IP 和出口。离开或锁屏后清除。')
        entryButton('查看新连接', () => this.collect(true))
      } else {
        caption(() => '连接 VPN 且关闭隐私模式后可查看。')
      }
    }.width('100%').padding(16).backgroundColor(card).borderRadius(20)
  }

  @Builder
  private overview() {
    Column({ space: 13 }) {
      Row({ space: 7 }) {
        Row({ space: 5 }) {
          Text(this.label(this.report)).fontColor(ink).fontSize(14).fontWeight(FontWeight.Medium).flexShrink(1)
          glyph($r('sys.symbol.chevron_down'), accent, 13)
        }.layoutWeight(1).constraintSize({ minHeight: 44 }).onClick(() => this.chooseDate(this.report))
          .accessibilityText('选择日期，当前为 ' + this.label(this.report))
        this.stepButton(-1, () => this.report.earlier)
        this.stepButton(1, () => this.report.later)
      }.width('100%')
      Text(this.report.known ? bytes(this.report.down + this.report.up) : '—').fontSize(31).fontColor(ink).fontWeight(FontWeight.Bold).width('100%')
      Row() {
        this.metric('下载', () => this.report.known ? this.report.down : -1, accent)
        this.metric('上传', () => this.report.known ? this.report.up : -1, upload)
      }.width('100%')
      if (this.report.up + this.report.down > 0) {
        Divider().color(tint)
        if (this.report.direct + this.report.proxy > 0) {
          this.portion('直连', () => this.report.direct, upload)
          this.portion('代理', () => this.report.proxy, accent)
        }
        if (this.report.unknown > 0) {
          this.portion('未归类', () => this.report.unknown, muted)
          caption(() => '旧记录或内核未提供分项的流量计入未归类。')
        }
      }
      if (this.report.bins.length > 1 && this.report.known) {
        this.graph()
        ForEach(this.report.bins.filter((bin: UsageBin) => bin.day === this.picked), (bin: UsageBin) => {
          Text(bin.day + (bin.known ? '   ↓ ' + bytes(bin.down) + '   ↑ ' + bytes(bin.up) : '   未记录'))
            .fontColor(ink).fontSize(14).width('100%')
        })
      }
      if (!this.report.known) {
        FeedbackCard({ kind: 'empty', message: '该时段暂无流量记录，可以切换时间范围查看。' })
      } else if (this.report.bins.length > 1) {
        Text('已记录 ' + this.report.known + ' / ' + this.report.bins.length + ' 天，点按柱形查看当日用量。')
          .fontSize(13).fontColor(muted).width('100%')
      }
    }.padding(16).width('100%').borderRadius(22).backgroundColor(card)
  }

  build() {
    Column({ space: 14 }) {
      Row() {
        ForEach(['日', '周', '月'], (name: string, index: number) => {
          Button(name).height(40).layoutWeight(1).fontSize(15)
            .fontColor(index === this.period ? Color.White : muted)
            .backgroundColor(index === this.period ? $r('app.color.primary') : Color.Transparent)
            .onClick(() => { this.period = index; this.picked = '' })
        })
      }.width('100%').padding(4).backgroundColor(card).borderRadius(24)
      this.overview()
      if (this.anchor) {
        Button('回到今天').fontColor(accent).backgroundColor(tint).height(44).onClick(() => { this.anchor = ''; this.picked = '' })
      }
      Column({ space: 12 }) {
        Text('本次连接').fontWeight(FontWeight.Medium).fontSize(16).fontColor(ink).width('100%')
        Row() {
          this.metric('下载', () => this.sample.rx, ink)
          this.metric('上传', () => this.sample.tx, ink)
        }.width('100%')
      }.width('100%').padding(16).backgroundColor(card).borderRadius(20)
      caption(() => '按本地日期汇总已采集的隧道流量。采集中断期间的增量计入恢复采集当天，未记录的日期不计入合计。')
      if (this.privacy) {
        caption(() => '隐私模式下不记录或显示历史排行。')
      } else {
        HistoryPanel({ vault: this.vault, start: this.report.start, end: this.report.end,
          earliest: (day: string) => {
            if (this.firstDetail !== day) { this.firstDetail = day; this.refreshRange() }
          } })
      }
      this.ranking()
    }.width('100%')
  }
}
