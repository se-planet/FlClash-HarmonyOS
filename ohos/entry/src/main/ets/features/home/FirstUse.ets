import { FeedbackCard } from '../../ui/Feedback'
import { LibraryTransfer } from '../../ui/LibraryTransfer'
import { HistoryEntry } from '../../storage/CommitJournal'
const ink: Resource = $r('app.color.ink')
const card: Resource = $r('app.color.card')

@Component
export struct FirstUse {
  @BuilderParam disclaimer: () => void
  @Prop historical: HistoryEntry[] = []
  @Prop inspected: boolean = false
  restore: (row: HistoryEntry) => void = () => {}
  localCopy: (slot: string) => void = () => {}
  preview: (text: string, active: () => boolean) => Promise<void> = async () => {}
  @Prop canInspect: boolean = false
  inspect: () => void = () => {}
  @Prop retry: boolean = false
  reload: () => void = () => {}
  @Prop available: boolean
  @Prop error: string
  quit: () => void = () => {}
  accept: () => void = () => {}

  build() {
    Stack() {
      Column() {}.width('100%').height('100%').backgroundColor('#6912121C')
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      Column({ space: 14 }) {
        Image($r('app.media.flclash')).width(54).height(54).borderRadius(17)
        Text(this.retry ? '配置暂不可用' : '使用 FlClash 前').fontWeight(FontWeight.Bold).fontColor(ink).fontSize(22)
        Scroll() {
          Column({ space: 12 }) {
            if (this.canInspect) {
              Text('当前配置库只读。可以离线核验历史记录，未确认提交的快照仅供参考，不会自动启用或覆盖原库。')
              Button('核验本机整库备份').enabled(this.retry).onClick(() => this.localCopy('manual'))
              Button('核验手动历史 A').enabled(this.retry).onClick(() => this.localCopy('manualA'))
              Button('核验手动历史 B').enabled(this.retry).onClick(() => this.localCopy('manualB'))
              Button('核验替换前副本').enabled(this.retry).onClick(() => this.localCopy('undo'))
              Button('核验内核切换前副本').enabled(this.retry).onClick(() => this.localCopy('kernel'))
              Button('核验重连前副本').enabled(this.retry).onClick(() => this.localCopy('restart'))
              Text('也可以从加密整库文件恢复到独立目录。')
              LibraryTransfer({ recovery: true, preview: this.preview })
              if (this.inspected && !this.historical.length) { Text('没有找到可核验的历史记录。') }
              ForEach(this.historical, (row: HistoryEntry) => {
                Text((row.version ? '历史快照 ' + row.version : '旧版记录') + (row.demo ? ' · 示例' : '') +
                  ' · ' + row.nodes + ' 个节点 · ' + row.rules + ' 条规则 · ' + (row.verified ? '正文已核验' : '仅摘要')).fontSize(14)
                if (row.verified) {
                  Button('另存为独立副本').enabled(this.retry).onClick(() => this.restore(row))
                }
              })
              Button('核验历史配置').enabled(this.retry).onClick(() => this.inspect())
            } else {
              this.disclaimer()
            }
          }.width('100%').alignItems(HorizontalAlign.Start)
            .foregroundColor(ink)
        }.constraintSize({ maxHeight: '54%' }).scrollBar(BarState.Auto)
        Row() {
          Button('退出').layoutWeight(1).height(48).backgroundColor(Color.Transparent).fontColor($r('app.color.dialog_action'))
            .onClick(() => this.quit())
          Divider().vertical(true).height(23).color($r('app.color.hair'))
          Button(this.retry ? '重新读取' : '已阅读，继续').layoutWeight(1).height(48)
            .backgroundColor(Color.Transparent).fontColor($r('app.color.dialog_destructive'))
            .enabled(this.retry || this.available).onClick(() => {
              if (this.retry) this.reload()
              else this.accept()
            })
        }.width('100%')
        if (this.error) { FeedbackCard({ kind: 'error', message: this.error }) }
      }.width('92%').constraintSize({ maxWidth: 430, maxHeight: '94%' }).padding(20).borderRadius(30).backgroundColor(card)
    }.width('100%').height('100%')
  }
}
