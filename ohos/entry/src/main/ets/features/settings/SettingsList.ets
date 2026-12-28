import { glyph } from '../../ui/Controls'
import { Tool, ToolSection, toolGroups, notes, categoryExists, searchTools } from './ToolCatalog'

export { notes }

export function isToolCategory(key: string): boolean {
  return categoryExists(key)
}

const ink: Resource = $r('app.color.ink')
const muted: Resource = $r('app.color.muted')
const card: Resource = $r('app.color.card')
const icons: Record<string, Resource> = {
  'request': $r('sys.symbol.arrow_up_and_down_square_portrait'), 'archive': $r('sys.symbol.archivebox'),
  'traffic': $r('sys.symbol.waveform'), 'language': $r('sys.symbol.translate'), 'theme': $r('sys.symbol.paintbrush_pointed'),
  'scope': $r('sys.symbol.list_square'), 'backup': $r('sys.symbol.clock_arrow_2_circlepath'),
  'advanced': $r('sys.symbol.wrench_arrow_counterclockwise'), 'settings': $r('sys.symbol.gearshape'),
  'notice': $r('sys.symbol.exclamationmark_circle'), 'about': $r('sys.symbol.info_circle'),
  'rules': $r('sys.symbol.arrow_triangle_divide'), 'log': $r('sys.symbol.doc_text'),
  'test': $r('sys.symbol.waveform_path_ecg_magnifyingglass'), 'proxy': $r('sys.symbol.paperplane'),
  'cloud': $r('sys.symbol.cloud'), 'clock': $r('sys.symbol.clock'), 'network': $r('sys.symbol.link'),
  'globe': $r('sys.symbol.network_acceleration'), 'shield': $r('sys.symbol.checkmark_shield'), 'list': $r('sys.symbol.list_bullet'),
  'home': $r('sys.symbol.house'), 'help': $r('sys.symbol.questionmark_circle'),
}

@Component
struct ToolRows {
  @Prop rows: Tool[]
  @Prop compact: boolean = false
  open: (key: string) => void = () => {}

  build() {
    Column() {
      ForEach(this.rows, (item: Tool, i: number) => {
        if (i > 0) {
          Divider().strokeWidth(0.5).color($r('app.color.hair')).margin({ left: 31 })
        }
        Row({ space: 10 }) {
          glyph(icons[item.icon], muted, 20)
          Text(item.label).layoutWeight(1).fontColor(ink).fontSize(16).maxFontScale(1.5)
          if (item.value) {
            Text(item.value).fontColor(muted).fontSize(14).maxFontScale(1.3)
              .constraintSize({ maxWidth: '44%' }).textAlign(TextAlign.End)
          }
          glyph($r('sys.symbol.chevron_right'), muted, 15)
        }.width('100%').constraintSize({ minHeight: this.compact ? 42 : 47 }).padding({ top: 8, bottom: 8 })
          .onClick(() => this.open(item.target)).accessibilityGroup(true)
      }, (item: Tool, i: number) => item.label + ':' + item.target + ':' + i)
    }.width('100%').borderRadius(20).backgroundColor(card).padding({ left: 15, right: 15, top: 2, bottom: 2 })
  }
}

@Component
struct ToolGroup {
  @Prop section: ToolSection
  @Prop compact: boolean = false
  open: (key: string) => void = () => {}

  build() {
    Column({ space: 5 }) {
      if (this.section.heading) {
        Text(this.section.heading).fontSize(15).fontWeight(FontWeight.Medium).fontColor(muted)
          .padding({ left: 14 }).width('100%')
      }
      if (this.section.items.length) {
        ToolRows({ rows: this.section.items, compact: this.compact, open: this.open })
      }
      if (this.section.hint) {
        Text(this.section.hint).fontColor(this.section.items.length ? muted : ink)
          .fontSize(this.section.items.length ? 13 : 15).lineHeight(this.section.items.length ? 20 : 24)
          .width('100%').padding(this.section.items.length ? 8 : 16)
          .backgroundColor(this.section.items.length ? Color.Transparent : card).borderRadius(20)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}

@Component
struct ToolSearch {
  @Link query: string
  @Prop listAll: boolean = false
  open: (key: string) => void = () => {}
  private field: SearchController = new SearchController()

  @Builder
  private results(rows: Tool[]) {
    if (rows.length) {
      ToolRows({ rows: rows, open: (key: string) => { this.field.stopEditing(); this.open(key) } })
    } else {
      Text('没找到设置，换个关键词试试。').fontColor(muted).padding(18)
    }
  }

  build() {
    Column({ space: 10 }) {
      Search({ value: this.query, controller: this.field, placeholder: '搜索设置' }).height(48)
        .fontColor(ink).placeholderColor(muted).backgroundColor(card)
        .onChange((text: string) => { this.query = text })
        .onSubmit((text: string) => { this.query = text; this.field.stopEditing() })
      if (this.listAll || this.query.trim()) {
        ForEach([this.query.trim().toLowerCase()], (query: string) => {
          this.results(searchTools(query))
        }, (query: string) => query)
      }
    }.width('100%')
  }
}

@Component
export struct SettingsList {
  @Prop split: boolean
  @Prop lowHeight: boolean = false
  @Link query: string
  open: (key: string) => void = () => {}

  @Builder
  private group(index: number) {
    ToolGroup({ section: toolGroups('工具')[index], compact: this.lowHeight, open: this.open })
  }

  build() {
    Column({ space: this.lowHeight ? 11 : 19 }) {
      ToolSearch({ query: $query, open: this.open })
      if (!this.query.trim() && this.split) {
        Row({ space: 14 }) {
          Column({ space: 16 }) { this.group(0); this.group(2) }.layoutWeight(1)
          Column() { this.group(1) }.layoutWeight(1)
        }.width('100%').alignItems(VerticalAlign.Top)
      } else if (!this.query.trim()) {
        this.group(0)
        this.group(1)
        this.group(2)
      }
      if (!this.query.trim()) { this.group(3) }
    }.width('100%')
  }
}

@Component
export struct ToolCategory {
  @Prop page: string
  @Prop split: boolean
  @Link query: string
  open: (key: string) => void = () => {}

  @Builder
  private sectionList(column: number) {
    ForEach(toolGroups(this.page), (item: ToolSection, index: number) => {
      if (column < 0 || index % 2 === column) {
        ToolGroup({ section: item, open: this.open })
      }
    }, (item: ToolSection, index: number) => this.page + ':' + index)
  }

  build() {
    Column({ space: 16 }) {
      if (this.page === '搜索工具') {
        ToolSearch({ query: $query, listAll: true, open: this.open })
      } else if (this.split && toolGroups(this.page).length > 1) {
        Row({ space: 14 }) {
          Column({ space: 16 }) { this.sectionList(0) }.layoutWeight(1)
          Column({ space: 16 }) { this.sectionList(1) }.layoutWeight(1)
        }.width('100%').alignItems(VerticalAlign.Top)
      } else {
        this.sectionList(-1)
      }
    }.width('100%')
  }
}
