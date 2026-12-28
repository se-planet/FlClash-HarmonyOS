import { BusinessError } from '@kit.BasicServicesKit'
import { common } from '@kit.AbilityKit'
import { scanBarcode, scanCore } from '@kit.ScanKit'
import { ImportSource, recognizeImport } from '../../platform/Import'

export async function scanSubscription(context: common.UIAbilityContext): Promise<string> {
  if (!canIUse('SystemCapability.Multimedia.Scan.ScanBarcode')) throw new Error('scan')
  let url = ''
  try {
    const result = await scanBarcode.startScanForResult(context, {
      scanTypes: [scanCore.ScanType.QR_CODE], enableAlbum: true
    })
    url = result.originalValue.trim()
  } catch (e) {
    if ((e as BusinessError).code === 1000500002) return ''
    throw new Error('scan')
  }
  // QR payloads are classified by the unified importer. They may be a
  // subscription URL, a Clash install-config link, or a node share link.
  if (!url) throw new Error('unrecognized')
  return url
}

function validImportEntry(value: string): boolean {
  const text = value.trim()
  if (!text) return false
  const candidate = recognizeImport(text, new ImportSource('text', text))
  return !candidate.batchText && (!!candidate.subscriptionUrl || candidate.nodeLinks.length > 0)
}

// Keep credentials out of the visible progress, diagnostics and library. A processed
// address is removed even when the user skipped it after a failed download.
export class ProfileBatch {
  private remaining: string[] = []
  private duplicates: Set<string> = new Set<string>()
  total: number = 0
  processed: number = 0
  saved: number = 0
  repeated: number = 0
  invalid: number = 0
  running: boolean = false

  add(text: string): string {
    if (this.running) return '请先结束本次导入。'
    if (text.length > 205000) return '内容过长，请分批粘贴链接。'
    const incoming = text.split(/\r\n?|\n/).map((value: string) => value.trim()).filter((value: string) => !!value)
    if (!incoming.length) return '请输入订阅地址、安装链接或节点分享链接。'
    const entries = this.remaining.join('\n').split('\n').filter((value: string) => !!value)
    for (const raw of incoming) {
      if (raw.length > 4096) return '单条链接不能超过 4096 个字符。'
      const c = recognizeImport(raw)
      if (c.batchText) entries.push(...c.batchText.split('\n'))
      else if (c.nodeLinks.length) entries.push(...c.nodeLinks)
      else entries.push(c.subscriptionUrl || raw)
    }
    if (entries.length > 50) return '每次最多导入 50 条链接，请分批粘贴。'
    const unique = new Set<string>(entries)
    this.repeated += entries.length - unique.size
    const queue: string[] = []
    const nodes: string[] = []
    let slot = -1
    for (const entry of Array.from(unique)) {
      if (recognizeImport(entry).nodeLinks.length) {
        if (slot < 0) slot = queue.length
        nodes.push(entry)
      } else queue.push(entry)
    }
    if (slot >= 0) queue.splice(slot, 0, nodes.join('\n'))
    this.remaining = queue
    this.invalid = this.remaining.filter((url: string) => !validImportEntry(url)).length
    this.total = this.remaining.length
    return ''
  }

  current(): string { return this.remaining[0] || '' }

  contains(url: string): boolean { return this.remaining.includes(url) }

  markExisting(url: string): void {
    if (this.contains(url)) this.duplicates.add(url)
  }

  problem(): string {
    if (!validImportEntry(this.current())) return '链接格式不受支持，请检查订阅、安装链接或节点分享链接。'
    if (this.duplicates.has(this.current())) return '已添加此订阅，请在原配置上长按并选择“同步”。'
    return ''
  }

  correct(value: string): string {
    if (!this.running || !this.remaining.length) return '已结束导入。'
    const url = recognizeImport(value).subscriptionUrl || value.trim()
    if (!validImportEntry(value)) return '链接格式不受支持，请检查订阅、安装链接或节点分享链接。'
    if (this.remaining.indexOf(url) > 0) return '此链接已在后面的待处理条目中。'
    this.duplicates.delete(this.current())
    this.remaining[0] = url
    return ''
  }

  advance(saved: boolean): void {
    if (!this.running || !this.remaining.length) return
    this.duplicates.delete(this.current())
    this.remaining.shift()
    this.processed++
    if (saved) this.saved++
  }

  summary(): string {
    return '已保存 ' + this.saved + ' 份，跳过 ' + (this.processed - this.saved) + ' 份'
  }
}
