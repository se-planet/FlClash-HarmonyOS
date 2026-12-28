import { FeedbackCard } from '../../ui/Feedback'
import { picker } from '@kit.CoreFileKit'
import { BackupJob, checkPassphrase, WebDavTarget } from '../../storage/BackupStore'
import { Profile } from '../../domain/State'
import { Vault } from '../../storage/Vault'
import { AppDialog } from '../../ui/AppDialog'

const card: Resource = $r('app.color.card')
const ink: Resource = $r('app.color.ink')
const muted: Resource = $r('app.color.muted')
const accent: Resource = $r('app.color.accent')
const tint: Resource = $r('app.color.tint')
const failures: Record<string, string> = {
  'profile': '当前配置已变化，请重新确认。',
  'passphrase': '请填写 8 至 128 个 UTF-8 字节的短语，不能只填空格。',
  'mismatch': '两次输入的加密短语不一致。',
  'same': '请为备份设置独立短语，不能与 WebDAV 密码相同。',
  'backup': '无法解密。请核对短语，或换一份备份重试。',
  'size': '文件为空或过大。原始 YAML 最多 2 MiB，加密文件最多 3 MiB。',
  'rng': '无法生成加密所需的随机数，未导出文件。',
  'address': '请填写 HTTPS 文件地址，包含文件名，不带账号、查询参数或片段。',
  'credentials': '请填写 WebDAV 账号和应用密码。账号不能包含冒号。',
  'redirect': '已阻止跳转。请填写最终的 HTTPS 文件地址。',
  'denied': '服务器拒绝了请求，请核对账号、应用密码和目录权限。',
  'network': '连接未完成，请核对网络和服务器证书。上传中断时请先检查远端文件。',
  'exists': '远端已有同名文件。请更换文件名后再上传。',
  'localExists': '请选择新的空文件，以免覆盖已有备份。',
  'missing': '未找到文件或上级目录，请核对地址。',
  'dav': '服务器未确认操作，请检查文件状态及 WebDAV 的 HEAD、PUT 和 GET 支持。',
  'picker': '无法打开系统文件选择器，请重新选择文件。',
  'fileOpen': '无法打开所选文件，请检查文件是否可用并重新选择。',
  'fileStat': '未能读取文件信息，请选择保存在本机的备份。',
  'fileRead': '未能完整读取备份文件，请确认文件已下载到本机。',
  'fileClose': '系统未能关闭文件，请重新选择。',
  'decrypt': '解密未完成，请重新选择加密备份并检查短语。',
  'encrypt': '本机加密未完成，请重新打开配置后重试。',
  'prepare': '已解密，但无法准备配置副本。请重新进入恢复页面。',
  'preview': '已解密，但无法打开配置预览。请重新进入恢复页面。',
  'write': '无法确认备份是否完整。请先检查目标文件，再另选空文件导出。',
  'cancelAfterWrite': '取消时加密备份已写入并同步，文件已保留。',
  'fileCloseAfterWrite': '加密备份已写入并同步，但系统未能关闭文件，请检查目标文件。',
  'key': '请解锁设备后重试。',
  'cancel': '已取消'
}

@Component
export struct BackupCenter {
  @Prop profile: Profile
  @Prop privacy: boolean
  vault: Vault = new Vault()
  preview: (yaml: string, title: string, source: Profile) => void = () => {}
  @State private restoring: boolean = false
  @State private remote: boolean = false
  @State private address: string = ''
  @State private username: string = ''
  @State private password: string = ''
  @State private phrase: string = ''
  @State private repeat: string = ''
  @State private busy: boolean = false
  @State private status: string = ''
  @State private failed: boolean = false
  private alive: boolean = true
  private job?: BackupJob

  aboutToAppear(): void {
    this.restoring = !this.profile.id
  }

  aboutToDisappear(): void {
    this.alive = false
    this.job?.cancel()
    this.job = undefined
    this.clear()
  }

  private clear(): void {
    this.address = ''
    this.username = ''
    this.password = ''
    this.phrase = ''
    this.repeat = ''
  }

  private fail(reason: string, fallback: string = ''): void {
    this.failed = reason !== 'cancel' && reason !== 'cancelAfterWrite'
    this.status = Object.keys(failures).includes(reason) ? failures[reason] :
      Object.keys(failures).includes(fallback) ? failures[fallback] : '操作未完成，请检查输入后重试。'
  }

  private selected(mode: boolean, value: boolean): boolean {
    return (mode ? this.restoring : this.remote) === value
  }

  private choose(mode: boolean, value: boolean): void {
    if (this.busy || this.selected(mode, value)) return
    if (mode) this.restoring = value
    else this.remote = value
    this.clear()
    this.status = ''
    this.failed = false
  }

  private start(): void {
    if (this.busy || !this.alive) return
    this.status = ''
    this.failed = false
    try {
      checkPassphrase(this.phrase, this.restoring ? undefined : this.repeat)
      if (this.remote && this.password === this.phrase) throw new Error('same')
      const target = this.remote ? new WebDavTarget(this.address, this.username, this.password) : undefined
      const profile = this.profile
      if (!target) {
        this.execute(profile)
        return
      }
      const host = !this.privacy ? target.host : '指定的 WebDAV 服务器'
      AppDialog.show(this.getUIContext(), {
        title: this.restoring ? '下载备份？' : '上传备份？',
        message: this.restoring ? '从 ' + host + ' 下载，解密后先预览。' :
          '加密文件将上传到 ' + host + '。若已有同名文件，将取消上传。',
        primaryButton: { value: '取消', action: () => {} },
        secondaryButton: { value: this.restoring ? '下载' : '上传',
          action: () => this.execute(profile, target) }
      })
    } catch (error) {
      this.fail((error as Error).message)
    }
  }

  private async execute(profile: Profile, target?: WebDavTarget): Promise<void> {
    if (!this.alive || this.busy) return
    if (!this.restoring && (profile.id !== this.profile.id || profile.info.revision !== this.profile.info.revision)) {
      this.fail('profile')
      return
    }
    const job = new BackupJob()
    const passphrase = this.phrase
    const restoring = this.restoring
    let stage = restoring ? (target ? 'network' : 'picker') : 'encrypt'
    this.job = job
    this.busy = true
    this.status = restoring ? '正在读取加密文件…' : '正在加密配置…'
    try {
      if (restoring) {
        const file = target ? await job.download(target) :
          await job.readFile(new picker.DocumentViewPicker(this.getUIContext().getHostContext()!))
        if (!this.alive || this.job !== job) return
        stage = 'decrypt'
        this.status = '正在解密备份…'
        const yaml = await job.open(file, passphrase)
        if (this.alive && this.job === job) {
          stage = 'prepare'
          const source = new Profile()
          if (job.offline) source.source = '示例'
          stage = 'preview'
          this.preview(yaml, job.offline ? '恢复的离线示例' : '恢复的配置', source)
          if (!this.alive || this.job !== job) return
          this.clear()
          this.status = ''
        }
      } else {
        const file = await job.seal(this.vault, profile, passphrase)
        if (!this.alive || this.job !== job) return
        stage = target ? 'network' : 'picker'
        this.status = target ? '正在检查远端文件并上传…' : '请选择保存位置'
        if (target) await job.upload(target, file)
        else await job.saveFile(new picker.DocumentViewPicker(this.getUIContext().getHostContext()!), file)
        if (this.alive && this.job === job) {
          this.clear()
          this.status = target ? '已上传加密备份。请妥善保管文件地址和短语。' : '已导出加密备份。请妥善保管文件和短语。'
        }
      }
    } catch (error) {
      if (this.alive && this.job === job) this.fail((error as Error)?.message || '', stage)
    } finally {
      if (this.alive && this.job === job) {
        this.job = undefined
        this.busy = false
      }
    }
  }

  @Builder
  private option(title: string, mode: boolean, value: boolean) {
    Button(title).fontSize(15).fontColor(this.selected(mode, value) ? accent : muted).fontWeight(FontWeight.Medium)
      .backgroundColor(this.selected(mode, value) ? tint : Color.Transparent).height(44).layoutWeight(1).enabled(!this.busy)
      .accessibilityText(title + (this.selected(mode, value) ? '，已选' : ''))
      .onClick(() => this.choose(mode, value))
  }

  @Builder
  private field(label: () => string, value: () => string, secret: boolean, change: (text: string) => void) {
    TextInput({ placeholder: label(), text: value() }).type(secret || this.privacy ? InputType.Password : InputType.Normal)
      .showPasswordIcon(secret && !this.privacy).enableAutoFill(false).copyOption(CopyOptions.None)
      .fontColor(ink).height(50).backgroundColor($r('app.color.surface')).accessibilityText(label())
      .enabled(!this.busy).onChange((text: string) => {
        change(text)
        if (this.failed) { this.failed = false; this.status = '' }
      })
  }

  build() {
    Column({ space: 12 }) {
      Row() {
        this.option('备份', true, false)
        this.option('恢复', true, true)
      }.width('100%').padding(4).backgroundColor(card).borderRadius(26)
      Column({ space: 9 }) {
        Text(this.restoring ? '恢复为独立配置' : !this.profile.id ? '暂无可备份的配置' :
          this.privacy ? '当前配置 · 名称已隐藏' : this.profile.name).fontSize(18).fontWeight(FontWeight.Bold)
          .fontColor(ink).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.restoring ? '选择 .fcb 文件，解密后另存为新配置。' :
          '文件只含加密 YAML，可能有节点凭据。订阅地址和本地分流设置不随文件导出。')
          .fontSize(14).fontColor(muted)
      }.alignItems(HorizontalAlign.Start).padding(17).width('100%').backgroundColor(card).borderRadius(22)
      Row() {
        this.option('本地文件', false, false)
        this.option('WebDAV', false, true)
      }.width('100%').padding(4).backgroundColor(card).borderRadius(26)
      if (this.remote) {
        Column({ space: 10 }) {
          Text('WebDAV 文件地址').fontSize(16).fontWeight(FontWeight.Medium).fontColor(ink)
          this.field(() => 'https://服务器/目录/配置.fcb', () => this.address, false, (s: string) => { this.address = s })
          this.field(() => '账号', () => this.username, false, (s: string) => { this.username = s })
          this.field(() => 'WebDAV 应用密码', () => this.password, true, (s: string) => { this.password = s })
          Text('请填写包含文件名的 HTTPS 地址。账号与密码仅本次使用。')
            .fontSize(14).fontColor(muted)
        }.alignItems(HorizontalAlign.Start).width('100%').padding(16).backgroundColor(card).borderRadius(22)
      }
      Column({ space: 10 }) {
        Text('加密短语').fontSize(16).fontWeight(FontWeight.Medium).fontColor(ink)
        this.field(() => this.restoring ? '输入备份时使用的短语' : '设置独立的加密短语', () => this.phrase, true,
          (s: string) => { this.phrase = s })
        if (!this.restoring) {
          this.field(() => '再次输入加密短语', () => this.repeat, true, (s: string) => { this.repeat = s })
        }
        Text('短语需为 8 至 128 个 UTF-8 字节。忘记后无法恢复。')
          .fontSize(14).fontColor(muted)
      }.alignItems(HorizontalAlign.Start).width('100%').padding(16).backgroundColor(card).borderRadius(22)
      if (this.status) {
        FeedbackCard({ kind: this.failed ? 'error' : this.busy ? 'progress' : 'info', message: this.status })
      }
      Button(this.restoring ? this.remote ? '下载并预览' : '选择文件' : this.remote ? '上传备份' : '导出文件')
        .fontSize(16).fontColor(Color.White).backgroundColor($r('app.color.primary')).width('100%').height(52)
        .enabled(!this.busy && (this.restoring || !!this.profile.id)).onClick(() => this.start())
    }.width('100%')
  }
}
