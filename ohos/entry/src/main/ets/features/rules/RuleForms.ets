import { FeedbackCard } from '../../ui/Feedback'
import { caption, entryButton } from '../../ui/Controls'
import { AppDialog } from '../../ui/AppDialog'
import { Profile, Routing, Rule, kinds, updatedRouting, describe, Group } from '../../domain/State'

const ink: Resource = $r('app.color.ink')
const muted: Resource = $r('app.color.muted')
const accent: Resource = $r('app.color.accent')
const card: Resource = $r('app.color.card')
const tint: Resource = $r('app.color.tint')
const danger: Resource = $r('app.color.danger')
const types: string[] = ['域名后缀', '完整域名', '域名关键词', 'IPv4 网段', '目标端口']
const hints: string[] = ['example.org', 'www.example.org', 'example', '192.0.2.0/24', '443']
export function duplicate<T>(value: T): T { return JSON.parse(JSON.stringify(value)) as T }

@Builder
function choice(label: string, picked: () => boolean, tap: () => void) {
  Row({ space: 8 }) {
    Text(label).fontColor(picked() ? accent : ink).fontSize(16).layoutWeight(1)
    if (picked()) { Image($r('app.media.ic_check')).fillColor(accent).width(19).height(19) }
  }.constraintSize({ minHeight: 51 }).padding({ left: 18, right: 16, top: 9, bottom: 9 })
  .width('100%').backgroundColor(picked() ? tint : card).borderRadius(21).onClick(tap)
  .accessibilityGroup(true).accessibilityText(label + (picked() ? '，已选' : ''))
}

@Component
export struct RuleEditor {
  @Prop profile: Profile
  @Prop index: number
  @Prop seed: string = ''
  @Prop seedKind: string = ''
  @Prop fallback: boolean
  @Prop locked: boolean
  submit: (routing: Routing) => void = () => {}
  @State private kind: number = 0
  @State private value: string = ''
  @State private target: string = ''
  @State private search: string = ''
  @State private limit: number = 20
  @State private error: string = ''
  @State private showNodes: boolean = false
  @State private showKinds: boolean = false

  aboutToAppear(): void {
    if (this.index < 0 && !this.fallback && this.seed && kinds.includes(this.seedKind)) {
      this.kind = kinds.indexOf(this.seedKind)
      this.value = this.seed
    }
    const saved = this.profile.routing.rules[this.index]
    if (!this.fallback && saved) {
      this.kind = kinds.indexOf(saved.kind)
      this.value = saved.value
      this.target = saved.target
      this.showNodes = this.profile.info.nodes.includes(saved.target)
    } else {
      this.target = this.fallback ? this.profile.routing.fallback : 'DIRECT'
      this.showNodes = this.profile.info.nodes.includes(this.target)
    }
  }

  private choices(): string[] {
    const items = this.showNodes ? this.profile.info.nodes :
      ['DIRECT', 'REJECT'].concat(this.profile.info.groups.map((g: Group) => g.name))
    const q = this.search.trim().toLowerCase()
    return items.filter((v: string) => !v.includes(',') && (!q || v.toLowerCase().includes(q)))
  }

  private apply(): void {
    try {
      if (this.fallback) {
        const draft = duplicate(this.profile.routing)
        draft.fallback = this.target
        this.submit(draft)
      } else {
        const rule = new Rule()
        rule.kind = kinds[this.kind]
        rule.value = this.value
        rule.target = this.target
        rule.enabled = this.index < 0 || this.profile.routing.rules[this.index].enabled
        if (this.index < 0) {
          const existing = this.profile.routing.rules.findIndex((r: Rule) =>
            r.kind === rule.kind && r.value === rule.value.trim().toLowerCase().replace(/\.$/, ''))
          if (existing >= 0) {
            const next = duplicate(this.profile.routing)
            next.rules.splice(existing, 1)
            const updated = updatedRouting(next, rule, -1)
            AppDialog.warning(this.getUIContext(), {
              title: '替换现有规则？', message: rule.value + ' → ' + rule.target + '\n新规则会放在列表首位。',
              primaryButton: { value: '取消', action: () => {} },
              secondaryButton: { value: '替换', action: () => this.submit(updated) }
            })
            return
          }
        }
        this.submit(updatedRouting(this.profile.routing, rule, this.index))
      }
    } catch (e) { this.error = describe((e as Error).message) }
  }

  @Builder
  private typePicker() {
    Row({ space: 8 }) {
      Text(types[this.kind]).fontSize(16).fontColor(ink).layoutWeight(1)
      Text(kinds[this.kind]).fontSize(13).fontColor(muted)
      Image($r('app.media.ic_chevron')).width(16).height(16).fillColor(muted).rotate({ angle: this.showKinds ? -90 : 90 })
    }.width('100%').constraintSize({ minHeight: 54 }).padding(16).borderRadius(21).backgroundColor(card)
      .onClick(() => { this.showKinds = !this.showKinds }).accessibilityGroup(true)
    if (this.showKinds) {
      ForEach(types, (name: string, i: number) => {
        choice(name, () => i === this.kind, () => { this.kind = i; this.showKinds = false; this.error = '' })
      })
    }
    TextInput({ text: this.value, placeholder: hints[this.kind] }).fontColor(ink).height(53).backgroundColor(card)
      .maxLength(253).onChange((v: string) => { this.value = v; this.error = '' })
    if (this.kind === 0) { caption(() => '匹配该域名和所有子域名。新规则优先于原始规则。') }
    if (this.kind === 1) { caption(() => '仅匹配这个完整域名，不包含子域名。') }
    if (this.target === 'DIRECT') {
      caption(() => 'DIRECT 让已接管的请求直接访问目标。系统 VPN 的应用接管范围保持不变。')
    }
  }

  build() {
    Column({ space: 11 }) {
      if (this.fallback) {
        caption(() => '选择未匹配其他规则时的默认出口。修改只影响规则模式，不会替换其他规则引用的策略组。')
        choice('跟随原配置 · ' + (this.profile.info.originalExit || '未指定'), () => !this.target, () => { this.target = '' })
      } else {
        this.typePicker()
      }
      Text('目标  ·  ' + (this.target || this.profile.info.originalExit || '跟随原配置')).fontSize(17)
        .fontWeight(FontWeight.Medium).fontColor(ink).padding({ top: 5 })
      if (this.error) { FeedbackCard({ kind: 'error', message: this.error }) }
      if (this.fallback) {
        entryButton('保存默认出口', () => this.apply(), true, () => !this.locked)
      } else {
        entryButton('保存规则', () => this.apply(), true, () => !this.locked && !!this.value.trim())
      }
      Row({ space: 6 }) {
        ForEach(['策略组', '指定节点'], (name: string, i: number) => {
          Button(name).layoutWeight(1).height(46).fontSize(15).fontColor(this.showNodes === (i === 1) ? accent : muted)
            .backgroundColor(this.showNodes === (i === 1) ? tint : Color.Transparent)
            .onClick(() => { this.showNodes = i === 1; this.search = ''; this.limit = 20 })
        })
      }.backgroundColor(card).padding(4).borderRadius(27).width('100%')
      if (this.showNodes || this.profile.info.groups.length > 8) {
        TextInput({ placeholder: '搜索可用目标', text: this.search }).fontColor(ink).height(48).backgroundColor(card)
          .onChange((v: string) => { this.search = v; this.limit = 20 })
      }
      ForEach(this.choices().slice(0, this.limit), (v: string) => {
        choice(v === 'DIRECT' ? '直连 · DIRECT' : v === 'REJECT' ? '拒绝 · REJECT' : v, () => this.target === v,
          () => { this.target = v; this.error = '' })
      })
      if (!this.choices().length) { caption(() => '没有匹配的目标') }
      if (this.choices().length > this.limit) { entryButton('更多目标', () => { this.limit += 20 }) }
    }.width('100%').alignItems(HorizontalAlign.Start).enabled(!this.locked)
  }
}
