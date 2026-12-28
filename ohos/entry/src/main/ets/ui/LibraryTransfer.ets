import { FeedbackCard } from './Feedback'
import { picker } from '@kit.CoreFileKit'
import { AppDialog } from './AppDialog'
import { BackupJob, WebDavTarget, checkPassphrase } from '../storage/BackupStore'

@Component
export struct LibraryTransfer {
  @Prop privacy: boolean = false
  @State private remote: boolean = false
  @State private address: string = ''
  @State private account: string = ''
  @State private credential: string = ''
  private generation: number = 0
  @Prop recovery: boolean = false
  exportData: () => Promise<string> = async () => ''
  preview: (data: string, active: () => boolean) => Promise<void> = async () => {}
  @State private phrase: string = ''
  @State private repeated: string = ''
  @State private status: string = ''
  @State private statusKind: string = 'info'
  @State private importing: boolean = true
  @State private busy: boolean = false
  private task?: BackupJob

  aboutToDisappear(): void {
    this.generation++
    this.address = ''
    this.account = ''
    this.credential = ''
    this.task?.cancel()
    this.task = undefined
    this.phrase = ''
    this.repeated = ''
  }

  private clearInputError(): void {
    if (this.statusKind === 'error') this.status = ''
  }

  private switchMode(importing: boolean, remote: boolean): void {
    if (this.busy) return
    this.generation++
    this.task = undefined
    this.importing = importing
    this.remote = remote
    this.status = ''
    this.credential = ''
    this.phrase = ''
    this.repeated = ''
    if (!remote) { this.account = ''; this.address = '' }
  }

  private cancel(): void {
    const writing = !this.importing
    this.generation++
    this.task?.cancel()
    this.task = undefined
    this.busy = false
    this.statusKind = writing ? 'warning' : 'info'
    this.status = writing ? '已停止上传。请检查远端是否已生成文件。' : '已取消，未更改配置。'
  }

  private run(): void {
    if (this.busy) return
    const importing = this.importing
    const pass = this.phrase
    try { checkPassphrase(pass, importing ? undefined : this.repeated) } catch (e) {
      this.statusKind = 'error'
      this.status = (e as Error).message === 'mismatch' ? '两次输入的加密短语不一致。' :
        '短语需为 8 至 128 个 UTF-8 字节。'
      return
    }
    if (!this.remote) { this.execute(); return }
    let target: WebDavTarget
    try {
      if (pass === this.credential) throw new Error('same')
      target = new WebDavTarget(this.address, this.account, this.credential)
      if (!target.address.toLowerCase().endsWith('.fclib')) throw new Error('address')
    } catch (err) {
      const code = (err as Error).message
      this.statusKind = 'error'
      this.status = code === 'same' ? '整库短语不能与应用密码相同。' : code === 'credentials' ?
        '请检查账号和应用密码。' : '请填写含 .fclib 文件名的 HTTPS 地址。'
      return
    }
    const token = ++this.generation
    const host = this.privacy ? '指定服务器' : target.host
    AppDialog.show(this.getUIContext(), {
      title: importing ? '下载整库？' : '上传整库？',
      message: importing ? '从 ' + host + ' 下载，核验后先预览。确认恢复前不会更改配置。' :
        '加密后上传至 ' + host + '。含订阅地址和节点凭据，已有同名文件时停止上传。',
      primaryButton: { value: '取消', action: () => { this.generation++ } },
      secondaryButton: { value: importing ? '下载' : '上传', action: () => {
        if (this.generation !== token || this.busy || this.phrase !== pass || this.importing !== importing) return
        this.generation++
        this.execute(target)
      } }
    })
  }

  private async execute(target?: WebDavTarget): Promise<void> {
    const importing = this.importing
    const pass = this.phrase
    this.credential = ''
    this.busy = true
    this.statusKind = 'progress'
    this.phrase = ''
    this.repeated = ''
    const job = new BackupJob()
    this.task = job
    const live = (): boolean => this.task === job
    this.status = importing ? target ? '正在下载整库…' : '请选择 .fclib 文件' : '正在核验并加密…'
    try {
      const dialog = new picker.DocumentViewPicker(this.getUIContext().getHostContext()!)
      if (importing) {
        const file = target ? await job.downloadCatalog(target) : await job.readFile(dialog, true)
        if (!live()) return
        this.status = '正在核验备份…'
        const plain = await job.transfer(file, pass, true)
        if (live()) await this.preview(plain, live)
        if (live()) this.status = ''
      } else {
        const text = await this.exportData()
        if (!live()) return
        if (target) {
          this.status = '正在加密、上传并回读核对…'
          await job.uploadCatalog(target, text, pass)
        } else {
          const file = await job.transfer(text, pass, false)
          await job.saveFile(dialog, file, true)
        }
        if (live()) {
          this.statusKind = 'success'
          this.status = target ? '整库已上传并核对。请保管好短语。' : '整库已导出。请分开保管文件和短语。'
        }
      }
    } catch (e) {
      if (!live()) return
      const reason = (e as Error).message
      this.statusKind = reason === 'cancel' ? 'info' :
        reason === 'cancelAfterWrite' || reason === 'fileCloseAfterWrite' ? 'warning' : 'error'
      if (reason === 'cancel') this.status = '已取消'
      else if (reason === 'exists') this.status = '同名文件已存在。请换个文件名，原文件未覆盖。'
      else if (reason === 'denied') this.status = '访问被拒绝。请检查账号、应用密码和目录权限。'
      else if (reason === 'missing') this.status = '未找到文件或目录，请核对路径。'
      else if (reason === 'redirect') this.status = '服务器要求跳转。请使用最终的 HTTPS 文件地址。'
      else if (reason === 'unverified') {
        this.statusKind = 'warning'
        this.status = '已上传，但回读核对失败。请勿使用这份备份，换个文件名重试。'
      }
      else if (reason === 'network' || reason === 'dav') this.status = importing ?
        '下载失败，原库未更改。请检查网络和服务器。' : '上传结果未确认，请先检查远端文件。'
      else if (reason === 'size') this.status = '文件大小不符合要求。整库加密前最多 8 MiB。'
      else if (reason === 'expired') this.status = '配置或会话已变化，请断开连接后重试。'
      else if (reason === 'catalogTrust' || reason === 'historyTrust') {
        const source = reason === 'historyTrust' ? '历史版本' : '当前配置'
        this.status = source + '中有节点跳过证书校验。' + (importing ?
          '未导入，原库未更改。请使用开启校验的备份。' : '无法跨设备导出。可用下方的「管理本机备份」。')
      }
      else if (reason === 'revision') this.status = '备份中的配置与当前版本不兼容。请选择其他备份。'
      else if (['picker', 'fileOpen', 'fileStat', 'fileRead', 'fileClose'].includes(reason)) {
        this.status = importing ? '文件无法读取，请下载到本机后重选。' : '保存位置不可用，请重选。'
      }
      else if (reason === 'write') this.status = '写入未确认。请先检查目标文件，再另选空文件重试。'
      else if (reason === 'localExists') this.status = '请选择新文件，未覆盖已有备份。'
      else if (reason === 'cancelAfterWrite' || reason === 'fileCloseAfterWrite') this.status = '文件已写入，请核对保存结果。'
      else this.status = importing ? '无法核验备份。请核对短语，或换一份备份重试。' : '导出失败。请检查配置后重试。'
    } finally {
      if (live()) this.busy = false
    }
  }

  @Builder
  private input(label: string, value: () => string, secret: boolean, update: (v: string) => void) {
    TextInput({ placeholder: label, text: value() }).type(secret || this.privacy ? InputType.Password : InputType.Normal)
      .enableAutoFill(false).copyOption(CopyOptions.None).showPasswordIcon(false).accessibilityText(label)
      .enabled(!this.busy).onChange((v: string) => { update(v); this.clearInputError() })
  }

  @Builder
  private option(label: string, transfer: boolean, value: boolean) {
    Button(label).layoutWeight(1).height(42).fontSize(15)
      .fontColor((transfer ? this.remote : this.importing) === value ? Color.White : $r('app.color.ink'))
      .backgroundColor((transfer ? this.remote : this.importing) === value ? $r('app.color.primary') : $r('app.color.tint'))
      .enabled(!this.busy)
      .accessibilityText(label + ((transfer ? this.remote : this.importing) === value ? '，已选' : ''))
      .onClick(() => {
        if ((transfer ? this.remote : this.importing) !== value) {
          this.switchMode(transfer ? this.importing : value, transfer ? value : this.remote)
        }
      })
  }

  build() {
    Column({ space: 10 }) {
      if (!this.recovery) {
        Row({ space: 8 }) {
          this.option('导入整库', false, true)
          this.option('导出整库', false, false)
        }.width('100%')
      }
      Row({ space: 8 }) {
        this.option('本地文件', true, false)
        this.option('WebDAV', true, true)
      }.width('100%')
      if (this.remote) {
        this.input('https://服务器/目录/整库.fclib', () => this.address, false, (s: string) => { this.address = s })
        this.input('WebDAV 账号', () => this.account, false, (s: string) => { this.account = s })
        this.input('WebDAV 应用密码', () => this.credential, true, (s: string) => { this.credential = s })
      }
      Text(this.importing ? this.remote ? '下载后先预览。账号和密码不会保存。' : '选择 .fclib 文件后预览。' :
        '备份含订阅地址和节点凭据。忘记短语将无法恢复。')
        .fontSize(14).fontColor($r('app.color.muted'))
      TextInput({ placeholder: '整库加密短语', text: this.phrase }).type(InputType.Password)
        .enableAutoFill(false).copyOption(CopyOptions.None).showPasswordIcon(false)
        .enabled(!this.busy).onChange((v: string) => { this.phrase = v; this.clearInputError() })
      if (!this.importing) {
        TextInput({ placeholder: '再次输入整库短语', text: this.repeated }).type(InputType.Password)
          .enableAutoFill(false).copyOption(CopyOptions.None).showPasswordIcon(false)
          .enabled(!this.busy).onChange((v: string) => { this.repeated = v; this.clearInputError() })
      }
      if (this.remote && this.busy) {
        Button('取消传输').width('100%').onClick(() => this.cancel())
      } else {
        Button(this.remote ? this.importing ? '下载并预览' : '上传整库' : this.importing ? '选择文件' : '导出文件')
          .width('100%').enabled(!this.busy).onClick(() => { this.run() })
      }
      if (this.status) { FeedbackCard({ kind: this.statusKind, message: this.status }) }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
