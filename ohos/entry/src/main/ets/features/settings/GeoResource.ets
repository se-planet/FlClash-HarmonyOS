import { GeoStore, GeoVersion } from '../../storage/GeoStore'
import { caption, entryButton } from '../../ui/Controls'
import { AppDialog } from '../../ui/AppDialog'
import { FeedbackCard } from '../../ui/Feedback'

@Component
export struct GeoResource {
  @Prop locked: boolean = true
  allowed: () => boolean = () => false
  @State private current: GeoVersion = new GeoVersion()
  @State private damaged: boolean = false
  @State private ready: boolean = false
  @State private message: string = ''
  @State private failed: boolean = false
  @State private busy: boolean = false
  private store?: GeoStore
  private ticket: number = 0

  async aboutToAppear(): Promise<void> {
    const token = ++this.ticket
    this.store = new GeoStore(this.getUIContext().getHostContext()!.cacheDir)
    try {
      const state = await this.store.inspect()
      if (token !== this.ticket) return
      this.current = state
      this.ready = true
    } catch (err) {
      if (token !== this.ticket) return
      this.damaged = ['size', 'format'].includes((err as Error).message)
      this.message = this.damaged ? 'GEOIP 文件损坏。可移除损坏文件，恢复内置版。' : '无法读取 GEOIP，请检查存储空间后重试。'
      this.failed = true
    }
  }

  aboutToDisappear(): void {
    this.ticket++
    this.store?.cancel()
  }

  private confirm(action: string): void {
    const ticket = this.ticket
    const update = action === 'refresh'
    AppDialog.show(this.getUIContext(), {
      title: update ? '更新 GEOIP？' : action === 'builtin' || action === 'repair' ? '恢复内置数据库？' : '回退 GEOIP？',
      message: update ? '从 GitHub 下载 MetaCubeX 数据库，校验通过后替换当前版本。' :
        '替换当前数据库，下次连接使用。不会更改配置或订阅。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: update ? '更新' : '恢复', action: () => {
        if (this.ticket === ticket && this.allowed()) this.run(action)
      } }
    })
  }

  private async run(action: string): Promise<void> {
    if (!this.store || (!this.ready && action !== 'repair') || this.busy || this.locked) return
    const ticket = ++this.ticket
    this.busy = true
    this.message = ''
    const before = this.current
    try {
      const valid = (): boolean => ticket === this.ticket && !this.locked && this.allowed()
      const result = action === 'repair' ? await this.store.repair(valid) : await this.store.refresh(before, action, valid)
      if (ticket !== this.ticket) return
      this.ready = true
      this.damaged = false
      this.current = result
      this.failed = false
      this.message = action === 'repair' ? '已恢复内置版。' : result.hash === before.hash ? '已是最新版本。' : '已替换，下次连接使用。'
    } catch (e) {
      if (ticket !== this.ticket) return
      this.failed = true
      const code = (e as Error).message
      this.message = code === 'release' ? '无法查询 GitHub 版本，已保留原版。' :
        code === 'download' ? '数据库下载失败，已保留原版。' :
        ['size', 'manifest', 'format', 'verify'].includes(code) ? '文件校验失败，已保留原版。请稍后重试。' :
        code === 'expired' ? '状态已变化，请重新打开资源页。' : '校验或写入失败，已保留原版。请检查可用空间。'
    } finally {
      if (ticket === this.ticket) this.busy = false
    }
  }

  build() {
    Column({ space: 12 }) {
      if (this.ready) { caption(() => 'GEOIP  ·  ' + this.current.label()) }
      if (this.ready && !this.current.installed()) {
        caption(() => '内置库仅匹配国家和地区。在线更新将改用 MetaCubeX 数据。')
      }
      if (this.locked) { caption(() => '断开 VPN 后可更换数据库。') }
      if (this.message) { FeedbackCard({ kind: this.failed ? 'error' : 'success', message: this.message }) }
      if (this.busy) {
        caption(() => '正在校验并更新…')
      } else if (this.damaged && !this.locked) {
        entryButton('恢复内置数据库', () => this.confirm('repair'))
      } else if (this.ready && !this.locked) {
        entryButton('更新 GEOIP', () => this.confirm('refresh'), true)
        if (this.current.previous) {
          entryButton('恢复上一版 · ' + this.current.previous.slice(0, 8), () => this.confirm('rollback'))
        }
        if (this.current.installed()) {
          entryButton('恢复内置数据库', () => this.confirm('builtin'))
        }
      }
    }.width('100%')
  }
}
