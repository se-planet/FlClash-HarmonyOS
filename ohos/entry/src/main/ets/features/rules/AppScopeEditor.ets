import { FeedbackCard } from '../../ui/Feedback'
import { KeyboardAvoidMode } from '@kit.ArkUI'
import { AppDialog } from '../../ui/AppDialog'
import { AppIcon } from './AppIcon'
import { Profile, Routing, describe, scopeOf } from '../../domain/State'
import { Vault } from '../../storage/Vault'
import { AppDirectory, AppRow, DeviceCatalog } from '../../domain/AppCatalog'
import { readCatalog, forgetCatalog } from '../../storage/AppCatalogStore'
import { duplicate } from './RuleForms'
import { entryButton, glyph, overflowGlyph } from '../../ui/Controls'

const ink: Resource = $r('app.color.ink')
const muted: Resource = $r('app.color.muted')
const accent: Resource = $r('app.color.accent')
const card: Resource = $r('app.color.card')
const tint: Resource = $r('app.color.tint')
const modes: string[] = ['all', 'only', 'except']
const titles: string[] = ['全部应用', '仅接管', '绕过']

class AppList implements IDataSource {
  private listeners: DataChangeListener[] = []
  private items: AppRow[] = []

  totalCount(): number { return this.items.length }
  getData(index: number): AppRow { return this.items[index] }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) this.listeners.push(listener)
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((entry: DataChangeListener) => entry !== listener)
  }

  set(items: AppRow[]): void {
    if (items === this.items) return
    this.items = items
    this.listeners.forEach((entry: DataChangeListener) => entry.onDataReloaded())
  }

  removeSelected(bundle: string): void {
    // The selected view has its own array. Never splice one of the shared directory indexes.
    const index = this.items.findIndex((item: AppRow) => item.bundleName === bundle)
    if (index < 0) return
    this.items.splice(index, 1)
    this.listeners.forEach((entry: DataChangeListener) => entry.onDataDelete(index))
  }
}

@Component
export struct AppScopeEditor {
  @Prop profile: Profile
  @Prop privacy: boolean
  @Prop locked: boolean
  @Prop liveScope: string = ''
  close: () => void = () => {}
  vault: Vault = new Vault()
  submit: (routing: Routing) => void = () => {}
  dirty: (changed: boolean) => void = () => {}
  @StorageProp('catalogChanged') @Watch('reload') revision: string = ''
  @State private mode: string = 'all'
  @State private selected: Set<string> = new Set<string>()
  @State private synced: number = 0
  @State private combined: boolean = false
  @State private view: string = 'any'
  @State private query: string = ''
  @State private typing: boolean = false
  @State private searching: boolean = false
  @State private compact: boolean = false
  @State private narrow: boolean = false
  private field: SearchController = new SearchController()
  private previousAvoid: KeyboardAvoidMode = KeyboardAvoidMode.OFFSET
  @State private empty: boolean = false
  @State private error: string = ''
  @State private manual: boolean = false
  @State private entry: string = ''
  private scroller: Scroller = new Scroller()
  private catalog: DeviceCatalog = new DeviceCatalog()
  private directoryIndex: AppDirectory = new AppDirectory()
  private results: AppList = new AppList()
  private request: number = 0
  private alive: boolean = false

  aboutToAppear(): void {
    this.alive = true
    this.previousAvoid = this.getUIContext().getKeyboardAvoidMode()
    this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE)
    this.mode = this.profile.routing.scope.mode
    this.selected = new Set<string>(this.profile.routing.scope.bundles)
    this.rebuild()
    this.reload()
  }

  aboutToDisappear(): void {
    this.alive = false
    this.getUIContext().setKeyboardAvoidMode(this.previousAvoid)
    this.dirty(false)
  }

  private async reload(): Promise<void> {
    const request = ++this.request
    try {
      const data = await readCatalog(this.vault)
      if (!this.alive || request !== this.request) return
      this.catalog = data
      this.synced = data.syncedAt
      this.error = ''
      this.rebuild(false)
    } catch {
      if (this.alive && request === this.request) this.error = '本机清单读取失败，可重新同步。已选应用保留。'
    }
  }

  private rebuild(resetScroll: boolean = true): void {
    this.directoryIndex.update(this.catalog, Array.from(this.selected))
    this.combined = this.directoryIndex.combined
    if (!this.combined && this.view === 'common') this.view = 'any'
    this.search(resetScroll)
  }

  private search(resetScroll: boolean = true): void {
    this.results.set(this.directoryIndex.search(this.view, this.query, this.selected))
    this.empty = this.results.totalCount() === 0
    if (resetScroll && !this.manual) this.scroller.scrollEdge(Edge.Top)
  }

  private changed(): void {
    this.error = ''
    const previous = this.profile.routing.scope
    this.dirty(!!this.entry.trim() || this.mode !== previous.mode ||
      (this.mode !== 'all' && (this.selected.size !== previous.bundles.length ||
        Array.from(this.selected).join(',') !== previous.bundles.join(','))))
  }

  private setMode(mode: string): void {
    this.mode = mode
    if (mode === 'all') {
      this.view = 'any'
      this.query = ''
      this.searching = false
      this.typing = false
      this.search()
    }
    this.changed()
  }

  private toggle(app: AppRow): void {
    if (this.typing) this.field.stopEditing()
    if (this.locked || this.mode === 'all') return
    this.select(app.bundleName)
  }

  private clearSelection(): void {
    if (!this.alive || this.locked || !this.selected.size) return
    this.selected = new Set<string>()
    this.view = 'any'
    this.query = ''
    this.changed()
    this.rebuild()
  }

  private confirmClear(): void {
    if (this.locked || !this.selected.size) return
    AppDialog.warning(this.getUIContext(), {
      title: '清空已选应用？',
      message: '将移除本次选中的 ' + this.selected.size + ' 个应用。已保存的名单会保留。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '清空', action: () => this.clearSelection() }
    })
  }

  private toggleSearch(): void {
    this.searching = !this.searching
    if (!this.searching) {
      this.field.stopEditing()
      this.query = ''
      this.typing = false
      this.search()
    }
  }

  private options(): MenuElement[] {
    const items: MenuElement[] = [
      { value: '关闭', icon: this.mode === 'all' ? $r('app.media.ic_check') : undefined, action: () => this.setMode('all') },
      { value: '仅接管选中应用', icon: this.mode === 'only' ? $r('app.media.ic_check') : undefined,
        action: () => this.setMode('only') },
      { value: '绕过选中应用', icon: this.mode === 'except' ? $r('app.media.ic_check') : undefined,
        action: () => this.setMode('except') },
      { value: this.synced ? '清单管理' : '同步说明', action: () => this.manage() },
    ]
    if (this.mode !== 'all') {
      items.push({ value: '手动补充包名', action: () => { this.manual = true; this.error = '' } })
      items.push({ value: '清空已选应用', enabled: !!this.selected.size, action: () => this.confirmClear() })
    }
    return items
  }

  private select(key: string): void {
    if (this.selected.has(key)) {
      const next = new Set<string>(Array.from(this.selected))
      next.delete(key)
      this.selected = next
      if (this.view === 'selected') {
        this.results.removeSelected(key)
        this.empty = this.results.totalCount() === 0
      }
    } else if (this.selected.size < 256) {
      this.selected = new Set<string>(Array.from(this.selected).concat([key]))
    } else {
      this.error = '最多选择 256 个应用，请先取消部分选择。'
      return
    }
    this.changed()
  }

  private add(): void {
    try {
      const scope = scopeOf('only', this.entry + '\n' + Array.from(this.selected).join('\n'))
      this.selected = new Set<string>(scope.bundles)
      this.entry = ''
      this.manual = false
      this.query = ''
      this.view = 'selected'
      this.changed()
      this.rebuild()
    } catch (e) { this.error = describe((e as Error).message) }
  }

  private save(): void {
    if (this.locked || !this.alive) return
    try {
      const draft = duplicate(this.profile.routing)
      draft.scope = scopeOf(this.mode, Array.from(this.selected).join('\n'))
      this.submit(draft)
    } catch (e) { this.error = describe((e as Error).message) }
  }

  private apply(): void {
    if (this.mode === 'all' && this.profile.routing.scope.bundles.length) {
      const target = this.privacy ? '该配置' : '「' + this.profile.name + '」'
      AppDialog.warning(this.getUIContext(), {
        title: '清除已保存的名单？', message: target + '将在下次连接时恢复为全部应用。已保存的名单会清空。',
        primaryButton: { value: '取消', action: () => {} },
        secondaryButton: { value: '清除名单', action: () => this.save() }
      })
    } else this.save()
  }

  private status(): string {
    if (!this.synced) return '常用目录不代表已安装'
    const t = new Date(this.synced)
    return (t.getMonth() + 1) + '/' + t.getDate() + ' ' + t.getHours() + ':' +
      t.getMinutes().toString().padStart(2, '0') + ' · ' + this.catalog.items.length + ' 项 · ' +
      this.directoryIndex.iconCount + ' 个桌面图标'
  }

  private manage(): void {
    const prompt = '在 Mac 打开「同步应用清单」，选择设备。按回车同步名称和包名，输入 y 添加当前桌面的图标。' +
      '\n\n可以换页添加更多图标。'
    if (!this.synced) {
      AppDialog.notice(this.getUIContext(), {
        title: '从电脑同步', message: prompt + '\n\n也可直接使用常用目录。目录不代表已安装的应用。',
        confirm: { value: '知道了', action: () => {} }
      })
      return
    }
    AppDialog.warning(this.getUIContext(), {
      title: '管理同步清单', message: this.status() + '\n清单可能含系统组件。\n\n' + prompt +
        '\n\n清除后会移除清单和图标，配置中的选择会保留。',
      primaryButton: { value: '保留', action: () => {} },
      secondaryButton: { value: '清除清单', action: () => {
        if (!this.alive) return
        try {
          forgetCatalog(this.vault)
          this.request++
          this.catalog = new DeviceCatalog()
          this.synced = 0
          this.view = 'any'
          this.error = ''
          this.rebuild()
        } catch { this.error = '清单未清除，请稍后重试。' }
      } }
    })
  }

  private filterName(view: string): string {
    if (view === 'selected') return '已选 ' + (this.mode === 'all' ? 0 : this.selected.size)
    if (view === 'synced') return '已同步'
    if (view === 'common') return '常用'
    return this.combined ? '全部' : '常用 ' + this.directoryIndex.count
  }

  @Builder
  private filter(view: string) {
    Button(this.filterName(view)).fontSize(this.narrow ? 12 : 14).fontColor(this.view === view ? accent : muted)
      .backgroundColor(this.view === view ? tint : Color.Transparent).height(40)
      .layoutWeight(this.narrow && view === 'selected' ? 1.3 : 1)
      .padding({ left: 2, right: 2 }).maxFontScale(1.25)
      .onClick(() => {
        this.view = view
        if (view === 'selected') this.query = ''
        this.search()
      })
      .accessibilityText(this.filterName(view) + (view === this.view ? '，当前筛选' : ''))
  }

  @Builder
  private row(app: AppRow) {
    Row({ space: 11 }) {
      AppIcon({ app: app })
      Column({ space: 3 }) {
        Row({ space: 7 }) {
          Text(app.label).fontColor(ink).fontWeight(FontWeight.Medium).fontSize(16)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
          if (this.synced && (app.common || app.synced)) {
            Text(app.synced ? '已同步' : '未核实')
              .fontColor(app.synced ? $r('app.color.good') : muted).fontSize(12).maxFontScale(1.2)
          }
        }.width('100%')
        Text(app.bundleName).fontSize(12).fontColor(muted).wordBreak(WordBreak.BREAK_ALL)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Checkbox({ name: app.bundleName }).select(this.mode !== 'all' && this.selected.has(app.bundleName))
        .selectedColor($r('app.color.primary')).width(22).height(22).hitTestBehavior(HitTestMode.None)
    }.width('100%').constraintSize({ minHeight: 72 }).padding({ left: 15, right: 13, top: 11, bottom: 11 })
      .borderRadius(21).backgroundColor(this.mode !== 'all' && this.selected.has(app.bundleName) ? tint : card)
      .onClick(() => this.toggle(app))
      .accessibilityGroup(true).accessibilityText(app.label + '，' + app.bundleName +
        (this.mode !== 'all' && this.selected.has(app.bundleName) ? '，已选' : '，未选'))
  }

  // Measure the space left by the heading and keyboard, not the physical screen.
  private resize(height: number, width: number = 0): void {
    if (width > 0) this.narrow = width < 318
    if (height > 0) this.compact = height < (this.narrow ? 460 : 408)
  }

  private canSave(): boolean {
    return !this.typing && !this.manual && !this.locked && (this.mode !== 'all' || this.profile.routing.scope.mode !== 'all')
  }

  private saveLabel(): string {
    return this.mode === 'all' ? '保存为全部应用' : !this.selected.size ? '请选择应用' :
      this.privacy ? '保存至该配置' : '保存至 ' + this.profile.name
  }

  private editingLabel(): string {
    return '编辑配置 · ' + (this.privacy ? '名称已隐藏' : this.profile.name)
  }

  private effectLabel(): string {
    return this.liveScope ? '本次连接仍为「' + this.liveScope + '」。保存后需重新连接该配置。' :
      '保存后，连接该配置时生效。'
  }

  @Builder
  private scopeToolbar() {
    Row({ space: this.narrow ? 7 : 11 }) {
      Stack() { glyph($r('sys.symbol.chevron_left'), ink, 19) }.width(43).height(43).borderRadius(22)
        .backgroundColor(card).onClick(this.close).accessibilityText('返回')
      Text('应用访问控制').fontSize(this.narrow ? 18 : 21).fontWeight(FontWeight.Bold)
        .fontColor(ink).layoutWeight(1).minFontSize(14).maxFontSize(this.narrow ? 18 : 21).maxLines(2)
      if (!this.manual) {
        if (this.mode !== 'all') {
          Stack() {
            if (this.searching) { glyph($r('sys.symbol.xmark'), ink, 19) }
            else { glyph($r('sys.symbol.magnifyingglass'), ink, 19) }
          }
            .width(43).height(43).borderRadius(22).backgroundColor(card).onClick(() => this.toggleSearch())
            .accessibilityText(this.searching ? '关闭搜索' : '搜索应用')
        }
        Stack() { overflowGlyph(ink) }.width(43).height(43).borderRadius(22)
          .backgroundColor(card).bindMenu(this.options()).accessibilityText('应用选择菜单').enabled(!this.locked)
      }
    }.width('100%')
  }

  @Builder
  private inactive() {
    Scroll() {
      Column({ space: 13 }) {
        Stack() { glyph($r('sys.symbol.list_square'), muted, 36) }
          .width(76).height(76).borderRadius(24).backgroundColor(card)
        Text('应用分流已关闭').fontSize(18).fontColor(ink).fontWeight(FontWeight.Medium)
        Text('开启后，可选择哪些应用走 VPN。').fontColor(muted).fontSize(14).textAlign(TextAlign.Center)
        Text(this.editingLabel()).fontSize(14).fontColor(muted).maxLines(2).textAlign(TextAlign.Center)
        if (this.liveScope) {
          Text('本次连接 · ' + this.liveScope).fontSize(14).fontColor(muted)
        }
      }.width('100%').padding(12)
    }.width('100%').layoutWeight(1).align(Alignment.Center)
    Row({ space: 10 }) {
      glyph($r('sys.symbol.info_circle'), muted, 17)
      Text('按应用选择流量范围').fontColor(ink).fontSize(14).layoutWeight(1)
      Button('开启').fontSize(15).fontColor(accent).backgroundColor(tint).height(42)
        .onClick(() => this.setMode('only')).enabled(!this.locked)
    }.width('100%').backgroundColor(card).borderRadius(27).padding({ left: 14, right: 6, top: 6, bottom: 6 })
  }

  @Builder
  private modeBar() {
    Row({ space: 4 }) {
      ForEach(titles, (label: string, i: number) => {
        Button(label).fontSize(this.narrow ? 12 : 14).fontWeight(FontWeight.Medium)
          .fontColor(this.mode === modes[i] ? Color.White : muted)
          .height(45).layoutWeight(1).padding({ left: 2, right: 2 }).maxFontScale(1.2)
          .backgroundColor(this.mode === modes[i] ? $r('app.color.primary') : Color.Transparent)
          .onClick(() => this.setMode(modes[i]))
          .accessibilityText(label + (this.mode === modes[i] ? '，当前方式' : ''))
      })
    }.padding(4).width('100%').borderRadius(27).backgroundColor(card).enabled(!this.locked && !this.manual)
    Text(this.mode === 'only' ? '只有勾选的应用进入 VPN，其他应用直连。' :
      this.mode === 'except' ? '勾选的应用直连，其他应用进入 VPN。' :
      '恢复全部应用并保存后，将清空这份配置的应用名单。')
      .fontColor(muted).fontSize(14).width('100%').padding({ left: 4, right: 4 })
    Row({ space: 8 }) {
      Text(this.editingLabel()).fontSize(14).fontColor(ink).layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      Text('已选 ' + (this.mode === 'all' ? 0 : this.selected.size) + ' 项').fontSize(14).fontColor(muted)
      if (this.mode !== 'all') {
        Button('清空').fontColor(accent).fontSize(14).backgroundColor(Color.Transparent).height(40)
          .padding({ left: 7, right: 7 }).enabled(!this.locked && !!this.selected.size && !this.manual)
          .onClick(() => this.confirmClear())
      }
    }.width('100%').padding({ left: 5, right: 5 })
  }

  @Builder
  private filters() {
    Row() {
      this.filter('any')
      if (this.synced) { this.filter('synced') }
      if (this.combined) { this.filter('common') }
      this.filter('selected')
    }.padding(3).width('100%').borderRadius(24).backgroundColor(card)
    if (!this.typing) {
      Row() {
        Text(this.status()).layoutWeight(1).fontColor(muted).fontSize(13)
        Button(this.synced ? '清单管理' : '同步说明').fontColor(accent).fontSize(14).backgroundColor(Color.Transparent)
          .height(40).padding({ left: 10, right: 4 }).onClick(() => this.manage())
      }.width('100%').padding({ left: 4 }).margin({ top: -6, bottom: -6 })
    }
  }

  @Builder
  private directory() {
    if (this.searching || (this.compact && this.canSave())) {
      Row({ space: 8 }) {
        if (this.searching) {
          Search({ value: this.query, controller: this.field, placeholder: this.narrow ? '搜索应用' : '搜索应用名称或包名' })
            .layoutWeight(1).height(46).fontColor(ink).placeholderColor(muted).backgroundColor(card)
            .accessibilityText('搜索应用名称或包名')
            .onEditChange((editing: boolean) => { this.typing = editing })
            .onSubmit(() => this.field.stopEditing())
            .onChange((v: string) => { this.query = v; this.search() })
        } else {
          Text(this.editingLabel()).fontSize(14).fontColor(ink).layoutWeight(1)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (this.typing) {
          Button('完成').height(44).fontSize(15).fontColor(accent).backgroundColor(card)
            .onClick(() => this.field.stopEditing())
        } else if (this.compact && this.canSave()) {
          Button('保存').height(44).fontSize(15).fontColor(Color.White).backgroundColor($r('app.color.primary'))
            .padding({ left: this.narrow ? 9 : 16, right: this.narrow ? 9 : 16 })
            .enabled(this.mode === 'all' || this.selected.size > 0).onClick(() => this.apply())
            .accessibilityText(this.saveLabel())
        }
      }.width('100%')
    }
    if (!this.compact && this.mode !== 'all') { this.filters() }
    List({ space: 8, scroller: this.scroller }) {
      if (this.compact && !this.typing) {
        ListItem() {
          Column({ space: 8 }) {
            this.modeBar()
            if (this.error) { FeedbackCard({ kind: 'error', message: this.error }) }
            if (this.mode !== 'all') { this.filters() }
            this.effect()
          }.width('100%').alignItems(HorizontalAlign.Start)
        }
      }
      if (this.mode === 'all') {
        ListItem() { Text('使用该配置连接时，将接管全部符合条件的应用。').fontColor(muted).fontSize(14).padding(12) }
      } else if (this.empty) {
        ListItem() {
          Text(this.view === 'selected' && (this.mode === 'all' || !this.selected.size) ?
            '还没有勾选应用，请先在列表中选择。' : '未找到匹配项，试试其他名称、包名或筛选条件。')
            .fontColor(muted).fontSize(15).padding(16)
        }
      } else {
        LazyForEach(this.results, (app: AppRow) => {
          ListItem() { this.row(app) }
        }, (app: AppRow) => app.rowKey)
      }
    }.width('100%').layoutWeight(1).edgeEffect(EdgeEffect.Spring)
  }

  @Builder
  private supplement() {
    Scroll() {
      Column({ space: 12 }) {
        if (this.compact && this.error) { FeedbackCard({ kind: 'error', message: this.error }) }
        Text('手动补充包名').fontSize(18).fontColor(ink).fontWeight(FontWeight.Medium)
        Text('多个包名用换行、空格或逗号分隔。请核对鸿蒙包名，填写错误会让分流失效。')
          .fontSize(14).fontColor(muted)
        TextArea({ text: this.entry, placeholder: 'com.example.reader' }).fontColor(ink)
          .backgroundColor(card).height(112).padding(16).borderRadius(20)
          .onChange((v: string) => { this.entry = v; this.changed() })
        entryButton('加入已选', () => this.add(), true, () => !!this.entry.trim())
        entryButton('返回列表', () => { this.manual = false; this.entry = ''; this.changed() })
      }.width('100%').alignItems(HorizontalAlign.Start)
    }.layoutWeight(1).align(Alignment.Top)
  }

  @Builder
  private effect() {
    Text(this.effectLabel())
      .width('100%').fontColor(muted).fontSize(13).padding({ left: 4, right: 4 })
  }

  build() {
    Column({ space: 8 }) {
      this.scopeToolbar()
      if (this.locked) { Text('连接状态待确认，暂不能保存。').fontSize(14).fontColor(muted) }
      if (!this.compact && !this.typing && !this.manual &&
        (this.mode !== 'all' || this.profile.routing.scope.mode !== 'all')) { this.modeBar() }
      if (!this.compact && this.error) { FeedbackCard({ kind: 'error', message: this.error }) }
      if (this.manual) {
        this.supplement()
      } else if (this.mode === 'all' && this.profile.routing.scope.mode === 'all') {
        this.inactive()
      } else {
        this.directory()
        if (!this.compact && this.canSave()) {
          Button(this.saveLabel())
            .width('100%').height(52).fontColor(Color.White).fontSize(16).fontWeight(FontWeight.Medium)
            .backgroundColor($r('app.color.primary')).enabled(this.mode === 'all' || this.selected.size > 0)
            .onClick(() => this.apply())
          this.effect()
        }
      }
    }.width('100%').layoutWeight(1).alignItems(HorizontalAlign.Start)
      .onSizeChange((_old: SizeOptions, next: SizeOptions) => this.resize(Number(next.height), Number(next.width)))
  }
}
