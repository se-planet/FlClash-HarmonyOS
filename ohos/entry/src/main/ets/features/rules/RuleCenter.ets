import { AppFeedback, FeedbackCard } from '../../ui/Feedback'
import { AppDialog } from '../../ui/AppDialog'
import { core, profileRequest } from '../../platform/Core'
import { Vault } from '../../storage/Vault'
import { Details, Profile, Routing, Rule, Trace, describe, hostname, routePath, ruleExit, ruleText, scopeLabel } from '../../domain/State'
import { AppScopeEditor } from './AppScopeEditor'
import { RuleEditor, duplicate } from './RuleForms'
import { caption, entryButton } from '../../ui/Controls'

const ink: Resource = $r('app.color.ink')
const muted: Resource = $r('app.color.muted')
const accent: Resource = $r('app.color.accent')
const card: Resource = $r('app.color.card')
const tint: Resource = $r('app.color.tint')
const danger: Resource = $r('app.color.danger')
const size: number = 24

class RuleLabel {
  kind: string = ''
  value: string = ''
  target: string = ''

  constructor(line: string) {
    const parts = line.split(',')
    const kind = parts[0].trim().toUpperCase()
    if (parts.length === 2 && (kind === 'MATCH' || kind === 'FINAL')) {
      this.kind = kind
      this.value = '未匹配流量'
      this.target = parts[1].trim()
    } else if (parts.length === 3 && !['AND', 'OR', 'NOT', 'SUB-RULE'].includes(kind)) {
      this.kind = kind
      this.value = parts[1].trim()
      this.target = parts[2].trim()
    } else this.value = line
  }
}

@Component
export struct RuleCenter {
  @Prop narrow: boolean = false
  @Prop shortWindow: boolean = false
  @Prop draft: boolean = false
  @Prop seed: string = ''
  @Prop seedKind: string = ''
  @Prop group: string = ''
  inspect: () => void = () => {}
  @Prop profile: Profile
  @Prop mode: string
  @Prop privacy: boolean
  @Prop locked: boolean
  @Prop active: boolean
  @Prop liveScope: string = ''
  @Prop standaloneScope: boolean = false
  @Prop picks: Record<string, string>
  @Link @Watch('resetView') section: string
  vault: Vault = new Vault()
  save: (p: Profile, r: Routing) => Promise<Profile> = async () => { throw new Error('store') }
  addProfile: () => void = () => {}
  close: () => void = () => {}
  exitSection: () => void = () => {}
  dirty: (changed: boolean) => void = () => {}
  private scroller: Scroller = new Scroller()
  private source: string[] = []
  private searchTimer: number = -1
  private mounted: boolean = false
  private loadingId: number = 0
  @State private error: string = ''
  @State private busy: boolean = false
  @State private loading: boolean = false
  @State private query: string = ''
  @State private tab: string = '合并'
  @State private results: number[] = []
  @State private pageStart: number = 0
  @State private index: number = -1
  @State private port: string = ''
  @State private host: string = ''
  @State private trace: Trace = new Trace()
  @State private checked: boolean = false
  @State private expanded: number = -1

  aboutToAppear(): void {
    this.mounted = true
    if (!this.privacy && this.profile.id && this.section !== '按应用分流') this.load()
  }

  aboutToDisappear(): void {
    this.mounted = false
    clearTimeout(this.searchTimer)
  }

  private resetView(): void {
    this.error = ''
    this.expanded = -1
    this.checked = false
    if (this.section !== '按应用分流') this.scroller.scrollEdge(Edge.Top)
  }

  private async load(profile: Profile = this.profile): Promise<void> {
    const request = ++this.loadingId
    this.loading = true
    this.results = []
    this.source = []
    this.error = ''
    try {
      if (this.tab === '自定义') { this.search(profile.routing.rules); return }
      const body = await this.vault.payload(profile)
      const command = profileRequest(body.text, profile.routing)
      command.op = this.tab === '合并' ? 'merged' : 'lines'
      command.revision = profile.info.revision
      const lines = await core<string[]>(command)
      if (!this.mounted || request !== this.loadingId) return
      this.source = lines
      this.search()
    } catch (e) {
      if (this.mounted && request === this.loadingId) this.error = describe((e as Error).message)
    } finally {
      if (this.mounted && request === this.loadingId) this.loading = false
    }
  }

  private search(rules: Rule[] = this.profile.routing.rules): void {
    clearTimeout(this.searchTimer)
    const value = this.query.trim().toLowerCase()
    const lines = this.tab === '自定义' ? rules.map((r: Rule) => ruleText(r)) : this.source
    const ids: number[] = []
    for (let i = 0; i < lines.length; i++) {
      if (!value || lines[i].toLowerCase().includes(value)) ids.push(i)
    }
    this.pageStart = 0
    this.expanded = -1
    this.results = ids
  }

  private async apply(routing: Routing): Promise<void> {
    if (this.busy || this.locked) return
    this.busy = true
    this.error = ''
    try {
      const saved = await this.save(this.profile, routing)
      if (!this.mounted) return
      if (this.standaloneScope && this.section === '按应用分流') {
        this.notifySaved(saved)
        this.exitSection()
        return
      }
      const reset = !!this.section
      const previousPage = this.pageStart
      if (this.section === '添加规则' || this.section === '编辑规则') {
        this.tab = '自定义'
        this.query = ''
      }
      this.seed = ''
      this.seedKind = ''
      this.section = ''
      this.checked = false
      this.expanded = -1
      if (this.tab === '合并') await this.load(saved)
      else this.search(routing.rules)
      if (!reset) this.pageStart = Math.min(previousPage, Math.max(0, Math.ceil(this.results.length / size) - 1) * size)
      this.notifySaved(saved)
    } catch (e) {
      this.error = describe((e as Error).message)
      if (this.section !== '按应用分流') this.scroller.scrollEdge(Edge.Top)
    } finally { this.busy = false }
  }

  private notifySaved(saved: Profile): void {
    const target = this.privacy || !saved.name ? '' : '至「' + saved.name + '」'
    AppFeedback.toast(this.getUIContext(), '已保存' + target + '，重新连接后生效', this.shortWindow)
  }

  private changeRule(i: number, action: string): void {
    const next = duplicate(this.profile.routing)
    if (action === '切换') next.rules[i].enabled = !next.rules[i].enabled
    else if (action === '删除') next.rules.splice(i, 1)
    else {
      const j = action === '上移' ? i - 1 : i + 1
      if (j < 0 || j >= next.rules.length) return
      next.rules.splice(j, 0, next.rules.splice(i, 1)[0])
    }
    this.apply(next)
  }

  private toggleLine(line: string): void {
    const next = duplicate(this.profile.routing)
    const i = next.muted.indexOf(line)
    if (i < 0) next.muted.push(line)
    else next.muted.splice(i, 1)
    this.apply(next)
  }

  private async testHost(): Promise<void> {
    this.checked = false
    this.error = ''
    this.busy = true
    try {
      const name = hostname(this.host, true)
      const profile = this.profile
      const request = profileRequest((await this.vault.payload(profile)).text, profile.routing)
      request.revision = profile.info.revision
      request.host = name
      if (this.port) {
        if (!/^[1-9][0-9]{0,4}$/.test(this.port) || Number(this.port) > 65535) throw new Error('port')
        request.port = Number(this.port)
      }
      const result = await core<Details>(request)
      if (!result.trace || result.revision !== this.profile.info.revision) throw new Error('revision')
      this.trace = result.trace
      this.checked = true
    } catch (e) { this.error = describe((e as Error).message) }
    finally { this.busy = false }
  }

  private path(): string {
    const target = this.mode === 'direct' ? 'DIRECT' : this.mode === 'global' ? 'GLOBAL' : this.trace.target
    return routePath(this.profile, target, this.picks, this.active && !this.draft).join('  →  ') || '未能推断'
  }

  private summary(): string {
    const status = this.draft ? '待生效版本' : this.active ? '当前连接' : '下次连接'
    if (this.mode === 'direct') return status + ' · 直连模式不使用规则'
    if (this.mode === 'global') return status + ' · 全局模式不使用规则'
    if (this.draft) return '新规则待生效 · 重连后使用'
    return status + '使用的规则'
  }

  @Builder
  private heading() {
    Row({ space: this.narrow ? 10 : 12 }) {
      Stack() { Image($r('app.media.ic_back')).width(21).height(21).fillColor(ink) }
      .width(48).height(48).borderRadius(24).backgroundColor(card).onClick(() => {
        if (this.section) this.exitSection()
        else this.close()
      }).accessibilityText('返回')
      Text(this.section === '按应用分流' ? '应用访问控制' : this.section === '兜底策略' ? '未匹配流量' : this.section || '规则管理').fontSize(this.narrow ? 22 : 24).fontWeight(FontWeight.Bold)
        .maxFontScale(1.4).fontColor(ink).layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (!this.section && this.profile.id && !this.privacy && !this.locked) {
        Stack() { Image($r('app.media.ic_add')).width(23).height(23).fillColor(ink) }
          .width(48).height(48).borderRadius(24).backgroundColor(card)
          .onClick(() => { this.index = -1; this.section = '添加规则' }).accessibilityText('添加规则')
      }
    }.width('100%').constraintSize({ minHeight: 52 })
    if (this.error) { FeedbackCard({ kind: 'error', message: this.error }) }
    if (this.busy || this.loading) { Progress({ value: 0, type: ProgressType.Linear }).width('100%').color(accent) }
    if (this.locked) { caption(() => '连接状态待确认，暂时只能查看和测试规则。') }
  }

  @Builder
  private shortcut(icon: Resource, name: string, sub: () => string) {
    Column({ space: 7 }) {
      Image(icon).width(23).height(23).fillColor(accent)
      Text(name === '规则入口' ? '策略组' : name).fontColor(ink).minFontSize(11).maxFontSize(15).maxLines(1).fontWeight(FontWeight.Medium)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(sub()).fontColor(muted).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).fontSize(12)
    }.layoutWeight(1).backgroundColor(card).padding({ top: 15, bottom: 14, left: 5, right: 5 })
      .borderRadius(21).onClick(() => { if (name === '规则入口') this.inspect(); else this.section = name }).accessibilityGroup(true)
  }

  @Builder
  private overview() {
    Column({ space: 7 }) {
      Row({ space: 8 }) {
        Text(this.profile.name).fontSize(18).fontColor(ink).fontWeight(FontWeight.Bold).layoutWeight(1)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.profile.info.effective + ' 条').fontColor(accent).fontSize(16).fontWeight(FontWeight.Medium)
      }.width('100%')
      Text(this.summary()).fontSize(14).fontColor(muted)
    }.width('100%').alignItems(HorizontalAlign.Start).backgroundColor(card).padding(17).borderRadius(23)
    Row({ space: 9 }) {
      this.shortcut($r('app.media.ic_policy'), '规则入口', () => this.group)
      this.shortcut($r('app.media.ic_shield'), '规则测试', () => '域名 / IP')
      this.shortcut($r('app.media.ic_apps'), '按应用分流', () => scopeLabel(this.profile.routing.scope))
    }.width('100%')
    Row({ space: 6 }) {
      Text('未匹配流量').fontSize(14).fontColor(muted)
      Text(ruleExit(this.profile) || '跟随原配置').fontColor(accent).fontSize(15).textAlign(TextAlign.End).layoutWeight(1)
        .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      Image($r('app.media.ic_chevron')).fillColor(muted).width(16).height(16)
    }.backgroundColor(card).borderRadius(20).padding(15).width('100%').onClick(() => { this.section = '兜底策略' })
      .accessibilityGroup(true).accessibilityText('未匹配流量使用 ' + (ruleExit(this.profile) || '原配置策略'))
    TextInput({ placeholder: '搜索规则或策略', text: this.query })
      .height(50).fontColor(ink).backgroundColor(card).onChange((s: string) => {
        this.query = s
        clearTimeout(this.searchTimer)
        this.searchTimer = setTimeout(() => this.search(), 160)
      })
    Row({ space: 4 }) {
      ForEach(['合并', '自定义', '原始'], (name: string) => {
        Button(name === '合并' ? '匹配顺序' : name === '自定义' ? '自定义 ' + this.profile.routing.rules.length :
          (this.profile.source === '订阅' ? '订阅 ' : '原始 ') + this.profile.info.rules).layoutWeight(1)
          .fontSize(this.narrow ? 12 : 14).fontColor(name === this.tab ? Color.White : muted).height(47).padding({ left: 3, right: 3 })
          .backgroundColor(name === this.tab ? $r('app.color.primary') : Color.Transparent)
          .onClick(() => { if (this.tab !== name) { this.tab = name; this.load() } })
      })
    }.padding(4).backgroundColor(card).borderRadius(27).width('100%')
  }

  @Builder
  private command(label: string, action: () => void, available: () => boolean = () => true) {
    Button(label).fontSize(14).fontColor(label === '删除' ? danger : accent).height(46)
      .padding({ left: 7, right: 7 }).backgroundColor(tint).layoutWeight(1).enabled(available() && !this.locked)
      .onClick(action)
  }

  @Builder
  private localRule(i: number, r: Rule) {
    Row({ space: 10 }) {
      Column({ space: 6 }) {
        Text((i + 1) + '  ·  ' + r.kind).fontColor(muted).fontSize(12)
        Text(r.value).fontColor(r.enabled ? ink : muted).fontWeight(FontWeight.Medium).fontSize(17)
          .wordBreak(WordBreak.BREAK_ALL).maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text('→  ' + r.target).fontColor(accent).fontSize(14).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        .onClick(() => { this.index = i; this.section = '编辑规则' }).accessibilityGroup(true)
      Toggle({ type: ToggleType.Switch, isOn: r.enabled }).enabled(!this.locked && !this.busy)
        .onChange((v: boolean) => { if (v !== r.enabled) this.changeRule(i, '切换') }).accessibilityText('启用 ' + r.value)
    }.width('100%')
    if (!this.locked) {
      Row({ space: 6 }) {
        this.command('编辑', () => { this.index = i; this.section = '编辑规则' })
        this.command('上移', () => this.changeRule(i, '上移'), () => i > 0)
        this.command('下移', () => this.changeRule(i, '下移'), () => i < this.profile.routing.rules.length - 1)
        this.command('删除', () => {
          AppDialog.warning(this.getUIContext(), {
            title: '删除规则？', message: r.value + ' → ' + r.target,
            primaryButton: { value: '取消', action: () => {} },
            secondaryButton: { value: '删除', action: () => this.changeRule(i, '删除') }
          })
        })
      }.width('100%')
    }
  }

  @Builder
  private savedRule(i: number, line: string, label: RuleLabel) {
    Row({ space: 8 }) {
      Text('#' + (i + 1) + (label.kind ? '  ·  ' + label.kind : '')).fontSize(12).fontColor(muted)
        .flexShrink(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.tab === '合并') {
        if (i < this.profile.info.priority) { Text('自定义').fontSize(13).fontColor(accent) }
      } else if (i === this.profile.info.exitIndex && this.profile.routing.fallback) {
        Text('已覆盖 → ' + this.profile.routing.fallback).fontSize(13).fontColor(accent).layoutWeight(1)
      } else if (this.profile.routing.muted.includes(line)) {
        Text('已停用').fontSize(13).fontColor(danger)
      } else if (this.profile.info.exitIndex >= 0 && i > this.profile.info.exitIndex) {
        Text('在兜底规则之后').fontSize(13).fontColor(muted)
      }
      Blank()
      Image($r('app.media.ic_chevron')).fillColor(muted).height(16).width(16).rotate({ angle: this.expanded === i ? -90 : 90 })
    }.width('100%')
    Text(label.value).fontSize(16).fontWeight(FontWeight.Medium).fontColor(ink).width('100%')
      .maxLines(this.expanded === i ? 4096 : 3).textOverflow({ overflow: TextOverflow.Ellipsis })
    if (label.target) {
      Text('→  ' + label.target).fontSize(14).fontColor(accent).width('100%')
        .maxLines(this.expanded === i ? 4096 : 2).textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    if (this.expanded === i && label.kind) {
      Text(line).fontSize(13).fontColor(muted).wordBreak(WordBreak.BREAK_ALL).width('100%').copyOption(CopyOptions.InApp)
    }
    if (this.tab === '原始' && this.expanded === i && !this.locked) {
      if (i === this.profile.info.exitIndex) {
        entryButton('调整默认出口', () => { this.section = '兜底策略' })
      } else {
        caption(() => '仅修改本机设置，更新时按完整规则匹配。同一行内容重复时会一并处理。')
        if (this.profile.routing.muted.includes(line)) {
          entryButton('恢复这条规则', () => this.toggleLine(line))
        } else {
          entryButton('停用这条规则', () => this.toggleLine(line))
        }
      }
    }
  }

  @Builder
  private ruleList() {
    caption(() => this.tab === '合并' ? '从上往下匹配，已停用的规则不参与。' :
      this.tab === '自定义' ? '自定义规则先于原始规则匹配。' :
      '点按查看详情。停用会保留原规则，已停用 ' + this.profile.info.suppressed + ' 条。')
    if (!this.loading && !this.results.length && !this.error) {
      caption(() => this.query.trim() ? '没有匹配的规则，换个关键词试试。' : this.tab === '自定义' ? '还没有自定义规则。' : '没有可显示的规则。')
      if (!this.locked && this.tab === '自定义') {
        entryButton('添加规则', () => { this.index = -1; this.section = '添加规则' }, true)
      }
    }
    if (this.results.length > size || this.query) {
      Row({ space: this.narrow ? 5 : 10 }) {
        Button('上一页').fontSize(14).fontColor(accent).backgroundColor(tint).height(46).enabled(this.pageStart > 0)
          .padding({ left: this.narrow ? 9 : 16, right: this.narrow ? 9 : 16 })
          .onClick(() => this.move(-size))
        Text((Math.floor(this.pageStart / size) + 1) + ' / ' + Math.max(1, Math.ceil(this.results.length / size)) +
          (this.narrow ? '\n' : '  ·  ') + this.results.length + ' 条').fontColor(muted).fontSize(this.narrow ? 13 : 14)
          .layoutWeight(1).textAlign(TextAlign.Center)
        Button('下一页').fontSize(14).fontColor(accent).backgroundColor(tint).height(46)
          .padding({ left: this.narrow ? 9 : 16, right: this.narrow ? 9 : 16 })
          .enabled(this.pageStart + size < this.results.length).onClick(() => this.move(size))
      }.width('100%')
    }
    ForEach(this.results.slice(this.pageStart, this.pageStart + size), (i: number) => {
      Column({ space: 10 }) {
        if (this.tab === '自定义' && this.profile.routing.rules[i]) {
          this.localRule(i, this.profile.routing.rules[i])
        } else if (this.tab !== '自定义' && this.source[i]) {
          this.savedRule(i, this.source[i], new RuleLabel(this.source[i]))
        }
      }.backgroundColor(card).padding(16).borderRadius(22).width('100%')
        .onClick(() => { if (this.tab !== '自定义') this.expanded = this.expanded === i ? -1 : i })
    }, (i: number) => (this.tab === '自定义' ? 'L' + JSON.stringify(this.profile.routing.rules[i]) : this.tab + this.profile.info.revision) + i)
    if (this.pageStart + size < this.results.length) { entryButton('下一页', () => this.move(size)) }
    if (this.pageStart > 0) { entryButton('上一页', () => this.move(-size)) }
  }

  private move(delta: number): void {
    this.pageStart += delta
    this.expanded = -1
    this.scroller.scrollEdge(Edge.Top)
  }

  @Builder
  private checker() {
    Column({ space: 6 }) {
      Text(this.profile.name).fontSize(17).fontWeight(FontWeight.Bold).fontColor(ink)
        .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.summary() + ' · ' + this.profile.info.effective + ' 条规则').fontSize(14).fontColor(muted)
    }.width('100%').alignItems(HorizontalAlign.Start).backgroundColor(card).padding(16).borderRadius(21)
    TextInput({ text: this.host, placeholder: '输入域名或 IPv4，如 example.org' })
      .fontColor(ink).height(54).backgroundColor(card).maxLength(254).enabled(!this.busy)
      .onChange((v: string) => { this.host = v; this.checked = false; this.error = '' })
      .onSubmit(() => { if (this.host.trim() && !this.busy) this.testHost() })
    TextInput({ text: this.port, placeholder: '目标端口（可选），如 443' }).type(InputType.Number)
      .fontColor(ink).height(50).backgroundColor(card).maxLength(5).enabled(!this.busy)
      .onChange((v: string) => { this.port = v; this.checked = false; this.error = '' })
      .onSubmit(() => { if (this.host.trim() && !this.busy) this.testHost() })
    entryButton('测试匹配', () => this.testHost(), true, () => !!this.host.trim() && !this.busy)
    if (this.checked) {
      Column({ space: 10 }) {
        Text(this.draft ? '新版生效后的预计出口' : this.active ? '当前规则的预计出口' : '下次连接的预计出口')
          .fontSize(14).fontColor(muted)
        Text(this.path()).fontSize(20).fontWeight(FontWeight.Bold).fontColor(accent)
        if (this.mode !== 'rule') {
          Text('当前模式不使用这条匹配结果。').fontSize(14).fontColor(muted)
        }
        Text(this.trace.number ? (this.trace.number <= this.profile.info.priority ? '自定义规则 · ' : '') +
          '合并后第 ' + this.trace.number + ' 条' : '暂未找到可确定的规则')
          .fontSize(14).fontColor(muted)
        if (this.trace.line) { Text(this.trace.line.split(',').join(', ')).fontSize(15).fontColor(ink) }
        if (this.trace.uncertain) {
          Text('有 ' + this.trace.uncertain + ' 条更靠前的规则无法离线确认，实际结果可能不同。')
            .fontSize(14).fontColor(danger)
        }
      }.width('100%').alignItems(HorizontalAlign.Start).backgroundColor(card).padding(19).borderRadius(23)
    }
    caption(() => '只测试进入 VPN 的流量，不查询 DNS，也不发送请求。实际出口还取决于应用范围、自动策略和网络。')
  }

  build() {
    if (this.section === '按应用分流' && this.profile.id && !this.privacy) {
      Column() {
        Column({ space: 12 }) {
          if (this.error) { FeedbackCard({ kind: 'error', message: this.error }) }
          if (this.busy) { Progress({ value: 0, type: ProgressType.Linear }).width('100%').color(accent) }
          AppScopeEditor({ profile: this.profile, privacy: this.privacy, locked: this.locked, vault: this.vault, dirty: this.dirty,
            liveScope: this.liveScope, close: this.exitSection, submit: (r: Routing) => this.apply(r) })
        }.width('100%').height('100%').constraintSize({ maxWidth: 680 })
          .padding({ left: this.narrow ? 11 : 18, right: this.narrow ? 11 : 18, top: this.shortWindow ? 8 : 15, bottom: 18 })
          .enabled(!this.busy)
      }.width('100%').height('100%').backgroundColor($r('app.color.surface'))
    } else {
      this.scrollView()
    }
  }

  @Builder
  private scrollView() {
    Column({ space: 12 }) {
      this.heading()
      Scroll(this.scroller) {
        Column({ space: 12 }) {
        if (!this.profile.id) {
          caption(() => '导入一份配置，即可查看规则或添加自定义分流。')
          entryButton('添加配置', this.addProfile, true)
        } else if (this.privacy) {
          caption(() => '隐私模式下隐藏规则、应用名单和节点。可在「工具」的「主题」中关闭名称隐藏。')
        } else if (this.section === '兜底策略' || this.section === '添加规则' || this.section === '编辑规则') {
          caption(() => this.profile.name + ' · ' + this.summary())
          RuleEditor({ profile: this.profile, seed: this.seed, seedKind: this.seedKind, fallback: this.section === '兜底策略', index: this.index,
            locked: this.locked, submit: (r: Routing) => this.apply(r) })
        } else if (this.section === '规则测试') {
          this.checker()
        } else {
          this.overview()
          this.ruleList()
        }
        }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: 54 }).enabled(!this.busy)
      }.width('100%').layoutWeight(1).align(Alignment.Top)
    }.width('100%').height('100%').constraintSize({ maxWidth: 730 })
      .padding({ left: this.narrow ? 11 : 18, right: this.narrow ? 11 : 18, top: this.shortWindow ? 8 : 15 })
      .backgroundColor($r('app.color.surface'))
  }
}
