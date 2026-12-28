import { LengthMetrics } from '@kit.ArkUI'
import { Library, Profile } from '../../domain/State'
import { glyph, overflowGlyph } from '../../ui/Controls'

const ink: Resource = $r('app.color.ink')
const muted: Resource = $r('app.color.muted')
const accent: Resource = $r('app.color.accent')
const card: Resource = $r('app.color.card')
const tint: Resource = $r('app.color.tint')

@Component
export struct ProfileList {
  @Link @Watch('discardMenu') lib: Library
  @Link marked: string[]
  @Link @Watch('discardMenu') multi: boolean
  @Link focusId: string
  @Link profileQuery: string
  @Prop phase: string
  @Prop commandId: string
  @Prop activeId: string
  @Prop activeMode: string
  @Prop statusLabel: string
  @Prop draft: boolean
  @Prop lowHeight: boolean
  @Prop split: boolean
  @Prop busy: boolean
  @Prop ready: boolean
  @Prop updateResults: string[]
  @State private menuVisible: boolean = false
  @State private menuId: string = ''
  private menuAction: string = ''

  open: (name: string) => void = () => {}
  toast: (message: string) => void = () => {}
  useProfile: (key: string) => void = () => {}
  operate: (key: string, action: string) => void = () => {}
  deleteMarked: () => void = () => {}

  private profileRows(): Profile[][] {
    // Name hiding and bulk selection never apply a hidden search filter.
    const query = this.multi || this.lib.privacy ? '' : this.profileQuery.trim().toLowerCase()
    const items = query ? this.lib.profiles.filter((p: Profile) =>
      (p.name + ' ' + p.source + ' ' + (p.note || '')).toLowerCase().includes(query)) : this.lib.profiles
    const rows: Profile[][] = []
    const columns = this.split ? 2 : 1
    for (let i = 0; i < items.length; i += columns) rows.push(items.slice(i, i + columns))
    return rows
  }

  // Only fields captured by the card belong in its identity. Routing, node lists, notes and
  // credentials are excluded. Selecting a card resolves its current record by ID in the parent.
  private profileKey(row: Profile[]): string {
    return (this.split ? '2:' : '1:') + JSON.stringify(row.map((p: Profile): string[] => [
      p.id, p.source, p.mode, String(p.pinned), this.lib.privacy ? '' : p.name,
      this.lib.privacy ? '' : String(p.updated)
    ]))
  }

  private locked(): boolean { return this.phase !== 'idle' && this.phase !== 'failed' }

  private inUse(p: Profile): boolean { return this.phase === 'active' && p.id === this.activeId }

  private profileStatus(p: Profile): string {
    if (this.inUse(p)) return '使用中'
    if (this.locked() && p.id === this.commandId) return this.statusLabel
    if (p.id === this.lib.selected) return this.locked() ? '下次使用' : '已选择'
    return p.source
  }

  private profileMode(p: Profile): string {
    if (this.inUse(p) && this.draft) return '新版待生效'
    const mode = this.inUse(p) ? this.activeMode : p.mode
    return mode === 'direct' ? '直连模式' : mode === 'global' ? '全局模式' : '按规则分流'
  }

  private profileDetails(p: Profile): void {
    if (this.multi) {
      if (this.locked() && p.id === this.commandId) { this.toast('当前配置受保护'); return }
      this.marked = this.marked.includes(p.id) ? this.marked.filter((id: string) => id !== p.id) : this.marked.concat([p.id])
      return
    }
    this.focusId = p.id
    this.open('配置详情')
  }

  private profileUse(p: Profile): void {
    if (this.inUse(p)) { this.open(this.draft ? '待生效配置' : '运行时配置'); return }
    if (this.locked()) { this.profileDetails(p); return }
    if (p.id === this.lib.selected) { this.profileDetails(p); return }
    this.useProfile(p.id)
  }

  private profileUseLabel(p: Profile): string {
    if (this.inUse(p)) return this.draft ? '对照版本' : '运行时'
    if (this.locked()) return '切换选项'
    return p.id === this.lib.selected ? '配置详情' : '使用'
  }

  private profileSelected(p: Profile): boolean {
    if (this.multi) return this.marked.includes(p.id)
    if (this.phase === 'active') return this.inUse(p)
    return this.locked() ? p.id === this.commandId : p.id === this.lib.selected
  }

  private age(p: Profile): string {
    if (this.lib.privacy) return ''
    if (p.source !== '订阅' || !p.updated) return p.source
    const seconds = Math.floor((Date.now() - p.updated) / 1000)
    if (seconds < 0) return '订阅'
    if (seconds < 60) return '刚刚'
    if (seconds < 3600) return Math.floor(seconds / 60) + ' 分钟前'
    if (seconds < 86400) return Math.floor(seconds / 3600) + ' 小时前'
    return Math.floor(seconds / 86400) + ' 天前'
  }

  private hint(p: Profile): string {
    if (this.multi) return this.locked() && p.id === this.commandId ? '受保护' : ''
    if (this.inUse(p) && this.draft) return '新版待生效'
    if (this.locked() && (this.profileSelected(p) || p.id === this.lib.selected)) return this.profileStatus(p)
    return ''
  }

  private label(p: Profile): string {
    const name = this.lib.privacy ? '配置 ' + p.id.slice(0, 6) : p.name
    return name + '，' + this.profileStatus(p) + '，' + this.profileMode(p) +
      (this.multi ? this.marked.includes(p.id) ? '，已选中' : '，未选中' :
        '，点按' + this.profileUseLabel(p) + '，长按打开配置操作')
  }

  @Builder
  private item(p: Profile) {
    Row({ space: 8 }) {
      if (p.pinned) { glyph($r('sys.symbol.pin_fill'), accent, 14) }
      Text(this.lib.privacy ? '配置 ' + p.id.slice(0, 6) : p.name).fontColor(ink).fontSize(16)
        .fontWeight(FontWeight.Medium).maxLines(2).layoutWeight(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      Column({ space: 2 }) {
        if (this.hint(p)) { Text(this.hint(p)).fontColor(accent).fontSize(12).maxLines(1) }
        if (this.age(p)) { Text(this.age(p)).fontColor(muted).fontSize(13).maxLines(1) }
      }.alignItems(HorizontalAlign.End).constraintSize({ maxWidth: '39%' })
      Stack() {
        if (this.profileSelected(p)) { glyph($r('sys.symbol.checkmark_circle_fill'), accent, 21) }
        else if (this.multi) { glyph($r('sys.symbol.circle'), muted, 21) }
      }.width(22).height(22)
    }.layoutWeight(1).constraintSize({ minHeight: 54 }).padding({ left: 17, right: this.multi ? 15 : 0, top: 9, bottom: 9 })
      .gesture(GestureGroup(GestureMode.Exclusive,
        LongPressGesture({ duration: 420, repeat: false }).onAction(() => this.presentMenu(p.id)),
        TapGesture().onAction(() => this.tapCard(p.id))))
      .onMouse((event: MouseEvent) => {
        if (event.button === MouseButton.Right && event.action === MouseAction.Press) this.presentMenu(p.id)
      })
      .accessibilityGroup(true).accessibilityText(this.label(p)).accessibilitySelected(this.profileSelected(p))
  }

  private tapCard(key: string): void {
    if (this.menuId || this.menuVisible || this.busy || !this.ready) return
    const p = this.lib.profiles.find((item: Profile) => item.id === key)
    if (!p) return
    if (this.multi) this.profileDetails(p)
    else this.profileUse(p)
  }

  private presentMenu(key: string): void {
    if (this.menuId || this.menuVisible || this.busy || !this.ready || this.multi) return
    if (!this.lib.profiles.some((p: Profile) => p.id === key)) return
    this.menuId = key
    this.menuAction = ''
    this.menuVisible = true
  }

  private menuProfile(): Profile | undefined {
    return this.lib.profiles.find((p: Profile) => p.id === this.menuId)
  }

  private menuName(): string {
    const p = this.menuProfile()
    if (!p) return '配置操作'
    return this.lib.privacy ? '配置 ' + p.id.slice(0, 6) : p.name
  }

  private allowed(action: string): boolean {
    const p = this.menuProfile()
    if (!p || this.busy || !this.ready || this.multi) return false
    if (action === '编辑') return !this.lib.privacy
    if (action === '同步') return p.source === '订阅'
    if (action === '删除') return !(this.locked() && p.id === this.commandId) && !this.inUse(p)
    return action === '扩展' || action === '批量选择' || action === '配置详情'
  }

  private chooseAction(action: string): void {
    if (!this.menuVisible || !this.allowed(action)) return
    this.menuAction = action
    this.menuVisible = false
  }

  private discardMenu(): void {
    this.menuAction = ''
    this.menuVisible = false
    this.menuId = ''
  }

  // Open the next page or confirmation only after the native sheet releases its overlay.
  private finishMenu(): void {
    const key = this.menuId
    const action = this.menuAction
    const valid = this.allowed(action)
    this.discardMenu()
    if (valid) this.operate(key, action)
  }

  aboutToDisappear(): void {
    this.discardMenu()
  }

  private operationLabel(action: string): string {
    return action === '扩展' ? '规则与脚本' : action === '同步' ? '预览更新' : action
  }

  @Builder
  private operation(icon: Resource, action: string) {
    Row({ space: 14 }) {
      glyph(icon, action === '删除' ? $r('app.color.dialog_destructive') : ink, 20)
      Text(this.operationLabel(action)).fontSize(16).fontWeight(FontWeight.Medium)
        .fontColor(action === '删除' ? $r('app.color.dialog_destructive') : ink).layoutWeight(1)
    }.width('100%').constraintSize({ minHeight: 50 }).padding({ left: 10, right: 10 })
      .enabled(this.allowed(action)).opacity(this.allowed(action) ? 1 : 0.42)
      .onClick(() => this.chooseAction(action)).accessibilityGroup(true).accessibilityText(this.operationLabel(action))
  }

  @Builder
  private menuContent() {
    Column({ space: 2 }) {
      Row({ space: 12 }) {
        Text(this.menuName()).fontSize(18).fontWeight(FontWeight.Bold).fontColor(ink)
          .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        Stack() { glyph($r('sys.symbol.xmark'), ink, 16) }.width(44).height(44)
          .onClick(() => { this.menuVisible = false }).accessibilityText('关闭配置操作')
      }.width('100%').padding({ left: 10 })
      Divider().color($r('app.color.hair')).strokeWidth(0.7)
      this.operation($r('sys.symbol.doc_text'), '配置详情')
      this.operation($r('sys.symbol.pencil_line'), '编辑')
      this.operation($r('sys.symbol.slider_horizontal_2'), '扩展')
      if (this.menuProfile()?.source === '订阅') { this.operation($r('sys.symbol.arrow_clockwise'), '同步') }
      this.operation($r('sys.symbol.list_square'), '批量选择')
      Divider().color($r('app.color.hair')).strokeWidth(0.7)
      this.operation($r('sys.symbol.trash'), '删除')
    }.width('100%').padding({ left: 16, right: 16, bottom: 18 })
  }

  @Builder
  private profileSlot(p: Profile) {
    Row() {
      this.item(p)
      if (!this.multi) {
        Stack() { overflowGlyph(muted) }.width(46).height(50)
          .onClick(() => this.presentMenu(p.id)).accessibilityText('配置操作，' +
            (this.lib.privacy ? '配置 ' + p.id.slice(0, 6) : p.name))
      }
    }.width(this.split ? '49%' : '100%').borderRadius(22).backgroundColor(card).enabled(this.ready && !this.busy)
  }

  @Builder
  private profileTools() {
    if (this.multi) {
      Row() {
        Button('完成').height(48).fontSize(16).layoutWeight(1).fontColor($r('app.color.dialog_action')).backgroundColor(Color.Transparent)
          .onClick(() => { this.multi = false; this.marked = [] })
        Divider().vertical(true).height(23).color($r('app.color.hair'))
        Button('删除 ' + this.marked.length + ' 项').height(48).fontSize(16).layoutWeight(1)
          .fontColor($r('app.color.dialog_destructive')).backgroundColor(Color.Transparent)
          .enabled(!this.busy && !!this.marked.length).onClick(() => this.deleteMarked())
      }.width('100%')
    } else if (!this.lib.privacy && (this.lib.profiles.length > 5 || this.profileQuery)) {
      Row({ space: 5 }) {
        glyph($r('sys.symbol.magnifyingglass'), muted, 17)
        TextInput({ placeholder: '搜索订阅或本地配置', text: this.profileQuery }).fontSize(15).layoutWeight(1)
          .fontColor(ink).backgroundColor(Color.Transparent).padding({ left: 6, right: 6 }).height(46).maxLength(80)
          .onChange((text: string) => { this.profileQuery = text })
        if (this.profileQuery) {
          Stack() { glyph($r('sys.symbol.xmark'), muted, 14) }.width(44).height(44).borderRadius(22)
            .onClick(() => { this.profileQuery = '' }).accessibilityText('清空搜索')
        }
      }.width('100%').padding({ left: 15, right: 4 }).backgroundColor(card).borderRadius(24)
    }
  }

  @Builder
  private firstProfile() {
    Column({ space: 12 }) {
      Stack() { glyph($r('sys.symbol.doc_text_fill'), accent, 48) }.width(82).height(82).borderRadius(27).backgroundColor(tint)
      Text('暂无配置').fontSize(21).fontWeight(FontWeight.Bold).fontColor(ink)
      Text('可从订阅链接、二维码或本机文件添加配置。').fontSize(14).fontColor(muted).textAlign(TextAlign.Center).padding({ left: 16, right: 16 })
      Row({ space: 6 }) {
        glyph($r('sys.symbol.plus_circle'), ink, 18)
        Text('添加配置').fontSize(15).fontWeight(FontWeight.Medium).fontColor(ink)
      }.padding({ left: 20, right: 20 }).constraintSize({ minHeight: 46 }).margin({ top: 4 })
        .borderRadius(24).backgroundColor(card).onClick(() => this.open('添加配置')).enabled(this.ready && !this.busy)
        .accessibilityGroup(true).accessibilityText('添加配置')
    }.width('100%').padding({ top: this.lowHeight ? 12 : 112, bottom: 32 })
  }

  @Builder
  private note(text: string) {
    Text(text).fontSize(14).lineSpacing(LengthMetrics.vp(4)).fontColor(muted).width('100%')
      .padding({ left: 5, right: 5, top: 3, bottom: 3 })
  }

  build() {
    Column({ space: 10 }) {
      if (!this.lib.profiles.length) {
        this.firstProfile()
      } else {
        this.profileTools()
        if (!this.lib.privacy) {
          ForEach(this.updateResults, (s: string) => { this.note(s) }, (s: string, i: number) => i + ':' + s)
        }
        if (this.profileQuery && !this.multi && !this.lib.privacy && !this.profileRows().length) {
          this.note('没有符合条件的配置，请修改搜索内容。')
        }
        ForEach(this.profileRows(), (row: Profile[]) => {
          if (this.split) {
            Flex({ direction: FlexDirection.Row, alignItems: ItemAlign.Stretch, justifyContent: FlexAlign.SpaceBetween }) {
              this.profileSlot(row[0])
              if (row.length > 1) { this.profileSlot(row[1]) }
            }.width('100%')
          } else { this.profileSlot(row[0]) }
        }, (row: Profile[]) => this.profileKey(row))
        if (!this.multi) {
          if (this.draft && this.phase === 'active') {
            Button('查看待生效版本').height(46).width('100%').fontSize(14).fontColor(accent).backgroundColor(tint)
              .enabled(!this.busy).onClick(() => this.open('待生效配置'))
          }
          this.note('点右侧「…」打开配置操作。')
        }
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
      .bindSheet($$this.menuVisible, this.menuContent(), {
        height: SheetSize.FIT_CONTENT, showClose: false, dragBar: true, backgroundColor: card,
        onDisappear: () => this.finishMenu()
      })
  }
}
