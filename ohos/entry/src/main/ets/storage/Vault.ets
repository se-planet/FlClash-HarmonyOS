import { KernelHealth, addEvent, checkedHealth, accountTerminal, kernelStrike } from '../domain/KernelHealth'
import { asset } from '@kit.AssetStoreKit'
import { CatalogCopy, HistoryEntry, JournalManifest, CommitJournal, incompatibleCatalog, JournalStorage, PreferenceProof, PreferenceStamp, StoreLease, validLegacy } from './CommitJournal'
import { ReleaseStore } from './ReleaseStore'
import { exchangeSummary } from './ExchangeSummary'
import { cryptoFramework } from '@kit.CryptoArchitectureKit'
import { util } from '@kit.ArkTS'
import { fileIo as fs } from '@kit.CoreFileKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { inferSubscriptionName } from '../domain/SubscriptionName'
import { validSubscriptionUrl, identifySubscription } from '../domain/Subscription'
import { core, id, profileRequest, kernelMode, activateKernel, prepareCandidate } from '../platform/Core'
import { Group, Intent, Receipt, Payload, Profile, Library, Routing, Details, resourcesReleased, phase, canApply } from '../domain/State'

function hex(data: Uint8Array): string {
  let result = ''
  data.forEach((n: number) => { result += n.toString(16).padStart(2, '0') })
  return result
}

export class Vault implements JournalStorage {
  private journal?: CommitJournal
  private locks: number = 0
  // The UI owns its own baseline. An incidental library() used by a
  // preflight must never advance the baseline behind that window's back.
  private legacyWitness?: string
  private retired: Set<string> = new Set<string>()
  private writingJournal?: StoreLease
  private writingRelease?: StoreLease
  private writingAdmission?: StoreLease
  private staged: Set<string> = new Set<string>()
  kernelWarning: boolean = false
  private kernelBoot: string = ''
  kernelHealth: KernelHealth = new KernelHealth()
  private static probeOwner: string = ''
  private static bootOwner: string = ''
  dir: string = ''
  private secret: string = ''
  private generation: number = 0
  private cache: Map<string, string[]> = new Map<string, string[]>()
  private static writers: Map<string, Promise<void>> = new Map<string, Promise<void>>()

  private async missing(path: string): Promise<boolean> {
    try { await fs.stat(path); return false } catch (e) {
      return (e as BusinessError).code === 13900002
    }
  }

  async unlock(dir: string, create: boolean, workspace: boolean = false): Promise<void> {
    if (this.locks) throw new Error('store')
    const generation = ++this.generation
    this.secret = ''
    this.cache.clear()
    this.legacyWitness = undefined
    this.retired.clear()
    this.dir = dir
    const alias = new util.TextEncoder().encodeInto('starflow.v1')
    let query: asset.AssetMap = new Map()
    query.set(asset.Tag.ALIAS, alias)
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL)
    let records: asset.AssetMap[] = []
    try {
      records = await asset.query(query)
    } catch (e) {
      if ((e as BusinessError).code !== asset.ErrorCode.NOT_FOUND) throw new Error('key')
    }
    if (generation !== this.generation) throw new Error('key')
    if (records.length) {
      this.secret = hex(records[0].get(asset.Tag.SECRET) as Uint8Array)
      let depth = 0
      let files: string[] = workspace ? await this.storeFiles() : []
      while (files.includes('recovered-workspace')) {
        if (++depth > 8) throw new Error('store')
        const target = this.dir + '/recovered-workspace'
        const folder = await fs.lstat(target)
        if (!folder.isDirectory() || generation !== this.generation) throw new Error('store')
        this.dir = target
        files = await this.storeFiles()
      }
      if (files.includes('kernelChoice')) await this.loadKernel(create)
      if (depth) {
        const view = await new CommitJournal(this, () => id()).read()
        if (view.state !== 'ready' || !view.current) throw new Error('readonly')
      }
      return
    }
    if (!create || !await this.missing(dir + '/library') || generation !== this.generation) throw new Error('key')
    let traces: string[]
    try { traces = await fs.listFile(dir) } catch { throw new Error('key') }
    if (generation !== this.generation || traces.some((name: string) =>
      /^(recovered-workspace$|item-|v[0-9]+-|command$|receipt$|monitor$|watch$|usage-ledger$|library\.)/.test(name))) throw new Error('key')
    const bytes = cryptoFramework.createRandom().generateRandomSync(32).data
    let add: asset.AssetMap = new Map()
    add.set(asset.Tag.ALIAS, alias)
    add.set(asset.Tag.SECRET, bytes)
    add.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_UNLOCKED)
    add.set(asset.Tag.SYNC_TYPE, asset.SyncType.NEVER)
    await asset.add(add)
    if (generation !== this.generation) throw new Error('key')
    this.secret = hex(bytes)
  }

  // Serialize by destination, including encryption. A failed write rejects its
  // own caller without poisoning the next job or retaining a completed queue.
  private async enqueue(path: string, job: () => Promise<void>): Promise<void> {
    const previous = Vault.writers.get(path) ?? Promise.resolve()
    const current = previous.then(job)
    const tail = current.catch(() => {})
    Vault.writers.set(path, tail)
    try { await current } finally {
      if (Vault.writers.get(path) === tail) Vault.writers.delete(path)
    }
  }

  async withStoreLock<T>(scope: string, work: (lease: StoreLease) => Promise<T>,
    reclaim: boolean = true): Promise<T> {
    if (!this.secret || !['journal', 'release', 'session', 'extension', 'watch', 'monitor', 'receipt', 'usage', 'schedule'].includes(scope)) {
      throw new Error('store')
    }
    const path = this.dir + '/v2-lock-' + scope
    const generation = this.generation
    const result: T[] = []
    await this.enqueue(path, async () => {
      if (this.generation !== generation) throw new Error('key')
      let file: fs.File
      try {
        file = await fs.open(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.NOFOLLOW)
      } catch { throw new Error('store') }
      try {
        if (this.generation !== generation) throw new Error('key')
        try { file.tryLock(true) } catch { throw new Error('store') }
        this.locks++
        try {
          const lease: StoreLease = { scope: scope }
          if (scope === 'journal' || scope === 'release') {
            // A diagnostic caller may only inspect ownership. It must not
            // reclaim a pre-existing application's interrupted publication.
            if (reclaim) await this.reclaimParts(scope)
            if (scope === 'journal') this.writingJournal = lease
            else this.writingRelease = lease
          }
          if (scope === 'extension') {
            if (reclaim) {
              const files = await this.storeFiles()
              if (incompatibleCatalog(files)) throw new Error('store')
              for (const file of files) {
                if (/^v2-admission\.[a-f0-9]{32}\.part$/.test(file)) await this.removePart(file)
              }
            }
            this.writingAdmission = lease
          }
          result.push(await work(lease))
        } finally {
          if (scope === 'journal') {
            this.writingJournal = undefined
            this.staged.clear()
          }
          if (scope === 'release') this.writingRelease = undefined
          if (scope === 'extension') this.writingAdmission = undefined
          this.locks--
          try { file.unlock() } catch { throw new Error('store') }
        }
      } finally {
        try { await fs.close(file) } catch { throw new Error('store') }
      }
    })
    return result[0]
  }

  async discardUnpublished(name: string, lease: StoreLease): Promise<void> {
    if (!lease || lease !== this.writingJournal || !this.staged.has(name)) throw new Error('store')
    await fs.unlink(this.dir + '/' + name)
    this.staged.delete(name)
  }

  // Run under the destination's cross-process lock. A live writer keeps that
  // lock through fsync, close, validation and rename, even after closing its fd.
  private async removePart(name: string): Promise<void> {
    const path = this.dir + '/' + name
    const target = this.dir + '/' + name.slice(0, name.indexOf('.'))
    if (Vault.writers.has(target)) throw new Error('store')
    const before = await fs.lstat(path)
    if (!before.isFile()) throw new Error('store')
    const file = await fs.open(path, fs.OpenMode.READ_WRITE | fs.OpenMode.NOFOLLOW)
    try {
      file.tryLock(true)
      try {
        const fd = await fs.stat(file.fd)
        const now = await fs.lstat(path)
        if (!fd.isFile() || !now.isFile() || before.ino !== fd.ino || fd.ino !== now.ino ||
          before.size !== fd.size || fd.size !== now.size || Vault.writers.has(target)) throw new Error('store')
        await fs.unlink(path)
      } finally { file.unlock() }
    } finally { await fs.close(file) }
  }

  private async reclaimParts(scope: string): Promise<void> {
    let files: string[]
    try { files = await this.storeFiles() } catch { return }
    if (incompatibleCatalog(files)) return
    const owned = scope === 'journal' ? /^v2-((source|manifest)-[a-f0-9]{32}|commit-[01])\.[a-f0-9]{32}\.part$/ :
      /^v2-release-[a-f0-9]{32}\.[a-f0-9]{32}\.part$/
    for (const name of files) {
      if (!owned.test(name)) continue
      try { await this.removePart(name) } catch {}
    }
  }

  async storeFiles(): Promise<string[]> {
    if (!this.secret) throw new Error('key')
    const generation = this.generation
    let names: string[]
    try { names = await fs.listFile(this.dir) } catch { throw new Error('store') }
    if (this.generation !== generation) throw new Error('key')
    return names
  }

  private async atomic(path: string, text: string, generation: number, isCurrent?: () => Promise<boolean>): Promise<void> {
    const tmp = path + '.' + id() + '.part'
    if (text.length > 18 * 1024 * 1024) throw new Error('size')
    try {
      const f = await fs.open(tmp, fs.OpenMode.WRITE_ONLY | fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.NOFOLLOW)
      try {
        // seal returns ASCII hex, so byte count and string length agree.
        if (await fs.write(f.fd, text) !== text.length) throw new Error('store')
        await fs.fsync(f.fd)
      } finally {
        await fs.close(f)
      }
      if (isCurrent && !await isCurrent()) throw new Error('expired')
      if (generation !== this.generation) throw new Error('key')
      await fs.rename(tmp, path)
      if (path.startsWith(this.dir + '/v2-') || path.startsWith(this.dir + '/catalog-') ||
        path === this.dir + '/kernelHealth' || path === this.dir + '/kernelBoot' || path === this.dir + '/kernelChoice' || path === this.dir + '/refreshSchedules' || path === this.dir + '/restartAttempt' ||
        path === this.dir + '/restartAcknowledged') {
        const folder = await fs.open(this.dir, fs.OpenMode.READ_ONLY | fs.OpenMode.DIR | fs.OpenMode.NOFOLLOW)
        try { await fs.fsync(folder.fd) } finally { await fs.close(folder) }
      }
    } catch {
      try { await fs.unlink(tmp) } catch {}
      throw new Error('store')
    }
  }

  private validFile(name: string): boolean {
    if (!/^[a-zA-Z0-9_-]{1,180}$/.test(name)) return false
    return !/^v[0-9]+-/.test(name) ||
      /^v2-((source|manifest|release)-[a-f0-9]{32}|commit-[01]|query|admission)$/.test(name)
  }

  private async legacyDigest(plain: string): Promise<string> {
    const md = cryptoFramework.createMd('SHA256')
    await md.update({ data: new util.TextEncoder().encodeInto(plain) })
    return hex((await md.digest()).data)
  }

  private referencesFor(lib: Library): Set<string> {
    const keys = new Set<string>()
    for (const profiles of [lib.profiles, lib.previous || []]) {
      const ids = new Set<string>()
      for (const p of profiles) {
        if (!p || !p.info || !/^[a-f0-9]{32}$/.test(p.id) || ids.has(p.id) ||
          (p.payloadKey && !/^[a-f0-9]{32}$/.test(p.payloadKey)) ||
          !/^[a-f0-9]{64}$/.test(p.info.revision)) throw new Error('store')
        ids.add(p.id)
        keys.add(this.filename(p))
      }
    }
    if (lib.profiles.length ? !lib.profiles.some((p: Profile) => p.id === lib.selected) : !!lib.selected) {
      throw new Error('store')
    }
    return keys
  }

  private async readableItem(key: string): Promise<Payload> {
    const stat = await fs.lstat(this.dir + '/' + key)
    if (!stat.isFile() || stat.size < 1 || stat.size > 18 * 1024 * 1024) throw new Error('store')
    const item = await this.read<Payload | undefined>(key, undefined)
    if (!item || typeof item.text !== 'string' || !item.text || typeof item.url !== 'string') throw new Error('store')
    return item
  }

  async save<T>(name: string, obj: T, isCurrent?: () => Promise<boolean>, lease?: StoreLease): Promise<void> {
    if (!this.secret) throw new Error('key')
    const generation = this.generation
    if (!this.validFile(name)) throw new Error('store')
    const plain = JSON.stringify(obj)
    return this.publishSerialized(name, plain, isCurrent, lease, generation)
  }

  private async publishSerialized(name: string, plain: string, isCurrent: (() => Promise<boolean>) | undefined,
    lease: StoreLease | undefined, generation: number): Promise<void> {
    if (!this.secret || generation !== this.generation) throw new Error('key')
    if (!this.validFile(name)) throw new Error('store')
    const path = this.dir + '/' + name
    const exchange = name === 'watch' || name === 'monitor'
    const journal = /^v2-((source|manifest)-[a-f0-9]{32}|commit-[01])$/.test(name)
    const release = /^v2-release-[a-f0-9]{32}$/.test(name)
    const legacy = name === 'library' || name.startsWith('item-')
    const baseline = this.legacyWitness
    const retired = new Set<string>()
    if (name.startsWith('item-') && !/^item-[a-f0-9]{32}-[a-f0-9]{64}$/.test(name)) throw new Error('store')
    if (name === 'library' && !validLegacy(JSON.parse(plain) as Library)) throw new Error('store')
    const admission = name === 'v2-admission'
    const owned = (): boolean => !!lease && lease === (admission ? this.writingAdmission :
      journal || legacy ? this.writingJournal : this.writingRelease)
    if ((admission || journal || release || (legacy && lease !== undefined)) && !owned()) throw new Error('store')
    const publish = async (): Promise<void> => {
      if (generation !== this.generation) throw new Error('key')
      let check = isCurrent
      if (legacy || journal || release || admission) {
        check = async () => {
          const names = await this.storeFiles()
          if (incompatibleCatalog(names)) return false
          if (legacy && names.some((key: string) => /^v2-(commit|source|manifest)-/.test(key))) return false
          if (legacy || name.startsWith('v2-commit-')) {
            const old = await this.read<Library | undefined>('library', undefined)
            if (old === undefined ? names.includes('library') : !validLegacy(old)) return false
            if (name === 'library') {
              if (old ? !baseline || baseline !== await this.legacyDigest(JSON.stringify(old)) : !!baseline) return false
              const before = old ? this.referencesFor(old) : new Set<string>()
              const after = this.referencesFor(JSON.parse(plain) as Library)
              for (const key of after) {
                if (!names.includes(key)) return false
                if (!before.has(key)) await this.readableItem(key)
              }
              for (const key of before) {
                if (!after.has(key)) retired.add(key)
              }
            } else if (name.startsWith('item-')) {
              const incoming = JSON.parse(plain) as Payload
              if (!incoming || typeof incoming.text !== 'string' || !incoming.text || typeof incoming.url !== 'string') return false
              if (names.includes(name)) {
                const existing = await this.readableItem(name)
                if (existing.text !== incoming.text || existing.url !== incoming.url) return false
              }
            }
          }
          // Check stop, epoch and receipt last, immediately before atomic rename.
          if (isCurrent && !await isCurrent()) return false
          return (legacy && lease === undefined) || owned()
        }
      }
      if (exchange) {
        const value = JSON.parse(plain) as Record<string, Object>
        const epoch = value['epoch']
        const op = value['op']
        if (!exchangeSummary(name, value)) throw new Error('store')
        check = async () => {
          const c = await this.command()
          if (c.epoch !== epoch || c.op !== op || !['start', 'mode', 'pick', 'delay'].includes(c.action)) return false
          return !isCurrent || await isCurrent()
        }
      }
      const text = await core<string>({ op: 'seal', key: this.secret, text: plain })
      if (generation !== this.generation) throw new Error('key')
      if (journal && this.writingJournal && !name.startsWith('v2-commit-') && await this.missing(path)) {
        this.staged.add(name)
      }
      const updated = name === 'library' ? await this.legacyDigest(plain) : ''
      await this.atomic(path, text, generation, check)
      if (name === 'library') {
        this.legacyWitness = updated
        this.retired = retired
      }
      this.cache.delete(name)
    }
    if (exchange) await this.withStoreLock(name, publish)
    // A legacy writer must finish before the first V2 marker can be published.
    // Losing both heads never reopens old writes while any V2 references remain.
    // Only an explicit, still-live lease from this instance can reuse its
    // journal lock. Never infer ownership from a concurrent call.
    else if (legacy && lease) await publish()
    else if (legacy) await this.withStoreLock('journal', publish)
    else await this.enqueue(path, publish)
  }

  private async clearExchange(name: string, epoch: string, op: string): Promise<void> {
    await this.withStoreLock(name, async () => {
      // Once the writer lock is ours no matching temporary belongs to an in-flight publication.
      const files = await this.storeFiles()
      for (const file of files) {
        if (file.startsWith(name + '.') && /^(watch|monitor)\.[a-f0-9]{32}\.part$/.test(file)) {
          await this.removePart(file)
        }
      }
      // A pre-upgrade lease can contain retired fields. Only its owner is used here.
      const old = await this.readEnvelope<Record<string, Object>>(name, {}, true)
      if (old['epoch'] !== epoch || (op && old['op'] !== op)) return
      await fs.unlink(this.dir + '/' + name)
      this.cache.delete(name)
    })
  }

  async clearSnapshot(epoch: string, op: string): Promise<void> {
    if (!/^[a-f0-9]{32}$/.test(epoch) || !/^[a-f0-9]{32}$/.test(op)) throw new Error('store')
    await this.clearExchange('monitor', epoch, op)
  }

  async clearMonitor(epoch: string): Promise<void> {
    if (!/^[a-f0-9]{32}$/.test(epoch)) throw new Error('store')
    // Both barriers are enqueued before yielding. Signal failure after both cleanup attempts.
    let failed = false
    await Promise.all(['monitor', 'watch'].map((name: string) =>
      this.clearExchange(name, epoch, '').catch(() => { failed = true })))
    if (failed) throw new Error('store')
  }

  // Only idle watches and simple control commands with protocol fields.
  // Never retain connection details, picks, DNS, URLs, names or unknown fields.
  private reusable(name: string, value: Object): boolean {
    if ((name !== 'watch' && name !== 'command') || !value || typeof value !== 'object') return false
    const fields = value as Record<string, Object>
    if (typeof fields['epoch'] !== 'string' || typeof fields['op'] !== 'string' || !Number.isSafeInteger(fields['at'])) return false
    for (const k of Object.keys(fields)) {
      const v = fields[k]
      if ((k === 'at' || k === 'offset' || k === 'until') && Number.isSafeInteger(v)) continue
      if (name === 'watch' && k === 'pageVersion' && Number.isSafeInteger(v)) continue
      if (name === 'command' && k === 'seq' && typeof v === 'number' && Number.isSafeInteger(v) && v > 0) continue
      if (k === 'details' && v === false) continue
      if (k === 'names' && Array.isArray(v) && v.length === 0) continue
      if (typeof v !== 'string') return false
      if (name === 'watch' && k === 'detailToken' && v === '') continue
      if (['epoch', 'op', 'id'].includes(k) && /^[a-f0-9]{32}$/.test(v)) continue
      if (name === 'command' && k === 'attemptId' && /^[a-f0-9]{32}$/.test(v)) continue
      if (k === 'revision' && /^[a-f0-9]{64}$/.test(v)) continue
      if (k === 'action' && ['start', 'mode', 'stop'].includes(v)) continue
      if (k === 'mode' && ['rule', 'global', 'direct', ''].includes(v)) continue
      if (k === 'kind' && v === 'cancel') continue
      if (v === '' && ['kind', 'target', 'url', 'token', 'node', 'group', 'failure'].includes(k)) continue
      return false
    }
    return true
  }

  async read<T>(name: string, empty: T, adopt: boolean = false): Promise<T> {
    const generation = this.generation
    const value = await this.readEnvelope<T>(name, empty, false)
    if (name === 'library' && adopt) {
      const witness = value === undefined ? '' : await this.legacyDigest(JSON.stringify(value))
      if (generation !== this.generation) throw new Error('key')
      this.legacyWitness = witness
      this.retired.clear()
    }
    return value
  }

  private async readEnvelope<T>(name: string, empty: T, retiring: boolean,
    expected?: string, original?: T): Promise<T> {
    if (!this.secret) throw new Error('key')
    if (!this.validFile(name)) throw new Error('store')
    const path = this.dir + '/' + name
    const generation = this.generation
    let data: string
    try {
      if (name.startsWith('v2-') || name.startsWith('catalog-')) {
        const stat = await fs.lstat(path)
        if (!stat.isFile() || stat.size < 1 || stat.size > 18 * 1024 * 1024) throw new Error('store')
      }
      data = await fs.readText(path)
    } catch (e) {
      this.cache.delete(name)
      if (generation !== this.generation) throw new Error('key')
      const code = (e as BusinessError).code
      if (code === 13900002 || (code === 13900042 && await this.missing(path))) return empty
      throw new Error('store')
    }
    if (generation !== this.generation) throw new Error('key')
    const cached = this.cache.get(name)
    if (expected === undefined && cached && cached[0] === data) return JSON.parse(cached[1]) as T
    this.cache.delete(name)
    const plain = await core<string>({ op: 'unseal', key: this.secret, text: data })
    if (generation !== this.generation) throw new Error('key')
    // A private, locally assembled archive can be returned only after its
    // on-disk ciphertext has been authenticated and its JSON matches exactly.
    if (expected !== undefined) {
      if (!name.startsWith('catalog-') || original === undefined || plain !== expected) throw new Error('store')
      return original
    }
    const value = JSON.parse(plain) as Object
    if ((name === 'monitor' || name === 'watch') && !exchangeSummary(name, value as Record<string, Object>)) {
      if (retiring) return value as T
      throw new Error('store')
    }
    if (data.length <= 4096 && this.reusable(name, value)) this.cache.set(name, [data, JSON.stringify(value)])
    return value as T
  }

  async transfer(token: string): Promise<Payload> {
    if (!this.secret || !/^profile-[a-f0-9]{32}$/.test(token)) throw new Error('transfer')
    const path = this.dir + '/' + token + '.json'
    const generation = this.generation
    try {
      const result = new Payload()
      const original = await fs.lstat(path)
      if (!original.isFile()) throw new Error('transfer')
      const file = await fs.open(path, fs.OpenMode.READ_ONLY | fs.OpenMode.NOFOLLOW)
      try {
        const bound = await fs.stat(file.fd)
        const current = fs.lstatSync(path)
        if (this.generation !== generation || !bound.isFile() || !current.isFile() ||
          original.ino !== bound.ino || bound.ino !== current.ino || original.size !== bound.size ||
          current.size !== bound.size || original.mtimeNs !== bound.mtimeNs || current.mtimeNs !== bound.mtimeNs) {
          throw new Error('transfer')
        }
        // Claim a one-shot entry while its descriptor is open. A later file
        // with the same name does not belong to this consumer.
        fs.unlinkSync(path)
        if (bound.size < 2 || bound.size > 4600000) throw new Error('transfer')
        const buf = new ArrayBuffer(bound.size)
        if (await fs.read(file.fd, buf) !== bound.size) throw new Error('transfer')
        const end = await fs.stat(file.fd)
        if (generation !== this.generation || end.ino !== bound.ino || end.size !== bound.size ||
          end.mtimeNs !== bound.mtimeNs) throw new Error('transfer')
        const raw = util.TextDecoder.create('utf-8', { fatal: true }).decodeToString(new Uint8Array(buf))
        const body = JSON.parse(raw) as Payload
        if (!body || Object.keys(body).length !== 2 || typeof body.text !== 'string' || !body.text ||
          body.text.includes('\u0000') || new util.TextEncoder().encodeInto(body.text).byteLength > 2097152 ||
          typeof body.url !== 'string' || (body.url && (!body.url.startsWith('https://') || !validSubscriptionUrl(body.url)))) throw new Error('transfer')
        result.text = body.text
        result.url = body.url
      } finally {
        await fs.close(file)
      }
      if (generation !== this.generation) throw new Error('transfer')
      return result
    } catch {
      throw new Error('transfer')
    }
  }

  async library(persistUpgrade: boolean = false): Promise<Library> {
    // A published V2 head is authoritative. Falling back to the legacy
    // library here could resurrect stale state after a V2 commit, even though
    // legacy writes are already rejected by save(). Damaged V2 data is
    // surfaced as read-only instead of silently using the old catalog.
    const view = await new CommitJournal(this, () => id()).read()
    if (view.state === 'readonly') throw new Error('readonly')
    if (view.state === 'ready' && view.current) return view.current.library
    let upgraded = false
    const adopt = persistUpgrade || this.legacyWitness === undefined
    const original = await this.read<Library | undefined>('library', undefined, adopt)
    const data = original === undefined ? new Library() : original
    if (!data || Object.keys(data).includes('schemaVersion') || !Array.isArray(data.profiles)) throw new Error('store')
    if (data.previous === undefined) data.previous = []
    if (data.dnsServers === undefined) data.dnsServers = []
    if (!Array.isArray(data.previous)) throw new Error('store')
    for (const p of data.profiles.concat(data.previous)) {
      if (!p.routing || !p.info.counts || !p.info.protocols || !p.info.globalGroup) {
        if (!p.routing) p.routing = new Routing()
        const request = profileRequest((await this.payload(p)).text, p.routing)
        request.revision = p.info.revision
        const details = await core<Details>(request)
        if (details.revision !== p.info.revision) throw new Error('revision')
        p.info = details
        upgraded = true
      }
    }
    for (const p of data.profiles.concat(data.previous)) {
      if (p.source !== '订阅' || p.manualName !== undefined) continue
      let url = ''
      const brand = inferSubscriptionName({}, p.info.groups.map((g: Group) => g.name), '')
      if (!brand) {
        try { url = (await this.payload(p)).url } catch {}
      }
      identifySubscription(p, url, brand, p)
      upgraded = true
    }
    if (upgraded && persistUpgrade) await this.save('library', data)
    return data
  }

  async committedLibrary(): Promise<Library | undefined> {
    if (!this.journal) this.journal = new CommitJournal(this, () => id())
    return this.journal.committedLibrary()
  }
  command(): Promise<Intent> { return this.read<Intent>('command', new Intent()) }
  receipt(): Promise<Receipt> { return this.read<Receipt>('receipt', new Receipt()) }
  async validPreference(proof: PreferenceProof, mark: PreferenceStamp, profile: Profile): Promise<boolean> {
    const a = proof.command
    const r = proof.receipt
    const group = mark.group
    if (!profile) return false
    const value = group ? profile.picks[group] : profile.mode
    if (!value || typeof value !== 'string' || proof.snapshotId !== mark.snapshotId ||
      profile.id !== mark.profileId || a.id !== profile.id || a.revision !== profile.info.revision ||
      a.epoch !== mark.epoch || a.seq !== mark.seq || a.op !== mark.op || !/^[a-f0-9]{32}$/.test(a.attemptId) ||
      !canApply(a, r) || phase(a, r, r.at) !== 'active' || r.reason !== '' ||
      !Number.isSafeInteger(r.receiptVersion) || r.receiptVersion < 1 ||
      (group ? a.action !== 'pick' || a.group !== group || a.node !== value || r.state.picks[group] !== value :
        a.action !== 'mode' || a.mode !== value || r.state.mode !== value)) return false
    const command = await this.command()
    const latest = await this.receipt()
    if (!canApply(command, latest) || phase(command, latest, Date.now()) !== 'active' || latest.reason !== '' ||
      command.attemptId !== a.attemptId || command.epoch !== a.epoch || command.id !== a.id ||
      command.revision !== a.revision || !Number.isSafeInteger(command.seq) || command.seq < a.seq ||
      !Number.isSafeInteger(latest.receiptVersion) || latest.receiptVersion < r.receiptVersion ||
      (latest.receiptVersion === r.receiptVersion && JSON.stringify(latest) !== JSON.stringify(r)) ||
      (group ? latest.state.picks[group] !== value : latest.state.mode !== value)) return false
    if (command.seq === a.seq) {
      if (JSON.stringify(command) !== JSON.stringify(a)) return false
    } else if (command.op === a.op || command.action === 'start' ||
      (group ? command.action === 'pick' && command.group === group : command.action === 'mode')) return false
    return await this.read<Object | undefined>('v2-release-' + mark.epoch, undefined) === undefined
  }
  filename(p: Profile): string { return 'item-' + (p.payloadKey || p.id) + '-' + p.info.revision }
  payload(p: Profile): Promise<Payload> { return new CommitJournal(this, () => id()).payload(p) }

  private async kernelProof(): Promise<string> {
    const files = await this.storeFiles()
    const proof = await this.settledProof(files)
    if (proof) return proof
    const c = await this.command()
    if (c.action !== 'failed' || c.failure !== 'runtimeExit' || !c.requestRejected || !c.op ||
      !files.includes('receipt') || JSON.stringify(await this.receipt()) !== JSON.stringify(new Receipt())) return ''
    const releases = new ReleaseStore(this)
    const mark = await releases.admission()
    const record = await releases.read(c.epoch)
    if (!mark?.claimed || mark.start.epoch !== c.epoch || mark.start.attemptId !== c.attemptId ||
      mark.start.id !== c.id || mark.start.revision !== c.revision || !record || record.basis !== 'noResource' ||
      record.disposition !== 'failed' || record.lastReceiptVersion !== 0 || record.cutoffSeq !== c.seq) return ''
    return JSON.stringify(c) + JSON.stringify(record) + JSON.stringify(mark)
  }

  private async readHealth(): Promise<KernelHealth> {
    return checkedHealth(await this.read<KernelHealth>('kernelHealth', new KernelHealth()), Date.now())
  }

  // The terminal event and probe token are consumed together. A process death
  // after this write can retry the downgrade without counting the same strike.
  private async evaluateHealth(proof: string, token: string = '', failed: boolean = false): Promise<boolean> {
    const health = await this.readHealth()
    const before = JSON.stringify(health)
    const now = Date.now()
    if (token && (health.probe !== token || token !== Vault.probeOwner)) throw new Error('expired')
    if (health.probe && (token || health.probe !== Vault.probeOwner)) {
      if (!token || failed) kernelStrike(health, token ? now : health.armed, now, token ? 'probe' : 'lostProbe')
      health.probe = ''
      health.armed = 0
    }
    if (proof !== 'empty') {
      const c = await this.command()
      if (c.action === 'failed' && c.failure === 'runtimeExit' && c.requestRejected && c.epoch !== health.epoch) {
        health.epoch = c.epoch
        kernelStrike(health, c.at, now, 'runtimeExit')
      } else accountTerminal(health, c, await this.receipt(), now)
    }
    const valid = async (): Promise<boolean> => proof === await this.kernelProof() &&
      await this.read<string>('kernelChoice', '') === '75f4014f'
    if (JSON.stringify(health) !== before) await this.save('kernelHealth', health, valid)
    this.kernelHealth = health
    if (token) Vault.probeOwner = ''
    if (!health.hold && health.until <= now) return false
    try { await this.save('kernelChoice', '1a5fa602', valid) } catch {
      if (await this.read<string>('kernelChoice', '') !== '1a5fa602') throw new Error('store')
    }
    activateKernel(false)
    this.kernelWarning = true
    return true
  }

  async manageHealth(action: string, current: () => boolean): Promise<KernelHealth> {
    return this.withStoreLock<KernelHealth>('session', async () => {
      const health = await this.readHealth()
      if (!current()) throw new Error('expired')
      if (action === 'clear') health.events = []
      else if (action === 'hold' || action === 'resume') {
        if (kernelMode() !== 2 || await this.read<string>('kernelChoice', '1a5fa602') !== '1a5fa602' ||
          !await this.kernelProof() || health.hold === (action === 'hold')) throw new Error('expired')
        health.hold = action === 'hold'
        addEvent(health, action, Date.now(), false)
      } else if (action !== 'read') throw new Error('input')
      if (action !== 'read') await this.save('kernelHealth', health, async () => current())
      this.kernelHealth = health
      return health
    })
  }

  async recordStableFailure(): Promise<void> {
    await this.withStoreLock<void>('session', async () => {
      if (kernelMode() !== 0 && kernelMode() !== 2) return
      const proof = await this.kernelProof()
      if (!proof || proof === 'empty') return
      const c = await this.command()
      const r = await this.receipt()
      const health = await this.readHealth()
      if (!c.epoch || c.epoch === health.epoch || c.action === 'stop') return
      const lost = c.action === 'failed' && c.failure === 'runtimeExit' && c.requestRejected
      const code = lost ? 'runtimeExit' : r.primaryCause || r.reason
      if (!lost && (r.epoch !== c.epoch || r.phase !== 'failed' || !r.since || r.since > r.at ||
        !['tun', 'worker', 'panic'].includes(code))) return
      health.epoch = c.epoch
      addEvent(health, code, lost ? c.at : r.at, false)
      await this.save('kernelHealth', health, async () => proof === await this.kernelProof())
      this.kernelHealth = health
    })
  }

  async reviewKernel(token: string = '', failed: boolean = false): Promise<boolean> {
    if (kernelMode() !== 3) return false
    return this.withStoreLock<boolean>('session', async () => {
      if (kernelMode() !== 3 || await this.read<string>('kernelChoice', '') !== '75f4014f') return false
      const proof = await this.kernelProof()
      if (!proof) throw new Error('expired')
      return this.evaluateHealth(proof, token, failed)
    })
  }

  async beginKernelCheck(): Promise<string> {
    if (kernelMode() !== 3) return ''
    return this.withStoreLock<string>('session', async () => {
      const proof = await this.kernelProof()
      if (!proof || kernelMode() !== 3 || await this.read<string>('kernelChoice', '') !== '75f4014f' ||
        await this.evaluateHealth(proof)) throw new Error('expired')
      const health = await this.readHealth()
      if (health.probe) throw new Error('expired')
      health.probe = id()
      health.armed = Date.now()
      await this.save('kernelHealth', health)
      Vault.probeOwner = health.probe
      return health.probe
    })
  }

  private async loadKernel(ui: boolean): Promise<void> {
    if (kernelMode() < 2) return
    this.kernelWarning = false
    const generation = this.generation
    if (!ui) {
      const choice = await this.read<string>('kernelChoice', '')
      if (!['75f4014f', '1a5fa602'].includes(choice)) throw new Error('kernel')
      if (choice === '75f4014f') {
        const health = await this.readHealth()
        if (health.hold || health.until > Date.now()) throw new Error('kernel')
        await prepareCandidate()
      }
      if (generation !== this.generation) throw new Error('key')
      activateKernel(choice === '75f4014f')
      return
    }
    await this.withStoreLock<void>('session', async () => {
      try {
        const choice = await this.read<string>('kernelChoice', '')
        if (!['75f4014f', '1a5fa602'].includes(choice)) throw new Error('kernel')
        if (choice === '1a5fa602') {
          activateKernel(false)
          try { this.kernelHealth = await this.readHealth() } catch { this.kernelWarning = true }
          return
        }
        const proof = await this.kernelProof()
        if (proof) {
          if (await this.evaluateHealth(proof)) return
          const prior = await this.read<string>('kernelBoot', '')
          if (prior && prior !== Vault.bootOwner) {
            const health = await this.readHealth()
            health.until = Date.now() + 30 * 60 * 1000
            addEvent(health, 'boot', Date.now())
            await this.save('kernelHealth', health)
            this.kernelHealth = health
            await this.save('kernelChoice', '1a5fa602')
            activateKernel(false)
            this.kernelWarning = true
            return
          }
          if (!prior) {
            this.kernelBoot = id()
            await this.save('kernelBoot', this.kernelBoot)
            Vault.bootOwner = this.kernelBoot
          }
        }
        await prepareCandidate()
        if (generation !== this.generation) throw new Error('key')
        activateKernel(true)
      } catch {
        if (generation !== this.generation) throw new Error('key')
        if (!await this.kernelProof()) throw new Error('kernel')
        // Keep the next service process on the same kernel after an invalid record.
        await this.save('kernelChoice', '1a5fa602')
        activateKernel(false)
        this.kernelWarning = true
      }
    })
  }

  async confirmKernelBoot(): Promise<void> {
    const token = this.kernelBoot
    if (!token || token !== Vault.bootOwner || kernelMode() !== 3) return
    await this.save('kernelBoot', '', async () => await this.read<string>('kernelBoot', '') === token)
    this.kernelBoot = ''
    Vault.bootOwner = ''
  }

  async switchKernel(target: boolean, baseline: Library, verify: (p: Profile, body: Payload) => Promise<void>,
    test: () => Promise<void>, current: () => boolean): Promise<void> {
    const generation = this.generation
    const initial = kernelMode()
    const expected = JSON.stringify(baseline)
    const valid = (): boolean => generation === this.generation && kernelMode() === initial && current()
    if (initial !== (target ? 2 : 3) || !valid()) throw new Error('expired')
    const proof = await this.kernelProof()
    if (!proof || !valid()) throw new Error('expired')
    if (target) {
      const health = await this.readHealth()
      if (health.hold || health.until > Date.now()) throw new Error('cooldown')
    }
    await test()
    if (!valid()) throw new Error('expired')
    if (target) await prepareCandidate()
    for (const p of baseline.profiles.concat(baseline.previous)) {
      if (!valid()) throw new Error('expired')
      await verify(p, await this.payload(p))
    }
    if (!valid()) throw new Error('expired')
    if (target && baseline.profiles.length) await this.saveLibraryCopy('kernel', baseline, valid)
    await this.withStoreLock<void>('journal', async () => {
      await this.withStoreLock<void>('session', async () => {
        const safe = async (): Promise<boolean> => {
          const view = await new CommitJournal(this, () => id()).read()
          return (view.state === 'ready' || view.state === 'empty') &&
            JSON.stringify(view.current?.library || new Library()) === expected &&
            await this.kernelProof() === proof && valid()
        }
        if (!await safe()) throw new Error('expired')
        if (target) {
          const health = await this.readHealth()
          if (health.hold || health.until > Date.now()) throw new Error('cooldown')
          health.epoch = (await this.command()).epoch
          health.probe = ''
          health.armed = 0
          await this.save('kernelHealth', health, safe)
          this.kernelHealth = health
          await this.save('kernelBoot', '')
        }
        const choice = target ? '75f4014f' : '1a5fa602'
        try {
          await this.save('kernelChoice', choice, safe)
        } catch {
          // A directory sync may fail after rename. Follow the visible version
          // so the UI and a newly opened service cannot use different kernels.
          if (await this.read<string>('kernelChoice', '') !== choice) throw new Error('store')
          activateKernel(target)
          throw new Error('kernelSync')
        }
        activateKernel(target)
        this.kernelWarning = false
      })
    })
  }

  private copyName(slot: string): string {
    if (!['manual', 'manualA', 'manualB', 'restart', 'undo', 'kernel'].includes(slot)) throw new Error('store')
    return 'catalog-' + slot
  }

  private restartTag(token: string, c: Intent): string {
    if (!token || c.action !== 'start' || !c.epoch || !c.attemptId || !c.op || !c.id || !c.revision ||
      !Number.isSafeInteger(c.seq) || c.seq < 1) throw new Error('expired')
    return JSON.stringify([token, c.epoch, c.attemptId, c.op, c.seq, c.id, c.revision])
  }

  async recordRestart(token: string, c: Intent): Promise<void> {
    const tag = this.restartTag(token, c)
    await this.withStoreLock<void>('session', async () => {
      await this.save('restartAttempt', tag, async () =>
        (await this.libraryCopy('restart')).id === token && tag === this.restartTag(token, await this.command()))
    })
  }

  async finishRestart(token: string, c: Intent): Promise<boolean> {
    if (c.action !== 'start') return false
    const tag = this.restartTag(token, c)
    if (await this.read<string>('restartAttempt', '') !== tag) return false
    return this.withStoreLock<boolean>('session', async () => {
      const valid = async (): Promise<boolean> => {
        if (await this.read<string>('restartAttempt', '') !== tag ||
          (await this.libraryCopy('restart')).id !== token) return false
        const live = await this.command()
        const receipt = await this.receipt()
        return live.action === 'start' && this.restartTag(token, live) === tag &&
          !receipt.reason && !receipt.primaryCause && phase(live, receipt, Date.now()) === 'active'
      }
      if (!await valid()) return false
      await this.save('restartAcknowledged', token, valid)
      return true
    })
  }

  async libraryCopy(slot: string): Promise<CatalogCopy> {
    const value = await this.read<CatalogCopy | undefined>(this.copyName(slot), undefined)
    return this.checkedCopy(slot, value)
  }

  private checkedCopy(slot: string, value: CatalogCopy | undefined): CatalogCopy {
    if (!value || value.slot !== slot || !/^[a-f0-9]{32}$/.test(value.id) || !Number.isSafeInteger(value.at) ||
      !validLegacy(value.library) || !Array.isArray(value.library.previous) || !Array.isArray(value.bodies) ||
      value.bodies.length !== value.library.profiles.length + value.library.previous.length) throw new Error('store')
    return value
  }

  private async publishCopy(copy: CatalogCopy, plain: string, valid: () => Promise<boolean>): Promise<CatalogCopy> {
    const slot = copy.slot
    const name = this.copyName(slot)
    await this.publishSerialized(name, plain, valid, undefined, this.generation)
    const verified = await this.readEnvelope<CatalogCopy | undefined>(name, undefined, false, plain, copy)
    return this.checkedCopy(slot, verified)
  }

  async saveLibraryCopy(slot: string, baseline: Library, current: () => boolean,
    origin?: Receipt): Promise<CatalogCopy> {
    if (slot !== 'transfer') this.copyName(slot)
    const generation = this.generation
    const valid = async (): Promise<boolean> => generation === this.generation && current()
    const expected = JSON.stringify(baseline)
    return this.withStoreLock<CatalogCopy>('journal', async () => {
      const journal = new CommitJournal(this, () => id())
      const snapshot = await journal.backupSnapshot(baseline, expected)
      const lib = snapshot.library
      if (!await valid()) throw new Error('expired')
      lib.appliedOp = ''
      if (origin) {
        const index = lib.profiles.findIndex((p: Profile) => p.id === origin.id)
        if (index < 0 || !origin.revision || slot !== 'restart') throw new Error('revision')
        if (lib.profiles[index].info.revision !== origin.revision) {
          const prior = lib.previous.findIndex((p: Profile) => p.id === origin.id && p.info.revision === origin.revision)
          if (prior < 0) throw new Error('revision')
          const target = lib.profiles[index]
          lib.profiles[index] = lib.previous[prior]
          lib.previous[prior] = target
        }
        lib.selected = origin.id
        lib.dnsServers = (origin.dnsServers || []).slice()
        lib.ipv6 = origin.ipv6 === true
      }
      const archive: CatalogCopy = { slot: slot, id: id(), at: Date.now(), library: lib, bodies: [] }
      for (const p of lib.profiles.concat(lib.previous)) {
        const body = snapshot.bodies.get(p.id + ':' + p.payloadKey)
        if (!body) throw new Error('source')
        archive.bodies.push(body)
        if (!await valid()) throw new Error('expired')
      }
      const plain = JSON.stringify(archive)
      const limit = 8 * 1024 * 1024
      // UTF-8 consumes at most three bytes per UTF-16 unit, including pairs.
      if (plain.length > limit || (plain.length * 3 > limit &&
        new util.TextEncoder().encodeInto(plain).byteLength > limit)) throw new Error('store')
      if (slot === 'transfer') return archive
      if (slot === 'manual') await this.rotateManual(valid)
      return this.publishCopy(archive, plain, valid)
    })
  }

  private async rotateManual(valid: () => Promise<boolean>): Promise<void> {
    const files = await this.storeFiles()
    if (!files.includes('catalog-manual')) return
    const prior = await this.libraryCopy('manual')
    let target = ''
    let oldest = Number.MAX_SAFE_INTEGER
    for (const slot of ['manualA', 'manualB']) {
      if (!files.includes(this.copyName(slot))) {
        target = slot
        oldest = -1
        continue
      }
      try {
        const copy = await this.libraryCopy(slot)
        if (copy.id === prior.id) return
        if (copy.at < oldest) {
          oldest = copy.at
          target = slot
        }
      } catch {
        // An unreadable slot is not free space. Preserve it for independent recovery.
      }
    }
    if (!target || !await valid()) throw new Error('store')
    prior.slot = target
    await this.publishCopy(prior, JSON.stringify(prior), valid)
  }

  async extractCopy(slot: string, token: string, index: number, baseline: Library,
    verify: (p: Profile, body: Payload) => Promise<boolean>, current: () => boolean): Promise<Library> {
    const generation = this.generation
    const proof = await this.settledProof(await this.storeFiles())
    const expected = JSON.stringify(baseline)
    const archive = await this.libraryCopy(slot)
    const rows = archive.library.profiles.concat(archive.library.previous)
    if (!proof || !current() || archive.id !== token || !Number.isSafeInteger(index) || index < 0 ||
      index >= rows.length) throw new Error('expired')
    const item = rows[index]
    const source = archive.bodies[index]
    if (!source || !source.text || !await verify(item, source)) throw new Error('revision')
    const journal = new CommitJournal(this, () => id())
    const view = await journal.read()
    if ((view.state !== 'ready' && view.state !== 'empty') ||
      JSON.stringify(view.current?.library || new Library()) !== expected) throw new Error('expired')
    const next = JSON.parse(expected) as Library
    const body = new Payload()
    body.text = source.text
    item.id = id()
    item.payloadKey = id()
    item.name = '恢复副本 · ' + item.id.slice(0, 6)
    item.manualName = true
    item.autoName = ''
    item.usage = ''
    item.note = ''
    item.pinned = false
    item.updated = Date.now()
    if (item.source !== '示例') item.source = '文件'
    next.profiles.push(item)
    if (!next.selected) next.selected = item.id
    return journal.update(view, next, item, body, undefined, async () => {
      if (generation !== this.generation || !current()) return false
      return (await this.libraryCopy(slot)).id === token && proof === await this.settledProof(await this.storeFiles()) &&
        current() && generation === this.generation
    })
  }

  async restoreLibraryCopy(slot: string, token: string, baseline: Library,
    verify: (p: Profile, body: Payload) => Promise<boolean>, current: () => boolean): Promise<Library> {
    const generation = this.generation
    const expected = JSON.stringify(baseline)
    const valid = (): boolean => generation === this.generation && current()
    const settled = await this.settledProof(await this.storeFiles())
    if (!settled || !valid()) throw new Error('expired')
    const archive = await this.libraryCopy(slot)
    if (archive.id !== token || !valid()) throw new Error('expired')
    const rows = archive.library.profiles.concat(archive.library.previous)
    for (let i = 0; i < rows.length; i++) {
      if (!await verify(rows[i], archive.bodies[i]) || !valid()) throw new Error('revision')
    }
    const journal = new CommitJournal(this, () => id())
    const view = await journal.read()
    if (!view.current || JSON.stringify(view.current.library) !== expected || !valid()) throw new Error('expired')
    return journal.restoreCopy(view, archive, async () => {
      const latest = await this.libraryCopy(slot)
      return latest.id === token && settled === await this.settledProof(await this.storeFiles()) && valid()
    })
  }

  async importLibrary(copy: CatalogCopy, baseline: Library, current: () => boolean): Promise<Library> {
    const generation = this.generation
    const valid = (): boolean => generation === this.generation && current()
    const expected = JSON.stringify(baseline)
    const archive = JSON.parse(JSON.stringify(copy)) as CatalogCopy
    if (archive.slot !== 'transfer' || !validLegacy(archive.library) || !archive.library.profiles.length ||
      archive.library.appliedOp !== '' || !valid()) throw new Error('backup')
    const proof = await this.settledProof(await this.storeFiles())
    if (!proof || !valid()) throw new Error('expired')
    const journal = new CommitJournal(this, () => id())
    const view = await journal.read()
    if (JSON.stringify(view.current?.library || new Library()) !== expected || !valid()) throw new Error('expired')
    if (view.current && baseline.profiles.length) await this.saveLibraryCopy('undo', baseline, valid)
    return journal.restoreCopy(view, archive, async () =>
      proof === await this.settledProof(await this.storeFiles()) && valid())
  }

  async inspectHistory(verify: (p: Profile, body: Payload) => Promise<boolean>): Promise<HistoryEntry[]> {
    return this.scanHistory(verify)
  }

  private async scanHistory(verify: (p: Profile, body: Payload) => Promise<boolean>,
    capture?: (token: string, p: Profile, body: Payload, library: Library) => void): Promise<HistoryEntry[]> {
    const journal = new CommitJournal(this, () => id())
    const generation = this.generation
    const rows: HistoryEntry[] = []
    if ((await journal.read()).state !== 'readonly') return rows
    const names = await this.storeFiles()
    const files = names.filter((n: string) => /^v2-manifest-[a-f0-9]{32}$/.test(n)).slice(0, 32)
    if (names.includes('library')) files.unshift('library')
    for (const name of files) {
      let m: JournalManifest | undefined = undefined
      let library: Library
      try {
        if (name === 'library') {
          const legacy = await this.read<Library | undefined>(name, undefined)
          if (!legacy || !validLegacy(legacy)) continue
          this.referencesFor(legacy)
          library = legacy
        } else {
          m = await journal.historicalManifest(name)
          library = m.library
        }
      } catch { continue }
      for (const p of library.profiles.concat(library.previous || [])) {
        if (rows.length >= 64) break
        if (!p.info || !Array.isArray(p.info.nodes) || !Number.isSafeInteger(p.info.rules) ||
          !Number.isSafeInteger(p.updated)) continue
        let token = ''
        let verified = false
        try {
          const body = m ? await journal.historicalSource(m, p) : await this.readableItem(this.filename(p))
          if (await verify(p, body)) {
            token = await this.legacyDigest(JSON.stringify([name, p, body, library.dnsServers, library.ipv6, library.privacy]))
            verified = true
            if (capture) capture(token, p, body, library)
          }
        } catch { verified = false }
        if (generation !== this.generation) throw new Error('expired')
        rows.push({ token: token, version: m ? m.libraryVersion : 0, updated: p.updated, nodes: p.info.nodes.length,
          rules: p.info.rules, verified: verified, skipCount: p.info.nodeSkipCount || 0, demo: p.source === '示例' })
      }
    }
    return rows.sort((a: HistoryEntry, b: HistoryEntry) => b.version - a.version)
  }

  async recoverLibrary(copy: CatalogCopy, current: () => boolean): Promise<void> {
    const generation = this.generation
    const root = this.dir
    const valid = (): boolean => generation === this.generation && root === this.dir && current()
    if (!valid() || root.split('/recovered-workspace').length > 8) throw new Error('expired')
    await this.withStoreLock<void>('extension', async () => {
      await this.withStoreLock<void>('journal', async () => {
        const journal = new CommitJournal(this, () => id())
        const guard = async (): Promise<string> => {
          const files = await this.storeFiles()
          if (!valid() || files.includes('recovered-workspace') || (await journal.read()).state !== 'readonly') {
            throw new Error('expired')
          }
          return this.settledProof(files)
        }
        const proof = await guard()
        if (!proof || !valid()) throw new Error('expired')
        const temp = root + '/recovery-stage-' + id()
        await fs.mkdir(temp)
        const next = new Vault()
        await next.unlock(temp, false)
        const saved = await next.importLibrary(copy, new Library(), valid)
        const cold = new Vault()
        await cold.unlock(temp, false)
        const lib = await cold.openLibrary()
        if (JSON.stringify(saved) !== JSON.stringify(lib) || lib.selected !== copy.library.selected) throw new Error('store')
        const all = lib.profiles.concat(lib.previous)
        if (all.length !== copy.bodies.length) throw new Error('store')
        for (let i = 0; i < all.length; i++) {
          const body = await cold.payload(all[i])
          if (!valid() || body.text !== copy.bodies[i].text || body.url !== copy.bodies[i].url ||
            body.template !== copy.bodies[i].template) throw new Error('store')
        }
        if (await guard() !== proof || !valid()) throw new Error('expired')
        await fs.rename(temp, root + '/recovered-workspace')
      }, false)
    }, false)
  }

  async recoverCopy(token: string, verify: (p: Profile, body: Payload) => Promise<boolean>,
    current: () => boolean): Promise<void> {
    const generation = this.generation
    const root = this.dir
    const valid = (): boolean => generation === this.generation && root === this.dir && current()
    if (!valid() || !/^[a-f0-9]{64}$/.test(token) || root.endsWith('/recovered-workspace')) throw new Error('expired')
    await this.withStoreLock<void>('extension', async () => {
      await this.withStoreLock<void>('journal', async () => {
        if (!valid() || (await this.storeFiles()).includes('recovered-workspace')) throw new Error('expired')
        const copy = new Library()
        const bodies: Payload[] = []
        await this.scanHistory(verify, (key: string, p: Profile, body: Payload, library: Library) => {
          if (key !== token || bodies.length) return
          copy.profiles = [p]
          copy.selected = p.id
          copy.privacy = library.privacy !== false
          copy.ipv6 = library.ipv6 === true
          copy.dnsServers = (library.dnsServers || []).slice()
          bodies.push(body)
        })
        if (!valid() || !bodies.length) throw new Error('expired')
        const temp = root + '/recovery-stage-' + id()
        await fs.mkdir(temp)
        const next = new Vault()
        await next.unlock(temp, false)
        const saved = await next.commitLibrary(copy, copy.profiles[0], bodies[0], new Library())
        if (await this.read<boolean>('disclosure', false) === true) await next.save('disclosure', true)
        const readBack = await next.payload(saved.profiles[0])
        if (!valid() || saved.selected !== copy.selected || readBack.text !== bodies[0].text ||
          readBack.url !== bodies[0].url || !await verify(saved.profiles[0], readBack)) throw new Error('store')
        if ((await this.storeFiles()).includes('recovered-workspace') || !valid()) throw new Error('expired')
        await fs.rename(temp, root + '/recovered-workspace')
      }, false)
    }, false)
  }

  async openLibrary(): Promise<Library> {
    const journal = new CommitJournal(this, () => id())
    const generation = this.generation
    const view = await journal.readForOpen()
    if (generation !== this.generation) throw new Error('key')
    if (view.state === 'readonly') throw new Error('readonly')
    if (view.current) return view.current.library
    if (view.state === 'empty') return new Library()
    const library = await this.library(false)
    const draft = journal.draft(library, view)
    for (const row of library.profiles) journal.stage(draft, row, await this.readableItem(this.filename(row)))
    for (const prior of library.previous) journal.stage(draft, prior, await this.readableItem(this.filename(prior)), true)
    await journal.commit(0, draft, async () => generation === this.generation)
    const committed = await journal.committedLibrary()
    if (!committed) throw new Error('store')
    return committed
  }

  async commitLibrary(data: Library, profile: Profile | undefined, body: Payload | undefined,
    baseline: Library, beforePublish?: (staged: Library) => Promise<void>): Promise<Library> {
    const generation = this.generation
    const expected = JSON.stringify(baseline)
    const journal = new CommitJournal(this, () => id())
    const view = await journal.read()
    if (view.state === 'readonly') throw new Error('readonly')
    if (view.state === 'legacy' || expected !== JSON.stringify(view.current?.library || new Library())) {
      throw new Error('expired')
    }
    let proof: PreferenceProof | undefined = undefined
    if (data.appliedOp !== baseline.appliedOp) {
      const command = await this.command()
      const receipt = await this.receipt()
      const manifest = view.current
      const index = manifest?.library.profiles.findIndex((p: Profile) => p.id === command.id) ?? -1
      if (!manifest || index < 0 || command.op !== data.appliedOp) throw new Error('expired')
      proof = { command: command, receipt: receipt, snapshotId: manifest.saved[index] }
    }
    return journal.update(view, data, profile, body, proof, async () => generation === this.generation, beforePublish)
  }

  private async retirementProof(files: string[]): Promise<string> {
    if (!files.includes('library') || incompatibleCatalog(files) ||
      files.some((name: string) => /^v2-(commit|manifest|source)-/.test(name))) return ''
    return this.settledProof(files)
  }

  private async settledProof(files: string[]): Promise<string> {
    const releases = new ReleaseStore(this)
    const mark = await releases.admission()
    if (!files.includes('command') && !files.includes('receipt')) return mark ? '' : 'empty'
    const c = await this.command()
    const r = await this.receipt()
    const release = await releases.read(c.epoch)
    if (mark?.claimed && (mark.start.epoch !== c.epoch || mark.start.attemptId !== c.attemptId ||
      release?.basis !== 'terminal')) return ''
    if (!release || release.cutoffSeq !== c.seq || !c.op) return ''
    if (r.epoch === c.epoch) {
      if (release.basis !== 'terminal' || release.lastReceiptVersion !== r.receiptVersion ||
        release.disposition !== r.phase || r.seq !== c.seq || r.op !== c.op ||
        r.resourcesClosed !== true || r.serviceSettled !== true || !resourcesReleased(r.resources) ||
        r.state?.running !== false || !['idle', 'failed'].includes(r.phase)) return ''
    } else if (r.epoch || files.includes('receipt') || c.action !== 'failed' || c.requestRejected !== true ||
      release.basis !== 'noResource' ||
      release.disposition !== 'failed' || release.lastReceiptVersion !== 0) return ''
    return JSON.stringify(c) + JSON.stringify(r) + JSON.stringify(release)
  }

  async prune(lib: Library): Promise<void> {
    if (!validLegacy(lib) || !Array.isArray(lib.previous)) return
    const candidates = this.retired
    if (!candidates.size) return
    const dir = this.dir
    const generation = this.generation
    const expected = JSON.stringify(lib)
    const keep = new Set<string>(lib.profiles.concat(lib.previous).map((p: Profile) => this.filename(p)))
    const writing = (): boolean => generation !== this.generation || candidates !== this.retired ||
      ['library', 'receipt', 'command', 'v2-lock-release'].some((key: string) =>
        Vault.writers.has(dir + '/' + key))
    try {
      const names = await this.storeFiles()
      const old = names.filter((n: string) => /^item-[a-f0-9]{32}-[a-f0-9]{64}$/.test(n) && candidates.has(n) && !keep.has(n))
      if (writing() || !old.length) return
      const proof = await this.retirementProof(names)
      if (!proof || writing()) return
      // Only a removed reference from this exact publication is eligible.
      // An unreferenced file may be another writer's new unpublished source.
      await this.withStoreLock<void>('journal', async () => {
        if (writing() || JSON.stringify(await this.read<Library | undefined>('library', undefined)) !== expected) return
        for (const key of keep) await this.readableItem(key)
        // Validate live payloads outside the short session lock.
        // Take the same short lock used by Session before retiring each batch.
        for (let at = 0; at < old.length; at += 8) {
          const done = await this.withStoreLock<boolean>('session', async () => {
            if (writing() || proof !== await this.retirementProof(await this.storeFiles())) return false
            if (JSON.stringify(await this.read<Library | undefined>('library', undefined)) !== expected) return false
            for (const name of old.slice(at, at + 8)) {
              if (writing()) return false
              const path = dir + '/' + name
              if (!Vault.writers.has(path)) await fs.unlink(path)
            }
            return true
          })
          if (!done) return
        }
      })
    } catch { return }
  }
}
