import { trafficNames } from '../../domain/AppCatalog'
import { readCatalog } from '../../storage/AppCatalogStore'
import { Vault } from '../../storage/Vault'
import { HistoryView, changeHistory, readHistory } from '../../storage/HistoryStore'
import { TrafficRow, historyRank, unknownTraffic } from '../../domain/TrafficHistory'
import { bytes } from '../../domain/Dashboard'
import { AppDialog } from '../../ui/AppDialog'
import { entryButton, caption } from '../../ui/Controls'

const ink: Resource = $r('app.color.ink')
const tint: Resource = $r('app.color.tint')
const accent: Resource = $r('app.color.accent')

@Component
export struct HistoryPanel {
  vault: Vault = new Vault()
  earliest: (day: string) => void = () => {}
  @Prop start: string
  @Prop end: string
  @State private view: HistoryView = new HistoryView()
  @State private field: number = 0
  @State private busy: boolean = false
  @State private failed: boolean = false
  private names: Map<string, string> = new Map()
  private visible: boolean = false

  aboutToAppear(): void {
    this.visible = true
    this.update()
  }

  aboutToDisappear(): void {
    this.visible = false
    this.view = new HistoryView()
  }

  private async update(enabled?: boolean, clear: boolean = false): Promise<void> {
    if (!this.visible || this.busy) return
    this.busy = true
    try {
      if (enabled !== undefined) await changeHistory(this.vault, enabled, clear)
      const next = await readHistory(this.vault)
      this.names.clear()
      if (next.book.days.length) {
        try { this.names = trafficNames(await readCatalog(this.vault), Date.now()) } catch {}
      }
      if (this.visible) {
        this.view = next
        let first = ''
        for (const day of next.book.days) {
          if (!first || day.day < first) first = day.day
        }
        this.earliest(first)
      }
      this.failed = false
    } catch {
      this.failed = true
    } finally {
      this.busy = false
    }
  }

  private enable(): void {
    AppDialog.show(this.getUIContext(), {
      title: '记录流量明细？',
      message: '应用标识、域名和节点名可能暴露访问习惯。仅在本机加密保存最近 30 天的统计。开启隐私模式会停止记录。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '开启记录', action: () => { this.update(true) } }
    })
  }

  private clear(): void {
    AppDialog.confirmRemoval(this.getUIContext(), this.view.enabled || this.failed ? '停止并清空明细？' : '清空历史排行？',
      '将删除所有日期的应用、域名和节点排行，无法恢复。每日总量会保留。', '清空明细',
      () => { this.update(false, true) })
  }

  private top(): TrafficRow[] {
    const rows = historyRank(this.view.book, this.start, this.end, this.field).slice(0, 10)
    if (this.field === 0) {
      for (const row of rows) {
        const name = this.names.get(row.name)
        if (name) row.name = name + ' · ' + row.name
      }
    }
    return rows
  }

  build() {
    Column({ space: 12 }) {
      Row() {
        Text('历史排行').fontSize(16).fontWeight(FontWeight.Medium).fontColor(ink)
        Blank()
        Button('刷新').fontSize(14).height(40).backgroundColor(tint).fontColor(accent).onClick(() => { this.update() })
      }.width('100%')
      if (this.failed) {
        caption(() => '明细读写失败，请刷新后重试。')
        entryButton('停止记录', () => { this.update(false) })
        entryButton('停止并清空明细', () => this.clear())
      } else {
        if (this.view.enabled || this.view.book.days.length) {
          Row({ space: 6 }) {
            ForEach(['应用', '域名', '节点'], (name: string, i: number) => {
              Button(name).layoutWeight(1).height(40).fontSize(14).fontColor(this.field === i ? Color.White : ink)
                .backgroundColor(this.field === i ? $r('app.color.primary') : tint).onClick(() => { this.field = i })
            })
          }.width('100%')
          if (!this.top().length) { caption(() => '所选时段暂无明细。') }
          ForEach(this.top(), (row: TrafficRow) => {
            Row({ space: 8 }) {
              Text(row.name).layoutWeight(1).fontSize(14).fontColor(ink).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
              Text('↑ ' + bytes(row.up) + '  ↓ ' + bytes(row.down)).fontSize(13).fontColor(accent)
            }.width('100%').accessibilityGroup(true)
          }, (row: TrafficRow) => JSON.stringify(row))
          if (this.field === 0 && unknownTraffic(this.view.book, this.start, this.end).length) {
            Text('为什么没识别到应用？').fontSize(14).fontWeight(FontWeight.Medium).fontColor(ink).width('100%')
            ForEach(unknownTraffic(this.view.book, this.start, this.end), (part: TrafficRow) => {
              Row({ space: 8 }) {
                Text(part.name).layoutWeight(1).fontSize(14).fontColor(ink)
                Text(bytes(part.up + part.down)).fontSize(14).fontColor(accent)
              }.width('100%').accessibilityGroup(true)
            }, (part: TrafficRow) => JSON.stringify(part))
            caption(() => '连接已结束或系统无法识别时，会归入未知应用。流量已计入总量。')
          } else if (this.field === 0 && this.top().length) {
            caption(() => '按 UID 统计。应用重装后，名称可能不准确。')
          }
          caption(() => '仅显示已记录的前 10 项。每天每类超出 64 项的已识别流量归入“其他”。')
        } else {
          caption(() => '按应用、域名和节点查看近 30 天用量。默认关闭。')
        }
        if (this.view.enabled) {
          entryButton('停止记录', () => { this.update(false) })
        } else {
          entryButton('开启记录', () => this.enable())
        }
        if (this.view.book.days.length || this.view.enabled) {
          Button(this.view.enabled ? '停止并清空明细' : '清空明细').fontSize(14).height(44).fontColor($r('app.color.danger'))
            .backgroundColor(Color.Transparent).onClick(() => this.clear())
        }
      }
    }.enabled(!this.busy).padding(16).width('100%').borderRadius(20).backgroundColor($r('app.color.card'))
  }
}
