import { glyph } from '../../ui/Controls'

const ink: Resource = $r('app.color.ink')
const muted: Resource = $r('app.color.muted')
const accent: Resource = $r('app.color.accent')

interface NodeTileProps {
  label: string
  kind: string
  selected: boolean
  automatic: boolean
  dense: boolean
  size: number
  canSelect: boolean
  canTest: boolean
  starred: boolean
  delay: string
  delayColor: ResourceColor
  select: () => void
  test: () => void
  favorite: () => void
  menuVisible: boolean
  showActions: () => void
  dismiss: () => void
}

function memberActions(item: NodeTileProps): MenuElement[] {
  const options: MenuElement[] = []
  if (!item.automatic) {
    options.push({ value: item.selected ? '已选中' : '选中', enabled: item.canSelect && !item.selected,
      action: () => { item.dismiss(); if (item.canSelect && !item.selected && !item.automatic) item.select() } })
  }
  options.push({ value: '单独测速', enabled: item.canTest, action: () => { item.dismiss(); if (item.canTest) item.test() } })
  options.push({ value: item.starred ? '取消收藏' : '收藏节点', action: () => { item.dismiss(); item.favorite() } })
  return options
}

@Builder
export function nodeTile($$: NodeTileProps) {
  Column() {
    Row({ space: 3 }) {
      Text($$.label).fontSize(14 - $$.size).fontWeight(FontWeight.Medium).fontColor(ink)
        .layoutWeight(1).maxLines($$.dense ? 1 : 2).textOverflow({ overflow: TextOverflow.Ellipsis })
      if ($$.selected) { glyph($r('sys.symbol.checkmark_circle_fill'), accent, 16) }
    }.width('100%').alignItems(VerticalAlign.Center).padding({ left: 8, right: 7, top: 6, bottom: 2 })
      .constraintSize({ minHeight: $$.dense ? 30 : 36 - 2 * $$.size })
      .gesture(GestureGroup(GestureMode.Exclusive,
        LongPressGesture({ duration: 420, repeat: false }).onAction(() => $$.showActions()),
        TapGesture().onAction(() => { if ($$.canSelect) $$.select() })
      ))
      .accessibilityGroup(true).accessibilityText($$.label + ($$.selected ? '，已选' : '') +
        ($$.automatic ? '，自动策略' : '，点按选用') + '，长按打开菜单')
    Row() {
      Row({ space: 2 }) {
        if ($$.starred) { glyph($r('sys.symbol.star_fill'), $r('app.color.favorite'), 10) }
        Text($$.kind).fontSize(12 - $$.size).minFontSize(9).maxFontSize(12 - $$.size)
          .fontColor(muted).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
      }.layoutWeight(1).height(36).padding({ left: 7 }).onClick(() => $$.showActions())
        .bindMenu($$.menuVisible, memberActions($$), { onDisappear: () => $$.dismiss() })
        .accessibilityGroup(true).accessibilityText($$.kind + '，节点操作' + ($$.starred ? '，已收藏' : ''))
      Row() {
        if ($$.delay === '测速') { glyph($r('sys.symbol.bolt_fill'), accent, 14) }
        else {
          Text($$.delay).fontSize(12 - $$.size).minFontSize(9).maxFontSize(12 - $$.size)
            .fontWeight(FontWeight.Medium).fontColor($$.delayColor).maxLines(1)
            .textAlign(TextAlign.End).width('100%')
        }
      }.width($$.delay === '测速' ? 42 : 53).height(36).justifyContent(FlexAlign.End)
        .padding({ right: 7 }).enabled($$.canTest).onClick(() => $$.test())
        .accessibilityGroup(true).accessibilityText($$.label + '，' + $$.delay + '，点按单独测速')
    }.width('100%')
  }.width('100%').borderRadius($$.dense ? 12 : 15).backgroundColor($r('app.color.surface'))
}
