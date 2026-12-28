import { Library, Profile } from '../../domain/State'
import { glyph } from '../../ui/Controls'

const ink: Resource = $r('app.color.ink')
const accent: Resource = $r('app.color.accent')
const muted: Resource = $r('app.color.muted')
const card: Resource = $r('app.color.card')
const rowHeight = 58

@Component
export struct ProfileSort {
  @Link lib: Library
  @Prop busy: boolean
  save: (keys: string[]) => void = () => {}
  cancel: () => void = () => {}
  @State private order: string[] = []
  @State private drag: number = -1
  @State private target: number = -1
  private names: Map<string, string> = new Map<string, string>()
  private pinned: number = 0

  aboutToAppear(): void {
    this.order = this.lib.profiles.map((p: Profile) => p.id)
    this.pinned = this.lib.profiles.filter((p: Profile) => !!p.pinned).length
    this.lib.profiles.forEach((p: Profile) => {
      this.names.set(p.id, this.lib.privacy ? '配置 ' + p.id.slice(0, 6) : p.name)
    })
  }

  private clamp(from: number, to: number): number {
    const first = from < this.pinned ? 0 : this.pinned
    const last = from < this.pinned ? this.pinned - 1 : this.order.length - 1
    return Math.min(last, Math.max(first, to))
  }

  private move(from: number, to: number): void {
    if (this.busy || from < 0 || from >= this.order.length) return
    const dest = this.clamp(from, to)
    if (dest === from) return
    const keys = this.order.slice()
    const id = keys.splice(from, 1)[0]
    keys.splice(dest, 0, id)
    this.order = keys
  }

  private finishDrag(apply: boolean): void {
    if (apply && this.drag >= 0) this.move(this.drag, this.target)
    this.drag = -1
    this.target = -1
  }

  @Builder
  private arrow(i: number, step: number) {
    Stack() {
      glyph(step < 0 ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'), muted, 15)
    }.width(44).height(46).borderRadius(22)
      .enabled(!this.busy && this.clamp(i, i + step) !== i)
      .opacity(this.clamp(i, i + step) !== i ? 1 : 0.24)
      .onClick(() => this.move(i, i + step))
      .accessibilityText((step < 0 ? '上移' : '下移') + (this.names.get(this.order[i]) || '配置'))
  }

  @Builder
  private row(id: string, i: number) {
    Row() {
      if (i < this.pinned) {
        Stack() { glyph($r('sys.symbol.pin_fill'), accent, 14) }.width(22)
      }
      Text(this.names.get(id) || '配置').fontSize(16).fontWeight(FontWeight.Medium).fontColor(ink)
        .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      this.arrow(i, -1)
      this.arrow(i, 1)
      Stack() { glyph($r('sys.symbol.line_3_horizontal'), this.drag === i ? accent : muted, 19) }
        .width(44).height(50).borderRadius(22).enabled(!this.busy)
        .accessibilityText('拖动调整顺序，也可使用上移和下移')
        .priorityGesture(PanGesture({ direction: PanDirection.Vertical, distance: 4 })
          .onActionStart(() => { this.drag = i; this.target = i })
          .onActionUpdate((ev: GestureEvent) => {
            const dest = this.clamp(i, i + Math.round(ev.offsetY / rowHeight))
            if (this.target !== dest) this.target = dest
          })
          .onActionEnd(() => this.finishDrag(true))
          .onActionCancel(() => this.finishDrag(false)))
    }.width('100%').height(rowHeight).padding({ left: 16, right: 4 })
      .backgroundColor(this.target === i ? $r('app.color.tint') : card).borderRadius(19)
  }

  build() {
    Column({ space: 12 }) {
      Column() {
        ForEach(this.order, (id: string, i: number) => { this.row(id, i) },
          (id: string, i: number) => id + ':' + i)
      }.width('100%').backgroundColor(card).borderRadius(21)
      Text(this.drag >= 0 ? '移动至第 ' + (this.target + 1) + ' 位' :
        '拖动手柄或点按箭头调整顺序。' + (this.pinned ? '置顶配置单独排序。' : ''))
        .fontColor(muted).fontSize(14).width('100%').padding({ left: 5, right: 5 })
      Row() {
        Button('取消').height(48).fontSize(16).fontColor($r('app.color.dialog_action')).backgroundColor(Color.Transparent).layoutWeight(1)
          .enabled(!this.busy).onClick(() => this.cancel())
        Divider().vertical(true).height(23).color($r('app.color.hair'))
        Button('确认排序').height(48).fontSize(16).fontColor($r('app.color.dialog_destructive')).backgroundColor(Color.Transparent).layoutWeight(1)
          .enabled(!this.busy && this.drag < 0).onClick(() => this.save(this.order.slice()))
      }.width('100%')
    }.width('100%')
  }
}
