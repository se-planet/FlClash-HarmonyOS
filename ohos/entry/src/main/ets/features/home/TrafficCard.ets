import { bytes, Point, TrafficSummary } from '../../domain/Dashboard'

const ink: Resource = $r('app.color.ink')
const muted: Resource = $r('app.color.muted')
const card: Resource = $r('app.color.card')
const accent: Resource = $r('app.color.accent')
const primary: Resource = $r('app.color.primary')
const downloadColor: string = '#7B63F3'
const uploadColor: string = '#FB8563'

function gapLimit(seconds: number): number {
  // Trend uses 10-second buckets in the hour view and individual snapshots otherwise.
  return seconds > 600 ? 21000 : 3000
}

function metricText(size: number, rate: boolean): string {
  const value = bytes(size)
  return rate && value !== '—' ? value + '/s' : value
}

function timeLabel(seconds: number): string {
  if (seconds === 3600) return '1 小时前'
  return seconds < 60 ? seconds + ' 秒前' : seconds / 60 + ' 分钟前'
}

@Component
export struct TrafficCard {
  @Prop view: TrafficSummary
  @Prop @Watch('draw') points: Point[]
  @Prop @Watch('draw') period: number
  @Prop split: boolean
  @Prop directionIndex: number = 0
  @Prop offline: boolean = false
  @State private shortHeader: boolean = false
  @State private narrowMetrics: boolean = false
  choose: (seconds: number) => void = () => {}
  connections: () => void = () => {}
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true))

  private fitChart(width: number): void {
    if (width <= 0) return
    this.shortHeader = width < 302
    this.narrowMetrics = width < 528
  }

  private inlineMetrics(): boolean {
    return this.split && !this.narrowMetrics
  }

  private curve(download: boolean, peak: number, to: number): void {
    const c = this.ctx
    const w = c.width
    const h = c.height
    const limit = gapLimit(this.period)
    const bottom = h - 5
    const fill = c.createLinearGradient(0, 0, 0, h)
    fill.addColorStop(0, download ? '#527B63F3' : '#52FB8563')
    fill.addColorStop(1, download ? '#057B63F3' : '#05FB8563')
    c.strokeStyle = download ? downloadColor : uploadColor
    c.fillStyle = fill
    c.lineWidth = 2.1
    c.lineJoin = 'round'
    c.lineCap = 'round'
    let x = 0
    let y = 0
    let firstX = 0
    let begin = true
    for (let i = 0; i < this.points.length; i++) {
      const p = this.points[i]
      const nextX = w * (1 - (to - p.at) / (this.period * 1000))
      const nextY = bottom - (h - 13) * (download ? p.down : p.up) / peak
      if (begin) {
        c.beginPath()
        c.moveTo(nextX, nextY)
        firstX = nextX
      } else {
        const mid = (x + nextX) / 2
        c.bezierCurveTo(mid, y, mid, nextY, nextX, nextY)
      }
      x = nextX
      y = nextY
      // Close each independent segment. A suspended monitor must not invent traffic across a gap.
      if (i + 1 === this.points.length || this.points[i + 1].at - p.at > limit) {
        if (begin) c.lineTo(Math.max(0, x - 1), y)
        c.stroke()
        c.lineTo(x, h)
        c.lineTo(firstX, h)
        c.closePath()
        c.fill()
        begin = true
      } else {
        begin = false
      }
    }
  }

  private draw(): void {
    const c = this.ctx
    const w = c.width
    const h = c.height
    if (!w || !h) return
    c.clearRect(0, 0, w, h)
    if (this.directionIndex) {
      const download = this.directionIndex === 2
      let max = 1
      for (const point of this.points) max = Math.max(max, download ? point.down : point.up)
      if (this.points.length) this.curve(download, max, this.points[this.points.length - 1].at)
      return
    }
    c.strokeStyle = '#347E82A3'
    c.lineWidth = 1
    c.setLineDash([5, 5])
    for (let i = 0; i < 4; i++) {
      c.beginPath()
      c.moveTo(0, 5 + i * (h - 10) / 3)
      c.lineTo(w, 5 + i * (h - 10) / 3)
      c.stroke()
    }
    c.setLineDash([])
    if (!this.points.length) return
    const to = this.points[this.points.length - 1].at
    let peak = 1
    for (const p of this.points) peak = Math.max(peak, p.up, p.down)
    this.curve(true, peak, to)
    this.curve(false, peak, to)
  }

  @Builder
  private metric(label: string, value: () => number, marker: string = '') {
    Column({ space: 3 }) {
      Row({ space: 5 }) {
        if (marker) { Circle().width(8).height(8).fill(marker) }
        Text(label).fontSize(12).fontColor(muted).maxLines(1)
      }
      Row({ space: 3 }) {
        Text(metricText(value(), !!marker).split(' ')[0]).fontColor(ink).fontWeight(FontWeight.Bold)
          .minFontSize(13).maxFontSize(20).maxLines(1).flexShrink(1)
        Text(metricText(value(), !!marker).split(' ')[1] || '').fontColor(ink).fontSize(12)
          .fontWeight(FontWeight.Medium).maxLines(1).padding({ bottom: 2 })
      }.alignItems(VerticalAlign.Bottom)
    }.layoutWeight(1).alignItems(HorizontalAlign.Start).constraintSize({ maxWidth: this.inlineMetrics() ? 114 : '50%' })
      .accessibilityGroup(true).accessibilityText(label + ' ' + metricText(value(), !!marker))
  }

  @Builder
  private connectionLink() {
    Row({ space: 5 }) {
      Text('活跃连接 ' + (this.view.count >= 0 ? this.view.count : '—')).fontSize(12).fontColor(muted).maxLines(1)
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(12).fontColor([muted]).accessibilityLevel('no')
    }.height(42).onClick(this.connections).accessibilityGroup(true)
  }

  @Builder
  private metrics() {
    if (this.inlineMetrics()) {
      Row({ space: 5 }) {
        Row({ space: 5 }) {
          this.metric('下载', () => this.view.down, downloadColor)
          this.metric('上传', () => this.view.up, uploadColor)
          this.metric('累计下载', () => this.view.rx)
          this.metric('累计上传', () => this.view.tx)
        }.layoutWeight(1)
        this.connectionLink()
      }.width('100%')
    } else {
      Row() {
        this.metric('下载', () => this.view.down, downloadColor)
        this.metric('上传', () => this.view.up, uploadColor)
      }.width('100%')
      Row() {
        this.metric('累计下载', () => this.view.rx)
        this.metric('累计上传', () => this.view.tx)
      }.width('100%')
    }
  }

  @Builder
  private periods() {
    ForEach([60, 600, 3600], (v: number) => {
      Button(v === 3600 ? '1 小时' : v / 60 + ' 分钟').height(34).fontSize(12)
        .padding({ left: this.split ? 12 : 7, right: this.split ? 12 : 7 })
        .fontColor(this.period === v ? Color.White : muted).fontWeight(FontWeight.Medium)
        .backgroundColor(this.period === v ? primary : Color.Transparent)
        .onClick(() => this.choose(v)).responseRegion({ x: 0, y: -5, width: '100%', height: 44 })
        .accessibilityText((this.period === v ? '已选择' : '') + (v === 3600 ? '1 小时' : v / 60 + ' 分钟'))
    })
  }

  private speedValue(rate: boolean): string {
    const value = this.directionIndex === 2 ? (rate ? this.view.down : this.view.rx) : (rate ? this.view.up : this.view.tx)
    return bytes(this.offline ? 0 : value)
  }

  @Builder
  private speedTile() {
    Column() {
      Column({ space: 3 }) {
        Row({ space: 4 }) {
          SymbolGlyph(this.directionIndex === 2 ? $r('sys.symbol.arrow_down') : $r('sys.symbol.arrow_up'))
            .fontSize(13).fontColor([muted]).accessibilityLevel('no')
          Text(this.directionIndex === 2 ? '下载' : '上传').fontColor(muted).fontSize(12).fontWeight(FontWeight.Medium)
        }
        Text() {
          Span(this.speedValue(true).split(' ')[0])
            .fontSize(22).fontWeight(FontWeight.Bold).fontColor(ink)
          Span(this.speedValue(true) === '—' ? '' :
            ' ' + this.speedValue(true).split(' ')[1] + '/s')
            .fontSize(12).fontColor(muted)
        }.maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text('累计 ' + this.speedValue(false))
          .fontSize(12).fontColor(muted).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.alignItems(HorizontalAlign.Start).width('100%').padding({ left: 11, right: 6, top: 8 })
      Canvas(this.ctx).width('100%').height(this.split ? 42 : 32).onReady(() => this.draw())
        .onSizeChange(() => this.draw()).accessibilityLevel('no')
    }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(16).clip(true).accessibilityGroup(true)
  }

  build() {
    if (this.directionIndex > 0) { this.speedTile() }
    else { this.fullChart() }
  }

  @Builder
  private fullChart() {
    Column({ space: 10 }) {
      Row({ space: 3 }) {
        SymbolGlyph($r('sys.symbol.waveform')).fontSize(18).fontColor([accent]).accessibilityLevel('no')
        Text('流量统计').fontColor(ink).fontWeight(FontWeight.Bold).layoutWeight(1)
          .minFontSize(12).maxFontSize(16).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.shortHeader) { this.connectionLink() }
        else { this.periods() }
      }.width('100%').constraintSize({ minHeight: 40 })
      if (this.shortHeader) {
        Row({ space: 3 }) { this.periods() }.width('100%').justifyContent(FlexAlign.SpaceBetween)
      }
      this.metrics()
      Column({ space: 2 }) {
        Stack() {
          Canvas(this.ctx).width('100%').height(this.split ? 114 : 90).onReady(() => this.draw())
            .onSizeChange(() => this.draw()).accessibilityLevel('no')
          if (!this.points.length) { Text('连接后显示实际流量').fontColor(muted).fontSize(13).backgroundColor(card).padding(6) }
        }.width('100%')
        Stack() {
          Text(timeLabel(this.period)).width('100%').fontColor(muted).fontSize(12)
          Text(timeLabel(this.period / 2)).fontColor(muted).fontSize(12)
          Text('现在').width('100%').textAlign(TextAlign.End).fontColor(muted).fontSize(12)
        }.width('100%').accessibilityLevel('no')
      }.width('100%')
      if (!this.inlineMetrics() && !this.shortHeader) { this.connectionLink() }
    }.width('100%').backgroundColor(card).borderRadius(22).alignItems(HorizontalAlign.End)
      .padding({ left: this.split ? 18 : 15, right: this.split ? 18 : 15, top: 12, bottom: this.split ? 16 : 6 })
      .onSizeChange((_old: SizeOptions, next: SizeOptions) => this.fitChart(Number(next.width)))
  }
}
