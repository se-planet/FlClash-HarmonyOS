import { cryptoFramework } from '@kit.CryptoArchitectureKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import { http } from '@kit.NetworkKit'
import { util } from '@kit.ArkTS'

const release = 'https://api.github.com/repos/MetaCubeX/meta-rules-dat/releases/tags/latest'
const database = 'https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geoip.metadb'
const mirror = 'https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/release/geoip.metadb'
const limit = 16 * 1024 * 1024
const bundled = '83d74f5ddede7aa8a842e4025318f5428e06db969593a9210b92c80b17c09c1d'
const filename = 'geoip.metadb'

class GeoAsset {
  name: string = ''
  size: number = 0
  digest: string = ''
  browser_download_url: string = ''
}

class Release {
  assets: GeoAsset[] = []
}

export class GeoVersion {
  hash: string = bundled
  previous: string = ''

  installed(): boolean { return this.hash !== bundled }

  label(): string {
    return (this.installed() ? 'MetaCubeX' : '内置 DB-IP') + ' · ' + this.hash.slice(0, 8)
  }
}

function manifest(bytes: ArrayBuffer): GeoAsset {
  const data = JSON.parse(util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(bytes))) as Release
  const item = data.assets.find((a: GeoAsset) => a.name === filename)
  if (!item || item.browser_download_url !== database || !Number.isSafeInteger(item.size) ||
    item.size < 1048576 || item.size > limit || !/^sha256:[a-f0-9]{64}$/.test(item.digest)) throw new Error('manifest')
  return item
}

async function fingerprint(bytes: ArrayBuffer): Promise<string> {
  const data = new Uint8Array(bytes)
  if (data.length < 1048576 || data.length > limit) throw new Error('size')
  let tail = ''
  for (let i = data.length - 512; i < data.length; i++) tail += String.fromCharCode(data[i])
  const country = tail.includes('DBIP-Country-Lite')
  if (!tail.includes('MaxMind.com') || (!country && !tail.includes('Meta-geoip'))) throw new Error('format')
  const md = cryptoFramework.createMd('SHA256')
  await md.update({ data: data })
  const hash = (await md.digest()).data.reduce((s: string, n: number) => s + n.toString(16).padStart(2, '0'), '')
  if (country && hash !== bundled) throw new Error('format')
  return hash
}

export class GeoStore {
  private root: string
  private client?: http.HttpRequest
  private static writing: boolean = false

  constructor(cache: string) { this.root = cache + '/runtime/' }

  cancel(): void {
    this.client?.destroy()
    this.client = undefined
  }

  private async get(url: string, size: number): Promise<ArrayBuffer> {
    const client = http.createHttp()
    this.client = client
    try {
      client.enableAutoCookie(false)
      const response = await client.request(url, {
        method: http.RequestMethod.GET, usingCache: false, maxLimit: size, connectTimeout: 8000,
        readTimeout: 60000, maxRedirects: url === database ? 3 : 0, remoteValidation: 'system',
        header: { 'User-Agent': 'FlClash-OpenHarmony', 'Accept-Encoding': 'identity' },
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      })
      if (url === release && (response.responseCode === 403 || response.responseCode === 429)) {
        throw new Error('quota')
      }
      if (response.responseCode !== 200 || !(response.result instanceof ArrayBuffer)) throw new Error('download')
      return response.result as ArrayBuffer
    } catch (err) {
      if ((err as Error).message === 'quota') throw new Error('quota')
      throw new Error(url === release ? 'release' : 'download')
    } finally {
      if (this.client === client) this.cancel()
    }
  }

  // GitHub's anonymous API quota is shared by the entire network. The publisher
  // also ships a checksum file alongside the database on its release branch.
  private async latest(valid: () => boolean): Promise<GeoAsset> {
    try {
      return manifest(await this.get(release, 512 * 1024))
    } catch (err) {
      if ((err as Error).message !== 'quota' || !valid()) throw new Error((err as Error).message)
    }
    const raw = await this.get(mirror + '.sha256sum', 1024)
    const sum = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(raw))
    const match = /^([a-f0-9]{64})  geoip\.metadb\r?\n?$/.exec(sum)
    if (!match) throw new Error('manifest')
    const item = new GeoAsset()
    item.digest = 'sha256:' + match[1]
    item.browser_download_url = mirror
    return item
  }

  private async read(name: string): Promise<ArrayBuffer> {
    const f = await fs.open(this.root + name, fs.OpenMode.READ_ONLY | fs.OpenMode.NOFOLLOW)
    try {
      const info = await fs.stat(f.fd)
      if (!info.isFile() || info.size < 1048576 || info.size > limit) throw new Error('size')
      const bytes = new ArrayBuffer(info.size)
      if (await fs.read(f.fd, bytes) !== info.size) throw new Error('read')
      return bytes
    } finally { await fs.close(f) }
  }

  async inspect(): Promise<GeoVersion> {
    const result = new GeoVersion()
    if (!await fs.access(this.root + filename)) return result
    result.hash = await fingerprint(await this.read(filename))
    const prefix = 'geo-prev-' + result.hash + '-'
    for (const name of await fs.listFile(this.root)) {
      if (name.startsWith(prefix) && /^[a-f0-9]{64}$/.test(name.slice(prefix.length))) {
        result.previous = name.slice(prefix.length)
      }
    }
    return result
  }

  private async stage(name: string, bytes: ArrayBuffer, expected: string): Promise<void> {
    const f = await fs.open(this.root + name, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY |
      fs.OpenMode.TRUNC | fs.OpenMode.NOFOLLOW)
    try {
      if (await fs.write(f.fd, bytes) !== bytes.byteLength) throw new Error('write')
      await fs.fsync(f.fd)
    } finally { await fs.close(f) }
    if (await fingerprint(await this.read(name)) !== expected) throw new Error('verify')
  }

  async repair(valid: () => boolean): Promise<GeoVersion> {
    if (GeoStore.writing || !valid()) throw new Error('expired')
    GeoStore.writing = true
    try {
      // Never remove a healthy replacement or treat an I/O failure as a corrupt database.
      try { await this.inspect(); throw new Error('expired') } catch (err) {
        if (!['format', 'size'].includes((err as Error).message) || !valid()) throw new Error('expired')
      }
      await fs.unlink(this.root + filename)
      return new GeoVersion()
    } finally { GeoStore.writing = false }
  }

  async refresh(before: GeoVersion, action: string, valid: () => boolean): Promise<GeoVersion> {
    if (GeoStore.writing || !valid()) throw new Error('expired')
    GeoStore.writing = true
    const part = 'geo-update.part'
    let staged = ''
    try {
      if (action === 'builtin') {
        if ((await this.inspect()).hash !== before.hash || !valid()) throw new Error('expired')
        if (before.installed()) await fs.unlink(this.root + filename)
        await this.prune('')
        return new GeoVersion()
      }
      const next = new GeoVersion()
      let bytes: ArrayBuffer
      if (action === 'rollback' && before.previous) {
        next.hash = before.previous
        bytes = await this.read('geo-prev-' + before.hash + '-' + before.previous)
      } else if (action === 'refresh') {
        const item = await this.latest(valid)
        next.hash = item.digest.slice(7)
        if (!valid()) throw new Error('expired')
        if (next.hash === before.hash) {
          const current = await this.inspect()
          if (!valid() || current.hash !== before.hash) throw new Error('expired')
          return current
        }
        bytes = await this.get(item.browser_download_url, item.size || limit)
        if (item.size && bytes.byteLength !== item.size) throw new Error('size')
      } else throw new Error('expired')
      if (!valid() || await fingerprint(bytes) !== next.hash) throw new Error('verify')
      if (!await fs.access(this.root)) await fs.mkdir(this.root, true)
      await this.stage(part, bytes, next.hash)
      const prior = 'geo-prev-' + next.hash + '-' + before.hash
      if (before.installed()) {
        staged = prior
        await this.stage(prior, await this.read(filename), before.hash)
        next.previous = before.hash
      }
      if ((await this.inspect()).hash !== before.hash || !valid()) throw new Error('expired')
      await fs.rename(this.root + part, this.root + filename)
      staged = ''
      await this.prune(next.previous ? prior : '')
      return next
    } finally {
      try { if (await fs.access(this.root + part)) await fs.unlink(this.root + part) } catch {}
      try { if (staged && await fs.access(this.root + staged)) await fs.unlink(this.root + staged) } catch {}
      GeoStore.writing = false
    }
  }

  private async prune(keep: string): Promise<void> {
    try {
      for (const name of await fs.listFile(this.root)) {
        if (name !== keep && /^geo-prev-[a-f0-9]{64}-[a-f0-9]{64}$/.test(name)) await fs.unlink(this.root + name)
      }
    } catch {}
  }
}
