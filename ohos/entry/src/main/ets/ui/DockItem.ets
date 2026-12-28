import { dockHeight, dockFrame } from './WindowLayout'

const symbols: Resource[] = [$r('sys.symbol.square_grid_2x2'), $r('sys.symbol.worldclock'),
  $r('sys.symbol.doc_text'), $r('sys.symbol.briefcase')]
const active: Resource = $r('app.color.dock_selected')
const inactive: Resource = $r('app.color.dock_text')

@Builder
export function dockLight(level: number) {
  Row() {
    Column().width('50%').height('100%')
      .radialGradient({ center: ['50%', '50%'], radius: 38, colors: [['#93A193FF', 0], ['#00A193FF', 1]] })
      .scale({ x: 1.35, y: 1 })
    Column().width('50%').height('100%')
      .radialGradient({ center: ['50%', '50%'], radius: 38, colors: [['#7BC2AFEC', 0], ['#00C2AFEC', 1]] })
      .scale({ x: 1.35, y: 1 })
  }.width('100%').height('100%').opacity(level === 3 ? 1 : level === 2 ? 0.55 : 0.2)
    .hitTestBehavior(HitTestMode.None).accessibilityLevel('no-hide-descendants')
}

@Component
export struct DockItem {
  index: number = 0
  title: string = ''
  @Prop @Watch('selectionChanged') selected: boolean = false
  @Prop reduceMotion: boolean = false
  @State private iconScale: number = 1

  private selectionChanged(): void {
    if (!this.selected || this.reduceMotion) return
    this.iconScale = 0.84
    this.getUIContext().animateTo({ duration: 230, curve: Curve.EaseOut }, () => { this.iconScale = 1 })
  }

  build() {
    Stack() {
      // Interpolating the pill color from transparent black flashes gray on light glass.
      Column().opacity(this.selected ? 1 : 0)
        .animation({ duration: this.reduceMotion ? 0 : 160, curve: Curve.EaseOut })
        .width('100%').height('100%').borderRadius(34).backgroundColor($r('app.color.dock_pill'))
        .hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
      Column({ space: 2 }) {
        SymbolGlyph(this.selected && this.index === 0 ? $r('sys.symbol.square_fill_grid_2x2') : symbols[this.index])
          .fontSize(23).fontColor([this.selected ? active : inactive])
          .scale({ x: this.iconScale, y: this.iconScale }).accessibilityLevel('no')
        Text(this.title).fontSize(12).fontWeight(this.selected ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(this.selected ? active : inactive).maxFontScale(1.3).maxLines(1)
      }
    }.width('100%').height(dockHeight - 10).borderRadius(34)
      .clickEffect(this.reduceMotion ? null : { level: ClickEffectLevel.LIGHT, scale: 0.978 })
      .accessibilityGroup(true).accessibilityText(this.title).accessibilitySelected(this.selected)
  }
}

@Component
export struct DockPreview {
  @Prop ids: number[] = []
  @Prop side: number = 0
  @Prop strength: number = 2
  @Prop selected: number = 0
  @Prop viewport: number = 0

  build() {
    Stack() {
      if (this.strength > 0) { dockLight(this.strength) }
      Row() {
        ForEach(this.ids, (id: number) => {
          Stack() {
            SymbolGlyph(symbols[id]).fontSize(19).fontColor([this.selected === id ? active : inactive])
          }.height(34).layoutWeight(1).borderRadius(17)
            .backgroundColor(this.selected === id ? $r('app.color.dock_pill') : Color.Transparent)
        }, (id: number) => id.toString())
      }.width('100%').padding(4).borderRadius(22)
        .backgroundColor(this.strength > 0 ? $r('app.color.dock_glass') : $r('app.color.surface'))
        .shadow({ radius: 9, color: '#160F132B', offsetY: 2 })
    }.width(dockFrame(this.viewport, this.ids.length, this.side).width)
      .translate({ x: dockFrame(this.viewport, this.ids.length, this.side).x })
      .height(76).hitTestBehavior(HitTestMode.None).accessibilityLevel('no-hide-descendants')
  }
}
