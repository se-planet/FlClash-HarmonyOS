import { util } from '@kit.ArkTS'
import { BusinessError } from '@kit.BasicServicesKit'
import { fileIo as fs, picker } from '@kit.CoreFileKit'
import { http } from '@kit.NetworkKit'
import { Profile } from '../domain/State'
import { core } from '../platform/Core'
import { Vault } from './Vault'

const catalogLimit: number = 12 * 1024 * 1024
const yamlLimit: number = 2 * 1024 * 1024
const fileLimit: number = 3 * 1024 * 1024

class BackupReply {
  text: string = ''
}

export function checkPassphrase(phrase: string, confirmation?: string): void {
  if (!phrase.trim()) throw new Error('passphrase')
  const size = new util.TextEncoder().encodeInto(phrase).byteLength
  if (size < 8 || size > 128) throw new Error('passphrase')
  if (confirmation !== undefined && confirmation !== phrase) throw new Error('mismatch')
}

export class WebDavTarget {
  readonly address: string
  readonly host: string
  readonly username: string
  readonly password: string

  constructor(input: string, username: string, password: string) {
    // A complete file URL only. Never infer a server from a subscription or follow a login URL.
    const value = input.trim()
    if (value.length > 2048 || /[\u0000-\u001f\u007f]/.test(input)) throw new Error('address')
    const match = /^https:\/\/([a-z0-9.-]+)(:\d{1,5})?\/([^?#]+)$/i.exec(value)
    if (!match || match[1].length > 253 || match[1].split('.').some((label: string) =>
      !label || label.length > 63 || label.startsWith('-') || label.endsWith('-'))) throw new Error('address')
    const port = match[2] || ''
    if (port && (Number(port.slice(1)) < 1 || Number(port.slice(1)) > 65535)) throw new Error('address')
    this.host = match[1].toLowerCase() + port
    try {
      const segments = match[3].split('/').map((part: string) => {
        const decoded = decodeURIComponent(part)
        if (!decoded || decoded === '.' || decoded === '..' || /[\u0000-\u001f\u007f/\\]/.test(decoded)) {
          throw new Error('address')
        }
        return encodeURIComponent(decoded)
      })
      this.address = 'https://' + this.host + '/' + segments.join('/')
    } catch {
      throw new Error('address')
    }
    if (!username.trim() || !password || username.includes(':') || /[\u0000-\u001f\u007f]/.test(username + password)) {
      throw new Error('credentials')
    }
    this.username = username
    this.password = password
  }
}

function bounded(text: string, limit: number): string {
  if (!text || text.length > limit || new util.TextEncoder().encodeInto(text).byteLength > limit) {
    throw new Error('size')
  }
  return text
}

function decodeFile(buf: ArrayBuffer, limit: number = fileLimit): string {
  if (!buf.byteLength || buf.byteLength > limit) throw new Error('size')
  try {
    return util.TextDecoder.create('utf-8', { fatal: true }).decodeToString(new Uint8Array(buf))
  } catch {
    throw new Error('backup')
  }
}

function checkStatus(method: http.RequestMethod, status: number): void {
  if (status >= 300 && status < 400) throw new Error('redirect')
  if (status === 401 || status === 403) throw new Error('denied')
  if (status === 412 || (method === http.RequestMethod.HEAD && status >= 200 && status < 300)) throw new Error('exists')
  if (status === 413) throw new Error('size')
  if (method === http.RequestMethod.HEAD && status === 404) return
  if (method === http.RequestMethod.GET && status === 200) return
  if (method === http.RequestMethod.PUT && (status === 201 || status === 200 || status === 204)) return
  if (status === 404 || status === 409) throw new Error('missing')
  throw new Error('dav')
}

const demoMarker: string = '# FlClash offline example v1\n'

// System exceptions can include a document URI. Expose the stage only.
async function fileStep<T>(stage: string, run: () => Promise<T>): Promise<T> {
  try { return await run() } catch { throw new Error(stage) }
}

export class BackupJob {
  offline: boolean = false
  private stopped: boolean = false
  private client?: http.HttpRequest

  cancel(): void {
    this.stopped = true
    const current = this.client
    this.client = undefined
    current?.destroy()
  }

  private check(): void {
    if (this.stopped) throw new Error('cancel')
  }

  async seal(vault: Vault, profile: Profile, passphrase: string): Promise<string> {
    this.check()
    checkPassphrase(passphrase)
    if (!profile.id || !profile.info.revision) throw new Error('profile')
    // Payload.url, the profile metadata and device-specific routing never enter the archive.
    const yaml = (await vault.payload(profile)).text
    const text = bounded(profile.source === '示例' ? demoMarker + yaml : yaml, yamlLimit)
    this.check()
    const reply = await core<BackupReply>({ op: 'backup.seal', text: text, passphrase: passphrase })
    this.check()
    return bounded(reply.text, fileLimit)
  }

  async open(ciphertext: string, passphrase: string): Promise<string> {
    this.check()
    checkPassphrase(passphrase)
    const reply = await core<BackupReply>({ op: 'backup.open', text: bounded(ciphertext, fileLimit), passphrase: passphrase })
    this.check()
    const yaml = bounded(reply.text, yamlLimit)
    this.offline = yaml.startsWith(demoMarker)
    return this.offline ? yaml.slice(demoMarker.length) : yaml
  }

  async transfer(text: string, phrase: string, opening: boolean): Promise<string> {
    this.check()
    checkPassphrase(phrase)
    const plain = 8 * 1024 * 1024
    const reply = await core<BackupReply>({ op: opening ? 'backup.open' : 'backup.seal', mode: 'catalog',
      text: bounded(text, opening ? catalogLimit : plain), passphrase: phrase })
    this.check()
    return bounded(reply.text, opening ? plain : catalogLimit)
  }

  async saveFile(dialog: picker.DocumentViewPicker, ciphertext: string, catalog: boolean = false): Promise<void> {
    this.check()
    const bytes = new util.TextEncoder().encodeInto(bounded(ciphertext, catalog ? catalogLimit : fileLimit))
    const options = new picker.DocumentSaveOptions()
    options.newFileNames = ['FlClash-' + Date.now() + (catalog ? '.fclib' : '.fcb')]
    const files = await fileStep('picker', () => dialog.save(options))
    this.check()
    if (!files.length) throw new Error('cancel')
    const file = await fileStep('fileOpen', () => fs.open(files[0], fs.OpenMode.WRITE_ONLY))
    let committed = false
    try {
      const stat = await fileStep('fileStat', () => fs.stat(file.fd))
      this.check()
      if (!stat.isFile() || stat.size !== 0) throw new Error('localExists')
      if (await fileStep('write', () => fs.write(file.fd, bytes.buffer)) !== bytes.byteLength) throw new Error('write')
      // A picker URI is owned by its provider. After a write starts, never
      // truncate or unlink it on cancellation. Finish syncing accepted bytes
      // and distinguish a confirmed export from an uncertain result.
      await fileStep('write', () => fs.fsync(file.fd))
      const finalStat = await fileStep('write', () => fs.stat(file.fd))
      if (!finalStat.isFile() || finalStat.size !== bytes.byteLength) throw new Error('write')
      committed = true
    } finally {
      await fileStep(committed ? 'fileCloseAfterWrite' : 'fileClose', () => fs.close(file))
    }
    if (this.stopped) throw new Error('cancelAfterWrite')
  }

  async readFile(dialog: picker.DocumentViewPicker, catalog: boolean = false): Promise<string> {
    const limit = catalog ? catalogLimit : fileLimit
    this.check()
    const options = new picker.DocumentSelectOptions()
    options.maxSelectNumber = 1
    options.fileSuffixFilters = [catalog ? 'FlClash 整库备份|.fclib' : 'FlClash 加密备份|.fcb']
    const files = await fileStep('picker', () => dialog.select(options))
    this.check()
    if (!files.length) throw new Error('cancel')
    const file = await fileStep('fileOpen', () => fs.open(files[0], fs.OpenMode.READ_ONLY))
    let result = ''
    try {
      const stat = await fileStep('fileStat', () => fs.stat(file.fd))
      if (!stat.isFile() || stat.size <= 0 || stat.size > limit) throw new Error('size')
      this.check()
      const buf = new ArrayBuffer(stat.size)
      if (await fileStep('fileRead', () => fs.read(file.fd, buf)) !== stat.size) throw new Error('fileRead')
      this.check()
      const finalStat = await fileStep('fileRead', () => fs.stat(file.fd))
      if (!finalStat.isFile() || finalStat.size !== stat.size || finalStat.ino !== stat.ino ||
        finalStat.mtime !== stat.mtime || finalStat.mtimeNs !== stat.mtimeNs) throw new Error('fileRead')
      this.check()
      result = decodeFile(buf, limit)
    } finally {
      await fileStep('fileClose', () => fs.close(file))
    }
    this.check()
    return result
  }

  async upload(target: WebDavTarget, ciphertext: string): Promise<void> {
    bounded(ciphertext, fileLimit)
    // Preflight for servers that ignore preconditions; the PUT still guards against a concurrent create.
    await this.request(target, http.RequestMethod.HEAD)
    await this.request(target, http.RequestMethod.PUT, ciphertext)
  }

  download(target: WebDavTarget): Promise<string> {
    return this.request(target, http.RequestMethod.GET)
  }

  async uploadCatalog(target: WebDavTarget, plain: string, phrase: string): Promise<void> {
    const ciphertext = await this.transfer(plain, phrase, false)
    await this.request(target, http.RequestMethod.HEAD)
    await this.request(target, http.RequestMethod.PUT, ciphertext)
    try {
      const stored = await this.downloadCatalog(target)
      if (stored !== ciphertext) throw new Error('unverified')
    } catch { throw new Error('unverified') }
  }

  downloadCatalog(target: WebDavTarget): Promise<string> {
    return this.request(target, http.RequestMethod.GET, undefined, catalogLimit)
  }

  private async request(target: WebDavTarget, method: http.RequestMethod, body?: string,
    limit: number = fileLimit): Promise<string> {
    this.check()
    const headers: Record<string, string> = { 'Cache-Control': 'no-store', 'Accept-Encoding': 'identity' }
    const options: http.HttpRequestOptions = {
      method: method, header: headers, remoteValidation: 'system', enablePartialChain: false,
      maxRedirects: 0, usingCache: false, connectTimeout: 8000, readTimeout: 20000,
      expectDataType: http.HttpDataType.ARRAY_BUFFER, maxLimit: method === http.RequestMethod.GET ? limit : 16384,
      serverAuthentication: { authenticationType: 'basic', credential: { username: target.username, password: target.password } }
    }
    if (body !== undefined) {
      headers['Content-Type'] = 'application/octet-stream'
      headers['If-None-Match'] = '*'
      options.body = body
    }
    const client = http.createHttp()
    this.client = client
    try {
      client.enableAutoCookie(false)
      let response: http.HttpResponse
      try {
        response = await client.request(target.address, options)
      } catch (error) {
        const code = (error as BusinessError).code
        if (code === 2300047) throw new Error('redirect')
        if (code === 2300063) throw new Error('size')
        throw new Error('network')
      }
      this.check()
      checkStatus(method, response.responseCode)
      if (method !== http.RequestMethod.GET) return ''
      if (!(response.result instanceof ArrayBuffer)) throw new Error('backup')
      return decodeFile(response.result as ArrayBuffer, limit)
    } finally {
      if (this.client === client) {
        this.client = undefined
        client.destroy()
      }
    }
  }
}
