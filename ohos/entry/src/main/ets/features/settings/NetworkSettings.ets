import { FeedbackCard } from '../../ui/Feedback'
import { customResolvers } from '../../domain/Network'
import { caption, entryButton } from '../../ui/Controls'
import { resolverDraft } from './ResolverDraft'

const ink: Resource = $r('app.color.ink')
const muted: Resource = $r('app.color.muted')
const card: Resource = $r('app.color.card')

@Component
export struct NetworkSettings {
  @Prop ipv6: boolean = false
  @Prop servers: string[] = []
  @Prop busy: boolean = false
  save: (ipv6: boolean, servers: string[]) => void = () => {}
  @State private dual: boolean = false
  @State private custom: boolean = false
  @State private input: string = ''
  @State private error: string = ''

  aboutToAppear(): void {
    this.dual = this.ipv6
    this.custom = this.servers.length > 0
    this.input = this.servers.join('\n')
  }

  private apply(): void {
    if (this.busy) return
    let servers: string[] = []
    if (this.custom) {
      const draft = resolverDraft(this.input, this.dual, customResolvers)
      this.error = draft.error
      if (draft.error) return
      servers = draft.servers
    }
    this.save(this.dual, servers)
  }

  @Builder
  private option(name: string, value: () => boolean, detail: () => string, change: (checked: boolean) => void) {
    Row({ space: 12 }) {
      Column({ space: 5 }) {
        Text(name).fontSize(17).fontWeight(FontWeight.Medium).fontColor(ink)
        Text(detail()).fontSize(14).fontColor(muted).lineHeight(20)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: value() }).selectedColor($r('app.color.primary'))
        .accessibilityText(name).enabled(!this.busy)
        .onChange((checked: boolean) => { change(checked); this.error = '' })
    }.width('100%').padding(17).backgroundColor(card).borderRadius(22)
  }

  build() {
    Column({ space: 12 }) {
      this.option('IPv6 双栈隧道', () => this.dual,
        () => this.dual ? '同时申请 IPv4 和 IPv6。IPv6 仍可能直连，请连接后核对两种出口。' :
          '仅申请 IPv4，IPv6 可能直连。',
        (v: boolean) => { this.dual = v })
      this.option('自定义 DNS', () => this.custom,
        () => this.custom ? '通过系统网络向指定服务器发送明文 DNS 查询，端口 53。' : '使用当前网络的 DNS。',
        (v: boolean) => { this.custom = v })
      if (this.custom) {
        TextArea({ text: this.input, placeholder: '输入 DNS 服务器 IP 地址，每行一个' })
          .accessibilityText('DNS 服务器地址').fontSize(16).fontColor(ink).height(128)
          .backgroundColor(card).padding(16).borderRadius(22).enabled(!this.busy)
          .onChange((v: string) => { this.input = v; this.error = '' })
        if (this.error) { FeedbackCard({ kind: 'error', message: this.error }) }
        caption(() => '最多 4 个地址，不能用回环或虚拟网卡地址。连接前会查询 example.org。解析失败会停止连接。可改回系统 DNS 后重试。')
      }
      caption(() => '适用于所有配置。导入配置时会移除其中的全局 DNS 覆写。保存后在下次连接时生效。')
      entryButton('保存网络设置', () => this.apply(), true, () => !this.busy)
      if (this.ipv6 || this.servers.length > 0 || this.dual || this.custom) {
        entryButton('填入默认值', () => {
          this.dual = false
          this.custom = false
          this.input = ''
          this.error = ''
        }, false, () => !this.busy)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
