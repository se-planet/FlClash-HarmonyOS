import type { Group, Intent, Library, Payload, Profile, Receipt, Routing } from '../domain/State'

export interface PreferenceStamp {
  profileId: string
  snapshotId: string
  group: string
  editedVersion: number
  epoch: string
  seq: number
  op: string
}

// An in-memory attestation supplied by the session coordinator. Never
// serialize a command or a receipt into the preferences manifest.
export interface PreferenceProof {
  command: Intent
  receipt: Receipt
  snapshotId: string
}

// An in-flight writer must present the exact lease issued by its own Vault.
// Other callers on the same instance do not inherit that lease.
export interface StoreLease {
  scope: string
}

export interface JournalStorage {
  read<T>(name: string, empty: T): Promise<T>
  library(persistUpgrade?: boolean): Promise<Library>
  save<T>(name: string, obj: T, isCurrent?: () => Promise<boolean>, lease?: StoreLease): Promise<void>
  withStoreLock<T>(scope: string, work: (lease: StoreLease) => Promise<T>): Promise<T>
  storeFiles(): Promise<string[]>
  discardUnpublished(name: string, lease: StoreLease): Promise<void>
  validPreference(proof: PreferenceProof, mark: PreferenceStamp, profile: Profile): Promise<boolean>
}

export class StructuralSnapshot {
  snapshotId: string = ''
  sourceVersion: string = ''
  profileId: string = ''
  revision: string = ''
  routing: Routing
  ipv6: boolean
  dnsServers: string[]

  constructor(profile: Profile, library: Library) {
    this.profileId = profile.id
    this.revision = profile.info.revision
    this.routing = copy(profile.routing)
    this.ipv6 = library.ipv6
    this.dnsServers = library.dnsServers.slice()
  }
}

class StoredSource {
  template?: string
  schemaVersion: number = 2
  profileId: string
  sourceVersion: string
  text: string
  url: string

  constructor(snapshot: StructuralSnapshot, payload: Payload) {
    this.profileId = snapshot.profileId
    this.sourceVersion = snapshot.sourceVersion
    this.text = payload.text
    this.url = payload.url
    if (payload.template !== undefined) this.template = payload.template
  }
}

// A single inspection can feed a backup while validating both journal heads.
// Keep only requested sources, never across calls or in a Vault-wide cache.
class BackupSources {
  private wanted: Set<string> = new Set<string>()
  bodies: Map<string, Payload> = new Map<string, Payload>()
  private units: number = 0

  constructor(library: Library) {
    for (const rows of [library.profiles, library.previous]) {
      for (const p of rows) this.wanted.add(p.id + ':' + p.payloadKey)
    }
  }

  collect(key: string, body: Payload): void {
    if (!this.wanted.has(key)) return
    this.units += body.text.length + body.url.length + (body.template?.length || 0)
    if (this.units > 8 * 1024 * 1024) throw new Error('store')
    this.bodies.set(key, body)
  }
}

class SourceSelection {
  snapshot: StructuralSnapshot
  body?: Payload

  constructor(snapshot: StructuralSnapshot) {
    this.snapshot = copy(snapshot)
  }
}

export class InitialPreferences {
  snapshotId: string
  profileId: string
  mode: string
  picks: Record<string, string>

  constructor(snapshotId: string, profile: Profile) {
    this.snapshotId = snapshotId
    this.profileId = profile.id
    this.mode = profile.mode
    this.picks = copy(profile.picks)
  }
}

export class JournalManifest {
  schemaVersion: number = 2
  libraryVersion: number = 0
  manifestId: string = ''
  parentId: string = ''
  committedAt: number = 0
  library: Library
  saved: string[] = []
  previousSaved: string[] = []
  activeEpoch: string = ''
  activeSnapshotId: string = ''
  pendingSnapshotId: string = ''
  pendingInitial?: InitialPreferences
  lastVerifiedSnapshotId: string = ''
  retained: string[] = []
  snapshots: StructuralSnapshot[] = []
  preferences: PreferenceStamp[] = []

  constructor(library: Library) {
    this.library = copy(library)
  }
}

class CommitPointer {
  schemaVersion: number = 2
  manifestId: string
  libraryVersion: number
  parentId: string
  committedAt: number

  constructor(item: JournalManifest) {
    this.manifestId = item.manifestId
    this.libraryVersion = item.libraryVersion
    this.parentId = item.parentId
    this.committedAt = item.committedAt
  }
}

// Before publishing generation one, seal an explicit empty slot. It is
// replaced by generation two. A missing file must never mean "still empty".
class InitialSlot {
  schemaVersion: number = 2
  kind: string = 'initial'
  manifestId: string

  constructor(manifestId: string) {
    this.manifestId = manifestId
  }
}

export class JournalView {
  state: string = 'empty'
  current?: JournalManifest
  previous?: JournalManifest
  legacy?: Library
  initialManifestId: string = ''
}

export class JournalDraft {
  manifest: JournalManifest
  sources: StoredSource[] = []
  legacy?: Library

  constructor(manifest: JournalManifest) {
    this.manifest = manifest
  }
}

function copy<T>(input: T): T {
  return JSON.parse(JSON.stringify(input)) as T
}

function validId(value: string): boolean {
  return typeof value === 'string' && /^[a-f0-9]{32}$/.test(value)
}

function identical<T>(a: T, b: T): boolean {
  return JSON.stringify(a) === JSON.stringify(b)
}

const manifestFields = ['schemaVersion', 'libraryVersion', 'manifestId', 'parentId', 'committedAt', 'library',
  'saved', 'previousSaved', 'activeEpoch', 'activeSnapshotId', 'pendingSnapshotId', 'pendingInitial',
  'lastVerifiedSnapshotId', 'retained', 'snapshots', 'preferences']
const libraryFields = ['ipv6', 'dnsServers', 'profiles', 'selected', 'privacy', 'material', 'follow', 'appliedOp',
  'previous', 'history']
const profileFields = ['payloadKey', 'routing', 'id', 'name', 'autoName', 'manualName', 'source', 'updated',
  'usage', 'info', 'mode', 'pinned', 'note', 'favorites', 'picks']

function knownFields(value: Object, allowed: string[]): boolean {
  return !!value && typeof value === 'object' && !Array.isArray(value) &&
    Object.keys(value).every((key: string) => allowed.includes(key))
}

// A fresh legacy parser can return dictionary keys in a different order.
// Array order (including groups and members) is always significant.
function equivalent(a: Object, b: Object): boolean {
  if (a === b) return true
  if (!a || !b || typeof a !== 'object' || typeof b !== 'object' || Array.isArray(a) !== Array.isArray(b)) return false
  const left = a as Record<string, Object>
  const right = b as Record<string, Object>
  const keys = Object.keys(left)
  const present = new Set<string>(Object.keys(right))
  return keys.length === present.size && keys.every((k: string) => present.has(k) && equivalent(left[k], right[k]))
}

function validChoices(mode: string, picks: Record<string, string>): boolean {
  return ['rule', 'direct', 'global'].includes(mode) && !!picks && typeof picks === 'object' && !Array.isArray(picks) &&
    Object.keys(picks).every((name: string) => !!name && typeof picks[name] === 'string' && !!picks[name])
}

function checkedSource(source: StoredSource | undefined, snapshot: StructuralSnapshot): StoredSource {
  if (!source || !knownFields(source, ['schemaVersion', 'profileId', 'sourceVersion', 'text', 'url', 'template']) ||
    (source.template !== undefined && (source.url !== '' || typeof source.template !== 'string' ||
      !source.template || source.template.length > 262144 || source.template.includes('\u0000'))) || source.schemaVersion !== 2 || source.sourceVersion !== snapshot.sourceVersion ||
    source.profileId !== snapshot.profileId || !validId(source.sourceVersion) || !validId(source.profileId) ||
    typeof source.text !== 'string' || !source.text || source.text.length > 2097152 ||
    typeof source.url !== 'string' || source.url.length > 4096 ||
    (source.url && !/^https?:\/\/[a-zA-Z0-9.-]+(:\d+)?([/?][^\s#]*)?$/.test(source.url))) throw new Error('source')
  // ASCII bytes are already bounded by the code-unit guard above.
  if (!/[^\x00-\x7f]/.test(source.text)) return source
  let bytes = 0
  for (let i = 0; i < source.text.length; i++) {
    const code = source.text.charCodeAt(i)
    if (code < 0x80) bytes++
    else if (code < 0x800) bytes += 2
    else if (code >= 0xd800 && code < 0xe000) {
      const next = source.text.charCodeAt(++i)
      if (!(code <= 0xdbff && next >= 0xdc00 && next < 0xe000)) throw new Error('source')
      bytes += 4
    } else bytes += 3
    if (bytes > 2097152) throw new Error('size')
  }
  return source
}

function references(m: JournalManifest): Set<string> {
  const ids = new Set<string>(m.saved.concat(m.previousSaved, m.retained))
  for (const id of [m.pendingSnapshotId, m.activeSnapshotId, m.lastVerifiedSnapshotId]) {
    if (id !== '') ids.add(id)
  }
  return ids
}

function matches(snapshot: StructuralSnapshot, profile: Profile): boolean {
  return snapshot.profileId === profile.id && snapshot.revision === profile.info.revision &&
    snapshot.sourceVersion === profile.payloadKey && identical(snapshot.routing, profile.routing)
}

function validateManifest(m: JournalManifest): void {
  if (!knownFields(m, manifestFields) || m.schemaVersion !== 2 || !validId(m.manifestId) || !Number.isSafeInteger(m.libraryVersion) ||
    m.libraryVersion < 1 || !Number.isSafeInteger(m.committedAt) || m.committedAt < 1 ||
    (m.libraryVersion === 1 ? m.parentId !== '' : !validId(m.parentId) || m.parentId === m.manifestId) ||
    !Array.isArray(m.snapshots) || !Array.isArray(m.retained) || !Array.isArray(m.saved) ||
    !Array.isArray(m.previousSaved) || !Array.isArray(m.preferences)) throw new Error('manifest')
  if (m.activeSnapshotId ? !validId(m.activeEpoch) : m.activeEpoch !== '') throw new Error('epoch')
  const lib = m.library
  if (!knownFields(lib, libraryFields) || !Array.isArray(lib.profiles) || !Array.isArray(lib.previous) ||
    !Array.isArray(lib.dnsServers) || typeof lib.ipv6 !== 'boolean' ||
    lib.profiles.length !== m.saved.length || lib.previous.length !== m.previousSaved.length ||
    (lib.profiles.length ? !lib.profiles.some((p: Profile) => p.id === lib.selected) : lib.selected !== '')) {
    throw new Error('manifest')
  }
  const wanted = references(m)
  const snapshots = new Map<string, StructuralSnapshot>()
  for (const snap of m.snapshots) {
    if (!validId(snap.snapshotId) || !validId(snap.sourceVersion) || !validId(snap.profileId) ||
      !/^[a-f0-9]{64}$/.test(snap.revision) || !wanted.has(snap.snapshotId) || snapshots.has(snap.snapshotId) ||
      !Array.isArray(snap.dnsServers) || typeof snap.ipv6 !== 'boolean' || !snap.routing ||
      Object.keys(snap).length !== 7) throw new Error('snapshot')
    snapshots.set(snap.snapshotId, snap)
  }
  if (snapshots.size !== wanted.size) throw new Error('reference')
  const pending = m.pendingInitial
  if (m.pendingSnapshotId) {
    if (!pending || Object.keys(pending).length !== 4 || pending.snapshotId !== m.pendingSnapshotId ||
      pending.profileId !== snapshots.get(m.pendingSnapshotId)?.profileId ||
      !validChoices(pending.mode, pending.picks)) throw new Error('pending')
  } else if (pending) throw new Error('pending')
  for (const old of [false, true]) {
    const profiles = old ? lib.previous : lib.profiles
    const refs = old ? m.previousSaved : m.saved
    const seen = new Set<string>()
    for (let i = 0; i < profiles.length; i++) {
      const profile = profiles[i]
      const snap = snapshots.get(refs[i])
      if (!snap || !knownFields(profile, profileFields) || !validChoices(profile.mode, profile.picks) ||
        !matches(snap, profile) || seen.has(profile.id) ||
        (!old && (snap.ipv6 !== lib.ipv6 || !identical(snap.dnsServers, lib.dnsServers)))) throw new Error('reference')
      seen.add(profile.id)
    }
  }
  const fields = new Set<string>()
  for (const stamp of m.preferences) {
    const key = stamp.profileId + ':' + stamp.group
    if (Object.keys(stamp).length !== 7 || !validId(stamp.profileId) || !m.saved.includes(stamp.snapshotId) ||
      snapshots.get(stamp.snapshotId)?.profileId !== stamp.profileId ||
      typeof stamp.group !== 'string' || !Number.isSafeInteger(stamp.editedVersion) ||
      stamp.editedVersion < 1 || stamp.editedVersion > m.libraryVersion || fields.has(key) ||
      !Number.isSafeInteger(stamp.seq) || stamp.seq < 0 ||
      (stamp.seq === 0 ? stamp.epoch !== '' || stamp.op !== '' : !validId(stamp.epoch) || !validId(stamp.op))) {
      throw new Error('preference')
    }
    fields.add(key)
  }
}

export function incompatibleCatalog(names: string[]): boolean {
  return names.some((name: string) => {
    if (!/^v[0-9]+-/.test(name)) return false
    if (!name.startsWith('v2-')) return true
    if (name.endsWith('.part') || name.startsWith('v2-lock-')) return false
    return !/^v2-((source|manifest|release)-[a-f0-9]{32}|commit-[01]|query|admission)$/.test(name)
  })
}

export function validLegacy(lib: Library | undefined): boolean {
  return !!lib && knownFields(lib, libraryFields) && Array.isArray(lib.profiles) &&
    (lib.previous === undefined || Array.isArray(lib.previous)) &&
    lib.profiles.concat(lib.previous || []).every((p: Profile) => knownFields(p, profileFields))
}

// A failed live edit may retry this one field, without touching any other
// preference, selection, history, snapshot or device setting.
function checkProjection(current: JournalManifest, next: JournalManifest, mark: PreferenceStamp): void {
  const expected = copy(current)
  const index = expected.saved.indexOf(mark.snapshotId)
  const before = expected.library.profiles[index]
  const after = next.library.profiles[index]
  if (!before || !after || before.id !== mark.profileId || after.id !== mark.profileId) throw new Error('preference')
  if (mark.group) {
    Object.defineProperty(before.picks, mark.group, {
      value: after.picks[mark.group], writable: true, configurable: true, enumerable: true
    })
  } else before.mode = after.mode
  const slot = expected.preferences.findIndex((p: PreferenceStamp) =>
    p.profileId === mark.profileId && p.group === mark.group)
  if (slot < 0) expected.preferences.push(mark)
  else expected.preferences[slot] = mark
  expected.manifestId = next.manifestId
  expected.parentId = next.parentId
  expected.libraryVersion = next.libraryVersion
  expected.committedAt = next.committedAt
  if (!identical(expected, next)) throw new Error('preference')
}

function checkCatalog(old: JournalManifest, next: JournalManifest, ui: boolean, restored: boolean = false): void {
  const before = old.library
  const after = next.library
  if ((!ui && (before.privacy !== after.privacy || before.material !== after.material || before.follow !== after.follow ||
    before.appliedOp !== after.appliedOp || !identical(before.history, after.history))) ||
    !identical(old.retained, next.retained)) throw new Error('catalog')
  // Reusing a committed source cannot change what the parser observed.
  // A retained runtime-only snapshot without a catalog row is not enough
  // authority to reconstruct a profile (including its preferences).
  for (let i = 0; i < next.saved.length; i++) {
    const row = after.profiles[i]
    const uses = (snap: StructuralSnapshot): boolean =>
      snap.sourceVersion === row.payloadKey && snap.profileId === row.id
    if (!old.snapshots.some(uses)) continue
    const prior = before.profiles.concat(before.previous).find((p: Profile) =>
      p.id === row.id && p.payloadKey === row.payloadKey)
    if (!prior || !equivalent(prior.info, row.info)) throw new Error('catalog')
  }
  for (let i = 0; i < next.previousSaved.length; i++) {
    const ref = next.previousSaved[i]
    if (restored && !old.snapshots.some((s: StructuralSnapshot) => s.snapshotId === ref)) continue
    const saved = before.profiles[old.saved.indexOf(ref)]
    const historical = before.previous[old.previousSaved.indexOf(ref)]
    if (!identical(saved, after.previous[i]) && !identical(historical, after.previous[i])) throw new Error('history')
  }
}

function checkPreferenceEdits(old: JournalManifest, next: JournalManifest, liveUi: boolean): void {
  for (const mark of next.preferences) {
    const previous = old.preferences.find((p: PreferenceStamp) =>
      p.snapshotId === mark.snapshotId && p.group === mark.group)
    if (previous && identical(mark, previous)) continue
    if (mark.group) {
      const row = next.library.profiles[next.saved.indexOf(mark.snapshotId)]
      const target = mark.group === 'GLOBAL' ? row.info.globalGroup :
        row.info.groups.find((g: Group) => g.name === mark.group)
      if (!target || target.kind !== 'select' || !target.nodes.includes(row.picks[mark.group])) {
        throw new Error('preference')
      }
    }
    if (mark.editedVersion !== next.libraryVersion ||
      (mark.seq === 0 ? mark.snapshotId === next.activeSnapshotId :
        !(liveUi && !next.activeEpoch) && (mark.epoch !== next.activeEpoch || mark.snapshotId !== next.activeSnapshotId))) throw new Error('preference')
  }
  for (let i = 0; i < next.saved.length; i++) {
    const id = next.saved[i]
    const prior = old.saved.indexOf(id)
    const historical = old.previousSaved.indexOf(id)
    if (prior === -1 && historical === -1) {
      if (old.snapshots.some((s: StructuralSnapshot) => s.snapshotId === id)) throw new Error('preference')
      continue
    }
    const before = prior === -1 ? old.library.previous[historical] : old.library.profiles[prior]
    const after = next.library.profiles[i]
    const changed = new Set<string>()
    if (before.mode !== after.mode) changed.add('')
    for (const group of Object.keys(before.picks).concat(Object.keys(after.picks))) {
      if (before.picks[group] !== after.picks[group]) changed.add(group)
    }
    for (const mark of next.preferences) {
      if (mark.snapshotId === id && mark.editedVersion === next.libraryVersion) changed.delete(mark.group)
    }
    if (changed.size) throw new Error('preference')
  }
  for (const mark of old.preferences) {
    if (!next.saved.includes(mark.snapshotId)) continue
    const after = next.preferences.find((p: PreferenceStamp) =>
      p.snapshotId === mark.snapshotId && p.group === mark.group)
    if (!after || (after.editedVersion !== next.libraryVersion && !identical(after, mark)) ||
      (after.epoch && after.epoch === mark.epoch && !identical(after, mark) && after.seq <= mark.seq)) {
      throw new Error('preference')
    }
  }
}

interface BackupSnapshot {
  library: Library
  bodies: Map<string, Payload>
}

export interface CatalogCopy {
  slot: string
  id: string
  at: number
  library: Library
  bodies: Payload[]
}

export interface HistoryEntry {
  token: string
  version: number
  updated: number
  nodes: number
  rules: number
  verified: boolean
  skipCount?: number
  demo: boolean
}

export class CommitJournal {
  private readonly store: JournalStorage
  private readonly makeId: () => string

  constructor(store: JournalStorage, makeId: () => string) {
    this.store = store
    this.makeId = makeId
  }

  private newId(): string {
    const value = this.makeId()
    if (!validId(value)) throw new Error('identity')
    return value
  }

  async payload(profile: Profile): Promise<Payload> {
    const view = await this.read()
    if (view.state === 'readonly') throw new Error('readonly')
    if (!view.current) {
      const body = await this.store.read<Payload | undefined>('item-' + (profile.payloadKey || profile.id) + '-' +
        profile.info.revision, undefined)
      if (!body) throw new Error('source')
      return body
    }
    const snap = view.current.snapshots.find((s: StructuralSnapshot) => matches(s, profile))
    if (!snap) throw new Error('source')
    return this.load(snap)
  }

  async update(view: JournalView, data: Library, profile: Profile | undefined, body: Payload | undefined,
    proof: PreferenceProof | undefined, isCurrent: () => Promise<boolean>,
    beforePublish?: (staged: Library) => Promise<void>): Promise<Library> {
    const old = view.current
    const draft = this.draft(data, view)
    const next = draft.manifest
    if (profile && body) {
      const i = data.profiles.findIndex((p: Profile) => p.id === profile.id)
      if (i < 0 || !identical(data.profiles[i], profile)) throw new Error('source')
      if (!next.saved[i]) this.stage(draft, profile, body)
      else {
        const previous = await this.payload(profile)
        if (previous.url !== body.url || previous.text !== body.text || previous.template !== body.template) this.stage(draft, profile, body)
      }
    } else if (profile || body) throw new Error('source')
    for (let i = 0; i < next.saved.length; i++) {
      const row = next.library.profiles[i]
      const snap = next.snapshots.find((s: StructuralSnapshot) => s.snapshotId === next.saved[i])
      if (!snap) throw new Error('source')
      if (snap.ipv6 !== data.ipv6 || !identical(snap.dnsServers, data.dnsServers)) {
        this.rebind(draft, row, snap.snapshotId)
      }
      if (!old) continue
      const before = old.library.profiles[old.saved.indexOf(next.saved[i])]
      if (!before) continue
      const changes = Object.keys(row.picks).filter((g: string) => before.picks[g] !== row.picks[g])
      if (before.mode !== row.mode) changes.push('')
      if (proof && proof.command.id === row.id && !changes.length) changes.push(proof.command.group || '')
      for (const group of changes) {
        const mark: PreferenceStamp = {
          profileId: row.id, snapshotId: next.saved[i], group: group, editedVersion: old.libraryVersion + 1,
          epoch: proof?.command.epoch || '', op: proof?.command.op || '', seq: proof?.command.seq || 0
        }
        const prior = next.preferences.findIndex((p: PreferenceStamp) => p.profileId === row.id && p.group === group)
        if (prior < 0) next.preferences.push(mark)
        else next.preferences[prior] = mark
      }
    }
    if (old && old.library.appliedOp !== data.appliedOp && !proof) throw new Error('preference')
    if (beforePublish) await beforePublish(copy(next.library))
    const saved = await this.publish(old?.libraryVersion || 0, this.freeze(draft), isCurrent, false, proof, true)
    const seen = await this.read()
    if (!seen.current || seen.state !== 'ready' || seen.current.manifestId !== saved.current?.manifestId) {
      throw new Error('expired')
    }
    return seen.current.library
  }

  // Only a complete archive may introduce a newly staged previous version.
  async restoreCopy(view: JournalView, archive: CatalogCopy, current: () => Promise<boolean>): Promise<Library> {
    const old = view.current
    const portable = archive.slot === 'transfer'
    if (!validId(archive.id) || (old ? view.state !== 'ready' || !!old.activeEpoch ||
      !!old.pendingSnapshotId || old.retained.length > 0 : !portable || view.state !== 'empty')) throw new Error('expired')
    if (!portable && (!['manual', 'manualA', 'manualB', 'restart', 'undo', 'kernel'].includes(archive.slot) ||
      !identical(archive, await this.store.read<CatalogCopy | undefined>('catalog-' + archive.slot, undefined)))) {
      throw new Error('expired')
    }
    const draft = this.draft(archive.library, view)
    const lib = draft.manifest.library
    lib.appliedOp = old?.library.appliedOp || ''
    const rows = lib.profiles.concat(lib.previous)
    if (rows.length !== archive.bodies.length) throw new Error('source')
    for (let i = 0; i < rows.length; i++) this.stage(draft, rows[i], archive.bodies[i], i >= lib.profiles.length)
    const result = await this.publish(old?.libraryVersion || 0, this.freeze(draft), current, false, undefined, true, true)
    const seen = await this.read()
    if (seen.state !== 'ready' || !seen.current || seen.current.manifestId !== result.current?.manifestId) {
      throw new Error('expired')
    }
    return seen.current.library
  }

  async source(snapshot: StructuralSnapshot): Promise<Payload> {
    if (!validId(snapshot.sourceVersion) || !validId(snapshot.snapshotId) || !validId(snapshot.profileId)) {
      throw new Error('source')
    }
    const request = new SourceSelection(snapshot)
    const view = await this.inspect(request)
    const owns = (m: JournalManifest): boolean => m.snapshots.some((s: StructuralSnapshot) => identical(s, request.snapshot))
    if (!request.body || !view.current || (!owns(view.current) && (!view.previous || !owns(view.previous)))) {
      throw new Error('source')
    }
    return request.body
  }

  private async load(snapshot: StructuralSnapshot): Promise<Payload> {
    if (!validId(snapshot.sourceVersion)) throw new Error('source')
    const source = checkedSource(await this.store.read<StoredSource | undefined>(
      'v2-source-' + snapshot.sourceVersion, undefined), snapshot)
    return source.template ? { text: source.text, url: source.url, template: source.template } :
      { text: source.text, url: source.url }
  }

  private async verify(item: JournalManifest, checked: Set<string>, request?: SourceSelection,
    backup?: BackupSources): Promise<void> {
    validateManifest(item)
    for (const snapshot of item.snapshots) {
      const key = snapshot.profileId + ':' + snapshot.sourceVersion
      if (checked.has(key)) continue
      const body = await this.load(snapshot)
      if (backup) backup.collect(key, body)
      if (request && request.snapshot.profileId === snapshot.profileId &&
        request.snapshot.sourceVersion === snapshot.sourceVersion) request.body = body
      checked.add(key)
    }
  }

  // A rejected read is damage, distinct from a missing slot. Capture it
  // immediately so neither order of completion can leave a rejected promise.
  private async readHead(slot: number): Promise<CommitPointer | undefined | null> {
    try {
      return await this.store.read<CommitPointer | undefined>('v2-commit-' + slot, undefined)
    } catch {
      return null
    }
  }

  private async slot(slot: number, checked: Set<string>, view: JournalView,
    request?: SourceSelection, backup?: BackupSources,
    pending?: Promise<CommitPointer | undefined | null>): Promise<JournalManifest | undefined> {
    const head = pending ? await pending : await this.store.read<CommitPointer | undefined>('v2-commit-' + slot, undefined)
    if (head === undefined) return undefined
    if (slot === 0 && head && validId(head.manifestId) && identical<Object>(head, new InitialSlot(head.manifestId))) {
      view.initialManifestId = head.manifestId
      return undefined
    }
    if (!head || head.schemaVersion !== 2 || !validId(head.manifestId) || head.libraryVersion % 2 !== slot) {
      throw new Error('commit')
    }
    const item = await this.store.read<JournalManifest | undefined>('v2-manifest-' + head.manifestId, undefined)
    if (!item || !identical(head, new CommitPointer(item))) throw new Error('commit')
    await this.verify(item, checked, request, backup)
    return item
  }

  // Without either head, a first-generation migration may have been
  // interrupted before publication. A later manifest proves the old catalog
  // can no longer be assumed current, even if it still decrypts correctly.
  private async migrationOnly(names: string[]): Promise<boolean> {
    for (const name of names) {
      if (!name.startsWith('v2-manifest-') || name.endsWith('.part')) continue
      if (!/^v2-manifest-[a-f0-9]{32}$/.test(name)) return false
      const m = await this.store.read<JournalManifest | undefined>(name, undefined)
      if (!m || m.libraryVersion !== 1 || m.parentId || name !== 'v2-manifest-' + m.manifestId) return false
      validateManifest(m)
    }
    return true
  }

  async historicalManifest(name: string): Promise<JournalManifest> {
    if (!/^v2-manifest-[a-f0-9]{32}$/.test(name)) throw new Error('manifest')
    const item = await this.store.read<JournalManifest | undefined>(name, undefined)
    if (!item || name !== 'v2-manifest-' + item.manifestId) throw new Error('manifest')
    validateManifest(item)
    return item
  }

  async historicalSource(m: JournalManifest, p: Profile): Promise<Payload> {
    const snapshot = m.snapshots.find((s: StructuralSnapshot) => matches(s, p))
    if (!snapshot) throw new Error('source')
    return this.load(snapshot)
  }

  read(): Promise<JournalView> {
    return this.inspect()
  }

  // Read the catalog selected by the committed journal pointer. A damaged
  // journal is surfaced as readonly instead of falling back to legacy data.
  async committedLibrary(): Promise<Library | undefined> {
    const view = await this.inspect()
    if (view.state === 'readonly') throw new Error('readonly')
    return view.state === 'ready' && view.current ? copy(view.current.library) : undefined
  }

  async backupSnapshot(baseline: Library, expected: string): Promise<BackupSnapshot> {
    const backup = new BackupSources(baseline)
    const view = await this.inspect(undefined, backup)
    if (!view.current || view.state !== 'ready' || JSON.stringify(view.current.library) !== expected) {
      throw new Error('expired')
    }
    // inspect materializes a fresh manifest. Only its library and selected
    // sources escape, so the caller need not reparse the serialized baseline.
    return { library: view.current.library, bodies: backup.bodies }
  }

  // Only cold readers prefetch the second small pointer. Keep the existing
  // manifest order, source deduplication, directory check and writer protocol.
  readForOpen(): Promise<JournalView> {
    return this.inspect(undefined, undefined, this.readHead(1))
  }

  private async inspect(request?: SourceSelection, backup?: BackupSources,
    second?: Promise<CommitPointer | undefined | null>): Promise<JournalView> {
    const view = new JournalView()
    const checked = new Set<string>()
    const valid: JournalManifest[] = []
    let damaged = false
    for (const i of [0, 1]) {
      try {
        const item = await this.slot(i, checked, view, request, backup, i === 1 ? second : undefined)
        if (item) valid.push(item)
      } catch { damaged = true }
    }
    let names: string[] = []
    try {
      names = await this.store.storeFiles()
      if (incompatibleCatalog(names)) damaged = true
      if (valid.length && names.includes('library') &&
        !validLegacy(await this.store.read<Library | undefined>('library', undefined))) damaged = true
    } catch { damaged = true }
    if (!valid.length) {
      // This protocol persists the initial slot before any source or manifest.
      // A stable object without either slot proves the index was lost.
      const unindexed = !view.initialManifestId &&
        names.some((name: string) => /^v2-(source|manifest)-[a-f0-9]{32}$/.test(name))
      if (damaged || unindexed || names.includes('v2-commit-1') ||
        names.includes('v2-commit-0') !== !!view.initialManifestId) {
        view.state = 'readonly'
      } else if (names.includes('library')) {
        try {
          const old = await this.store.read<Library | undefined>('library', undefined)
          if (validLegacy(old) && await this.migrationOnly(names)) {
            view.state = 'legacy'
            view.legacy = old
          } else view.state = 'readonly'
        } catch { view.state = 'readonly' }
      } else if (names.some((n: string) => /^(item-|v2-source-|v2-manifest-)/.test(n))) view.state = 'readonly'
      return view
    }
    valid.sort((a: JournalManifest, b: JournalManifest) => b.libraryVersion - a.libraryVersion)
    const current = valid[0]
    const previous = valid[1]
    if (previous && (current.parentId !== previous.manifestId || current.libraryVersion !== previous.libraryVersion + 1)) {
      view.state = 'readonly'
      return view
    }
    view.current = current
    if (previous) view.previous = previous
    const first = current.libraryVersion === 1 && view.initialManifestId === current.manifestId
    view.state = damaged || (!previous && !first) ? 'readonly' : 'ready'
    return view
  }

  draft(library: Library, view: JournalView): JournalDraft {
    if (view.state === 'readonly') throw new Error('readonly')
    const old = view.current
    const item = old ? copy(old) : new JournalManifest(library)
    if (old) item.library = copy(library)
    const match = (profile: Profile, previous: boolean): string => {
      if (!old) return ''
      const list = previous ? old.library.previous : old.library.profiles
      const ids = previous ? old.previousSaved : old.saved
      const linked = ids[list.findIndex((p: Profile) => p.id === profile.id)]
      const prior = item.snapshots.find((s: StructuralSnapshot) => s.snapshotId === linked)
      if (prior && matches(prior, profile)) return linked
      return item.snapshots.find((s: StructuralSnapshot) => matches(s, profile) &&
        (previous || (s.ipv6 === item.library.ipv6 && identical(s.dnsServers, item.library.dnsServers))))?.snapshotId || ''
    }
    item.saved = item.library.profiles.map((p: Profile) => match(p, false))
    item.previousSaved = item.library.previous.map((p: Profile) => match(p, true))
    const draft = new JournalDraft(item)
    if (view.state === 'legacy' && view.legacy) draft.legacy = copy(view.legacy)
    return draft
  }

  stage(draft: JournalDraft, profile: Profile, payload: Payload, previous: boolean = false): StructuralSnapshot {
    return this.bind(draft, profile, this.newId(), previous, payload)
  }

  rebind(draft: JournalDraft, profile: Profile, priorId: string): StructuralSnapshot {
    const prior = draft.manifest.snapshots.find((s: StructuralSnapshot) => s.snapshotId === priorId)
    if (!prior || prior.profileId !== profile.id || prior.revision !== profile.info.revision ||
      !identical(prior.routing, profile.routing)) throw new Error('reference')
    return this.bind(draft, profile, prior.sourceVersion, false)
  }

  private bind(draft: JournalDraft, profile: Profile, source: string, previous: boolean,
    payload?: Payload): StructuralSnapshot {
    const m = draft.manifest
    const items = previous ? m.library.previous : m.library.profiles
    const refs = previous ? m.previousSaved : m.saved
    const i = items.findIndex((p: Profile) => p.id === profile.id && p.info.revision === profile.info.revision)
    if (i < 0 || !validId(profile.id)) throw new Error('reference')
    const snapshot = new StructuralSnapshot(items[i], m.library)
    snapshot.snapshotId = this.newId()
    snapshot.sourceVersion = source
    if (m.snapshots.some((s: StructuralSnapshot) => s.snapshotId === snapshot.snapshotId)) throw new Error('identity')
    if (payload) draft.sources.push(checkedSource(new StoredSource(snapshot, payload), snapshot))
    items[i].payloadKey = source
    refs[i] = snapshot.snapshotId
    m.snapshots.push(snapshot)
    return snapshot
  }

  private async verifyMigration(next: JournalManifest, sources: StoredSource[], baseline: Library): Promise<void> {
    const old = await this.store.read<Library | undefined>('library', undefined)
    if (!old || !validLegacy(old) || !identical(old, baseline) || next.library.selected !== old.selected ||
      next.library.ipv6 !== old.ipv6 || !identical(next.library.dnsServers, old.dnsServers || []) ||
      next.library.privacy !== old.privacy || next.library.appliedOp !== old.appliedOp ||
      next.library.material !== old.material || next.library.follow !== old.follow ||
      !identical(next.library.history, old.history)) {
      throw new Error('migration')
    }
    const hydrated = await this.store.library(false)
    for (const previous of [false, true]) {
      const before = previous ? old.previous || [] : old.profiles
      const after = previous ? next.library.previous : next.library.profiles
      const expected = previous ? hydrated.previous : hydrated.profiles
      if (before.length !== after.length || expected.length !== after.length) throw new Error('migration')
      for (let i = 0; i < before.length; i++) {
        const p = before[i]
        const q = after[i]
        const canonical = expected[i]
        if (canonical.id !== q.id || canonical.name !== q.name || canonical.manualName !== q.manualName ||
          canonical.autoName !== q.autoName || !equivalent(canonical.info, q.info) ||
          !equivalent(canonical.routing, q.routing)) throw new Error('migration')
        const legacyKey = p.payloadKey || p.id
        const candidate = sources.find((s: StoredSource) => s.sourceVersion === q.payloadKey && s.profileId === q.id)
        if (!candidate || !validId(legacyKey) || p.id !== q.id || p.info.revision !== q.info.revision ||
          p.source !== q.source || p.mode !== q.mode || !identical(p.picks, q.picks) ||
          p.updated !== q.updated || p.note !== q.note || p.pinned !== q.pinned || p.usage !== q.usage ||
          !identical(p.favorites, q.favorites) ||
          ((p.source !== '订阅' || p.manualName !== undefined) &&
            (p.name !== q.name || p.manualName !== q.manualName || p.autoName !== q.autoName)) ||
          (p.routing && !identical(p.routing, q.routing))) throw new Error('migration')
        const file = 'item-' + legacyKey + '-' + p.info.revision
        const body = await this.store.read<Payload | undefined>(file, undefined)
        if (!body || candidate.text !== body.text || candidate.url !== body.url || candidate.template !== body.template) throw new Error('migration')
      }
    }
  }

  private freeze(draft: JournalDraft): JournalDraft {
    const frozen = new JournalDraft(copy(draft.manifest))
    frozen.sources = draft.sources.map((s: StoredSource) => Object.assign({}, s) as StoredSource)
    if (draft.legacy) frozen.legacy = copy(draft.legacy)
    return frozen
  }

  async prepareReplacement(expectedVersion: number, draft: JournalDraft, target: string,
    preflight: (snapshot: StructuralSnapshot, payload: Payload, profile: Profile) => Promise<string>,
    isCurrent: () => Promise<boolean>): Promise<JournalView> {
    const frozen = this.freeze(draft)
    const next = frozen.manifest
    const index = next.saved.indexOf(target)
    const item = next.snapshots.find((s: StructuralSnapshot) => s.snapshotId === target)
    const profile = next.library.profiles[index]
    if (!item || !profile || !matches(item, profile) || next.libraryVersion !== expectedVersion ||
      !next.activeSnapshotId || next.activeSnapshotId === target || next.pendingSnapshotId ||
      profile.id !== next.library.selected || !await isCurrent()) throw new Error('expired')
    const staged = frozen.sources.find((s: StoredSource) => s.sourceVersion === item.sourceVersion)
    const request = new SourceSelection(item)
    const origin = await this.inspect(request)
    const current = origin.current
    if (origin.state !== 'ready' || !current || current.libraryVersion !== expectedVersion ||
      current.manifestId !== next.manifestId || current.activeEpoch !== next.activeEpoch ||
      current.activeSnapshotId !== next.activeSnapshotId || current.pendingSnapshotId) throw new Error('expired')
    checkCatalog(current, next, false)
    const authorized = current.snapshots.some((s: StructuralSnapshot) => s.profileId === item.profileId &&
      s.sourceVersion === item.sourceVersion && s.revision === item.revision && identical(s.routing, item.routing))
    const body = staged ? checkedSource(staged, item) : authorized ? request.body : undefined
    if (!body) throw new Error('source')
    const payload: Payload = body.template ? { text: body.text, url: body.url, template: body.template } :
      { text: body.text, url: body.url }
    const revision = await preflight(copy(item), payload, copy(profile))
    if (revision !== item.revision) throw new Error('revision')
    next.pendingSnapshotId = target
    next.pendingInitial = new InitialPreferences(target, profile)
    const saved = await this.publish(expectedVersion, frozen, isCurrent, true)
    const seen = await this.read()
    if (seen.state !== 'ready' || !seen.current || seen.current.manifestId !== saved.current?.manifestId ||
      seen.current.pendingSnapshotId !== target || !identical(seen.current.pendingInitial, next.pendingInitial) ||
      !await isCurrent()) throw new Error('expired')
    return seen
  }

  commit(expectedVersion: number, draft: JournalDraft, isCurrent: () => Promise<boolean>): Promise<JournalView> {
    return this.publish(expectedVersion, this.freeze(draft), isCurrent, false)
  }

  commitPreference(expectedVersion: number, draft: JournalDraft, proof: PreferenceProof,
    isCurrent: () => Promise<boolean>): Promise<JournalView> {
    return this.publish(expectedVersion, this.freeze(draft), isCurrent, false, copy(proof))
  }

  private async publishPointer(lease: StoreLease, head: CommitPointer, current: () => Promise<boolean>): Promise<void> {
    const name = 'v2-commit-' + (head.libraryVersion % 2)
    await this.store.save(name, head, current, lease)
    const seen = await this.store.read<CommitPointer | undefined>(name, undefined)
    if (!seen || !identical(seen, head)) throw new Error('commit')
  }

  private async verifyInitialSlot(manifestId: string): Promise<void> {
    const marker = await this.store.read<InitialSlot | undefined>('v2-commit-0', undefined)
    if (!marker || !identical(marker, new InitialSlot(manifestId))) throw new Error('commit')
  }

  // Isolated V2 adapter. The extension must use the same receipt writer lock
  // before this can be promoted. Stop invalidates isCurrent before queuing.
  private async publishPreference(lease: StoreLease, head: CommitPointer, proof: PreferenceProof, mark: PreferenceStamp, profile: Profile,
    current: () => Promise<boolean>): Promise<void> {
    const valid = async (): Promise<boolean> => await this.store.validPreference(proof, mark, profile) && await current()
    await this.store.withStoreLock<void>('session', async () => {
      await this.store.withStoreLock<void>('release', async () => {
        await this.store.withStoreLock<void>('receipt', async () => {
          if (!await valid()) throw new Error('expired')
          await this.publishPointer(lease, head, valid)
          if (!await valid()) throw new Error('expired')
        })
      })
    })
  }

  // Only files created by this writer can be retracted, and only while it
  // still owns the journal. A failed rename/fsync can already be visible.
  private async retract(lease: StoreLease, prior: JournalView, draft: JournalDraft, staged: string[]): Promise<void> {
    if (!staged.length) return
    const removable: string[] = []
    for (const name of staged) {
      const value = await this.store.read<Object | undefined>(name, undefined)
      if (value === undefined) continue
      const source = draft.sources.find((s: StoredSource) => 'v2-source-' + s.sourceVersion === name)
      if (source) {
        const found = value as StoredSource
        if (Object.keys(found).length !== 5 || found.schemaVersion !== 2 || found.profileId !== source.profileId ||
          found.sourceVersion !== source.sourceVersion || found.url !== source.url || found.text !== source.text ||
          found.template !== source.template) return
      } else if (name !== 'v2-manifest-' + draft.manifest.manifestId ||
        !identical(value as JournalManifest, draft.manifest)) return
      removable.push(name)
    }
    if (!removable.length) return
    for (const slot of [0, 1]) {
      const head = await this.store.read<CommitPointer | undefined>('v2-commit-' + slot, undefined)
      const old = prior.current && prior.current.libraryVersion % 2 === slot ? prior.current : prior.previous
      if (slot === 0 && !old && prior.initialManifestId && head &&
        identical<Object>(head, new InitialSlot(prior.initialManifestId))) continue
      if (old ? !head || !identical(head, new CommitPointer(old)) : head !== undefined) return
    }
    for (const name of removable.reverse()) await this.store.discardUnpublished(name, lease)
  }

  private async publish(expectedVersion: number, draft: JournalDraft, isCurrent: () => Promise<boolean>,
    prepared: boolean, proof?: PreferenceProof, ui: boolean = false, restored: boolean = false): Promise<JournalView> {
    const next = draft.manifest
    const legacy = draft.legacy
    const sources = draft.sources
    return this.store.withStoreLock<JournalView>('journal', async (lease: StoreLease) => {
      const prior = await this.read()
      const current = prior.current
      if (prior.state === 'readonly' || (prior.state === 'legacy') !== !!legacy) throw new Error('readonly')
      if (expectedVersion !== (current?.libraryVersion || 0) || next.libraryVersion !== expectedVersion ||
        next.manifestId !== (current?.manifestId || '') || !await isCurrent()) throw new Error('expired')
      if (prepared && (!current || current.pendingSnapshotId || current.activeEpoch !== next.activeEpoch ||
        current.activeSnapshotId !== next.activeSnapshotId)) {
        throw new Error('expired')
      }
      if (!prepared && (next.pendingSnapshotId !== (current?.pendingSnapshotId || '') ||
        !identical(next.pendingInitial, current?.pendingInitial))) throw new Error('pending')
      // First publication is a verified copy of the old catalog. Blank
      // installs and runtime activation require separate authority.
      if (!current && ((!legacy && (!ui || prior.state !== 'empty' || (!restored && (next.previousSaved.length > 0 || next.saved.length > 1)))) || next.activeEpoch || next.activeSnapshotId || next.lastVerifiedSnapshotId ||
        next.retained.length || next.preferences.length)) throw new Error('migration')
      next.parentId = next.manifestId
      next.manifestId = this.newId()
      next.libraryVersion++
      next.committedAt = Date.now()
      const keep = references(next)
      next.snapshots = next.snapshots.filter((s: StructuralSnapshot) => keep.has(s.snapshotId))
      next.preferences = next.preferences.filter((p: PreferenceStamp) => next.saved.includes(p.snapshotId))
      validateManifest(next)
      // Ordinary save and preflight have no authority to claim a handover.
      // A future M03/M06 verified transition needs its own evidence-bound API.
      if (current && (current.activeEpoch !== next.activeEpoch || current.activeSnapshotId !== next.activeSnapshotId ||
        current.lastVerifiedSnapshotId !== next.lastVerifiedSnapshotId)) throw new Error('session')
      if (current) checkPreferenceEdits(current, next, ui && !!proof)
      const live = next.preferences.filter((p: PreferenceStamp) => p.seq > 0 && p.editedVersion === next.libraryVersion)
      if (live.length !== (proof ? 1 : 0) || (proof && (!current || legacy || prepared || sources.length))) {
        throw new Error('preference')
      }
      if (proof && current) {
        const expected = copy(current)
        if (ui && next.library.appliedOp === proof.command.op) expected.library.appliedOp = proof.command.op
        checkProjection(expected, next, live[0])
      }
      if (current) checkCatalog(current, next, ui, restored)
      if (legacy) await this.verifyMigration(next, sources, legacy)
      const existing = current?.snapshots || []
      for (const snapshot of next.snapshots) {
        const old = existing.find((s: StructuralSnapshot) => s.snapshotId === snapshot.snapshotId)
        if (old && !identical(old, snapshot)) throw new Error('snapshot')
        if (old || sources.some((s: StoredSource) => s.sourceVersion === snapshot.sourceVersion &&
          s.profileId === snapshot.profileId)) continue
        // A DNS/IPv6-only rebind can reuse a committed source. A loose
        // encrypted file with a matching profile ID is not a committed source.
        if (!existing.some((s: StructuralSnapshot) => s.sourceVersion === snapshot.sourceVersion &&
          s.profileId === snapshot.profileId && s.revision === snapshot.revision &&
          identical(s.routing, snapshot.routing) &&
          (s.ipv6 !== snapshot.ipv6 || !identical(s.dnsServers, snapshot.dnsServers)))) throw new Error('reference')
      }
      const names = new Set<string>(await this.store.storeFiles())
      const staged: string[] = []
      try {
        if (!current) {
          await this.store.save('v2-commit-0', new InitialSlot(next.manifestId), isCurrent, lease)
          await this.verifyInitialSlot(next.manifestId)
          prior.initialManifestId = next.manifestId
        }
        for (const source of sources) {
          const snapshot = next.snapshots.find((s: StructuralSnapshot) => s.sourceVersion === source.sourceVersion)
          const name = 'v2-source-' + source.sourceVersion
          if (!snapshot || names.has(name)) throw new Error('source')
          names.add(name)
          const value = checkedSource(source, snapshot)
          staged.push(name)
          await this.store.save(name, value, undefined, lease)
          const loaded = await this.load(snapshot)
          if (loaded.text !== source.text || loaded.template !== source.template || loaded.url !== source.url) throw new Error('source')
        }
        const name = 'v2-manifest-' + next.manifestId
        if (names.has(name)) throw new Error('identity')
        staged.push(name)
        await this.store.save(name, next, undefined, lease)
        const candidate = await this.store.read<JournalManifest | undefined>(name, undefined)
        if (!candidate || !identical(candidate, next)) throw new Error('manifest')
        await this.verify(candidate, new Set<string>())
        const head = new CommitPointer(next)
        if (proof) {
          const profile = next.library.profiles[next.saved.indexOf(live[0].snapshotId)]
          await this.publishPreference(lease, head, proof, live[0], profile, isCurrent)
        } else if (restored) {
          // Keep a competing session start out of the final check and pointer rename.
          await this.store.withStoreLock<void>('session', async () => {
            await this.publishPointer(lease, head, async () => {
              if (!current) await this.verifyInitialSlot(next.manifestId)
              return isCurrent()
            })
          })
        } else {
          await this.publishPointer(lease, head, async () => {
            if (!current) await this.verifyInitialSlot(next.manifestId)
            if (legacy) await this.verifyMigration(next, sources, legacy)
            return isCurrent()
          })
        }
        const result = new JournalView()
        result.current = candidate
        if (!current) result.initialManifestId = next.manifestId
        result.previous = current
        result.state = 'ready'
        return result
      } catch (error) {
        try { await this.retract(lease, prior, draft, staged) } catch {}
        throw error
      }
    })
  }
}
