import { UIContext } from '@kit.ArkUI'
import { glyph } from './Controls'
import { Panes } from './FoldLayout'
import { dockClearance } from './WindowLayout'

const ink: Resource = $r('app.color.ink')
const muted: Resource = $r('app.color.muted')
const accent: Resource = $r('app.color.accent')
const danger: Resource = $r('app.color.danger')

export class AppFeedback {
  static toast(context: UIContext, message: string, shortWindow: boolean = false): void {
    const text = message.trim()
    if (!text) return
    const panes = AppStorage.get<Panes>('windowPanes')
    context.getPromptAction().showToast({
      message: text,
      duration: text.length > 24 ? 3300 : 2200,
      bottom: dockClearance(shortWindow) + 8,
      backgroundColor: $r('app.color.ink'),
      textColor: $r('app.color.surface'),
      backgroundBlurStyle: BlurStyle.NONE,
      enableHoverMode: true,
      hoverModeArea: panes?.dialogOnTop ? HoverModeAreaType.TOP_SCREEN : HoverModeAreaType.BOTTOM_SCREEN,
      offset: panes?.dialogWidth ? { dx: context.px2vp((panes.left - panes.right) / 2), dy: 0 } : undefined
    })
  }
}

@Component
export struct FeedbackCard {
  @Prop message: string = ''
  @Prop title: string = ''
  @Prop kind: string = 'info'
  @Prop actionLabel: string = ''
  @Prop reduceMotion: boolean = false
  onAction: () => void = () => {}

  private symbol(): Resource {
    if (this.kind === 'error' || this.kind === 'warning') return $r('sys.symbol.exclamationmark_circle')
    if (this.kind === 'empty') return $r('sys.symbol.archivebox')
    if (this.kind === 'success') return $r('sys.symbol.checkmark_circle_fill')
    return this.kind === 'progress' ? $r('sys.symbol.clock') : $r('sys.symbol.info_circle')
  }

  private tone(): Resource {
    if (this.kind === 'error') return danger
    if (this.kind === 'warning') return $r('app.color.moderate')
    return this.kind === 'success' ? $r('app.color.good') : accent
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        if (this.kind === 'progress' && !this.reduceMotion) {
          LoadingProgress().width(20).height(20).color(accent).accessibilityLevel('no')
        } else {
          glyph(this.symbol(), this.tone(), 20)
        }
        Column({ space: 4 }) {
          if (this.title) {
            Text(this.title).fontSize(15).fontWeight(FontWeight.Medium).fontColor(ink).width('100%')
          }
          Text(this.message).fontSize(14).fontColor(this.title ? muted : ink).width('100%')
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.width('100%').alignItems(VerticalAlign.Top)
      if (this.actionLabel) {
        Button(this.actionLabel).fontSize(14).fontColor(accent).backgroundColor($r('app.color.tint'))
          .constraintSize({ minHeight: 44 }).onClick(() => this.onAction())
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(13).borderRadius(16)
      .backgroundColor(this.kind === 'error' ? $r('app.color.danger_bg') : $r('app.color.card'))
  }
}
