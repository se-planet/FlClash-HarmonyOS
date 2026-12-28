import { FeedbackCard } from '../../ui/Feedback'
import { util } from '@kit.ArkTS'
import { describe, Profile, scopeLabel } from '../../domain/State'
import { core } from '../../platform/Core'
import { Vault } from '../../storage/Vault'
import { caption, entryButton } from '../../ui/Controls'

const example: string = "function main(config) {\n  config.rules.unshift('DOMAIN,example.org,DIRECT');\n  return config;\n}"
const ink: Resource = $r('app.color.ink')
const card: Resource = $r('app.color.card')
const accent: Resource = $r('app.color.accent')

class ScriptResult {
  text: string = ''
  before: number = 0
  after: number = 0
}

@Component
export struct RuleScript {
  @Prop @Watch('sourceChanged') profile: Profile
  @Prop @Watch('sourceChanged') privacy: boolean
  vault: Vault = new Vault()
  preview: (yaml: string, title: string, source: Profile) => void = () => {}
  @State private code: string = example
  @State private busy: boolean = false
  @State private error: string = ''
  @State private summary: string = ''
  private source: string = ''
  private generation: number = 0
  private output: string = ''
  private alive: boolean = true

  aboutToAppear(): void {
    this.source = this.identity()
  }

  aboutToDisappear(): void {
    this.alive = false
    this.invalidate()
    this.code = ''
  }

  private identity(): string {
    return this.privacy || !this.profile.id ? '' : this.profile.id + ':' + this.profile.info.revision + ':' + this.profile.updated
  }

  private sourceChanged(): void {
    const next = this.identity()
    if (this.source === next) return
    this.source = next
    this.invalidate()
    this.code = example
  }

  private invalidate(): void {
    this.generation++
    this.output = ''
    this.summary = ''
    this.error = ''
    this.busy = false
  }

  private edit(value: string): void {
    if (value === this.code) return
    this.invalidate()
    this.code = value
  }

  private current(ticket: number): boolean {
    return this.alive && ticket === this.generation && !!this.source && this.identity() === this.source
  }

  private async run(): Promise<void> {
    if (this.busy || !this.current(this.generation) || !this.code.trim()) return
    this.invalidate()
    const ticket = this.generation
    const script = this.code
    if (script.length > 32768 || new util.TextEncoder().encodeInto(script).byteLength > 32768) {
      this.error = '脚本超过 32 KiB，请精简后再运行。'
      return
    }
    this.busy = true
    try {
      const payload = await this.vault.payload(this.profile)
      if (!this.current(ticket)) return
      if (!payload.text) throw new Error('revision')
      const result = await core<ScriptResult>({ op: 'script', text: payload.text, script: script })
      if (!this.current(ticket)) return
      if (!result.text || !Number.isSafeInteger(result.before) || !Number.isSafeInteger(result.after) ||
        result.before < 0 || result.after < 1 || result.after > 50000) throw new Error('scriptResult')
      this.output = result.text
      this.summary = '原始规则 ' + result.before + ' 条  →  运行后 ' + result.after + ' 条'
    } catch (error) {
      if (!this.current(ticket)) return
      const code = (error as Error).message
      this.error = code === 'size' ? '脚本最多 32 KiB，输出配置最多 2 MiB。' :
        describe(['script', 'scriptResult', 'scriptTimeout', 'scriptSubRules', 'revision', 'key', 'provider', 'yaml'].includes(code) ? code : 'script')
    } finally {
      if (this.current(ticket)) this.busy = false
    }
  }

  private copyResult(): void {
    if (!this.output || this.busy || !this.current(this.generation)) return
    this.preview(this.output, '规则脚本副本', this.profile)
  }

  build() {
    Column({ space: 12 }) {
      if (this.privacy) {
        caption(() => '隐私模式已隐藏配置和脚本。关闭隐私模式后可编辑规则。')
      } else if (!this.profile.id) {
        caption(() => '请先导入并选择一份配置。')
      } else {
        Column({ space: 8 }) {
          Text(this.profile.name).fontSize(18).fontWeight(FontWeight.Bold).fontColor(ink)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text('脚本只处理当前配置的原始规则。不会修改原配置，也不会自动运行或保存脚本。')
            .fontSize(14).fontColor($r('app.color.muted'))
        }.alignItems(HorizontalAlign.Start).padding(17).width('100%').backgroundColor(card).borderRadius(22)
        caption(() => 'main(config) 只能读取 config.rules 字符串数组。请同步返回仅包含 rules 的对象。')
        TextArea({ text: this.code, placeholder: '输入 JavaScript 函数 main(config)' })
          .fontFamily('monospace').fontSize(15).lineHeight(22).fontColor(ink).height(202)
          .padding(16).backgroundColor(card).borderRadius(20).enableAutoFill(false).copyOption(CopyOptions.InApp)
          .accessibilityText('规则脚本编辑器').enabled(!this.busy).onChange((s: string) => this.edit(s))
        if (this.code === example) {
          caption(() => '示例会把 example.org 的直连规则加到首行。')
        } else if (!this.code) {
          entryButton('填入示例', () => this.edit(example))
        }
        caption(() => 'QuickJS 单次限时 250 毫秒，堆上限 16 MiB。脚本最多 32 KiB，不能访问登录凭据、文件、网络或 require。')
        if (this.error) { FeedbackCard({ kind: 'error', message: this.error }) }
        Button(this.busy ? '正在运行' : '运行脚本').fontSize(16).fontWeight(FontWeight.Medium)
          .fontColor(this.summary ? accent : Color.White).backgroundColor(this.summary ? $r('app.color.tint') : $r('app.color.primary'))
          .width('100%').constraintSize({ minHeight: 50 }).enabled(!this.busy && !!this.code.trim()).onClick(() => this.run())
        if (this.summary) {
          Column({ space: 9 }) {
            Text(this.summary).fontSize(17).fontWeight(FontWeight.Medium).fontColor(accent)
            Text('副本将保留当前自定义规则和按应用分流范围（' + scopeLabel(this.profile.routing.scope) +
              '），不携带订阅地址。预览后确认保存才会新增配置。').fontSize(14).fontColor(ink)
          }.alignItems(HorizontalAlign.Start).padding(17).width('100%').backgroundColor(card).borderRadius(22)
          entryButton('预览独立副本', () => this.copyResult(), true)
        }
      }
    }.width('100%')
  }
}
