import type { Profile, Group } from '../domain/State'
import type { JournalDraft, JournalManifest, StructuralSnapshot, PreferenceStamp } from './CommitJournal'

export class PreferenceEdit implements PreferenceStamp {
  profileId: string = ''
  snapshotId: string = ''
  group: string = ''
  editedVersion: number = 0
  epoch: string = ''
  seq: number = 0
  op: string = ''
  value: string = ''
}

class PendingEdit {
  change: PreferenceEdit
  lastSeen: number = 0
  confirmed: boolean = false

  constructor(change: PreferenceEdit) {
    this.change = Object.assign(new PreferenceEdit(), change)
  }
}

function stamp(m: JournalManifest, id: string, group: string): PreferenceStamp | undefined {
  return m.preferences.find((f: PreferenceStamp) => f.profileId === id && f.group === group)
}

function matches(a: PreferenceEdit, b: PreferenceEdit): boolean {
  return a.profileId === b.profileId && a.snapshotId === b.snapshotId && a.group === b.group && a.value === b.value &&
    a.editedVersion === b.editedVersion && a.epoch === b.epoch && a.seq === b.seq && a.op === b.op
}

function validMember(profile: Profile, group: string, value: string): boolean {
  if (!group) return ['rule', 'global', 'direct'].includes(value)
  const target = group === 'GLOBAL' ? profile.info.globalGroup :
    profile.info.groups.find((g: Group) => g.name === group)
  return !!target && target.kind === 'select' && target.nodes.includes(value)
}

function apply(draft: JournalDraft, change: PreferenceEdit): boolean {
  const m = draft.manifest
  const index = m.library.profiles.findIndex((p: Profile) => p.id === change.profileId)
  if (index < 0 || m.saved[index] !== change.snapshotId) return false
  const profile = m.library.profiles[index]
  const latest = stamp(m, profile.id, change.group)
  if ((latest?.editedVersion || 0) !== change.editedVersion || !validMember(profile, change.group, change.value) ||
    (latest && latest.epoch === change.epoch && change.seq > 0 && latest.seq >= change.seq)) return false
  const next: PreferenceStamp = {
    profileId: profile.id,
    snapshotId: change.snapshotId,
    editedVersion: m.libraryVersion + 1,
    group: change.group,
    epoch: change.epoch,
    seq: change.seq,
    op: change.op
  }
  if (change.group) {
    Object.defineProperty(profile.picks, change.group, {
      value: change.value, writable: true, configurable: true, enumerable: true
    })
  } else profile.mode = change.value
  if (latest) m.preferences[m.preferences.indexOf(latest)] = next
  else m.preferences.push(next)
  return true
}

export function editPreset(draft: JournalDraft, profileId: string, group: string, value: string,
  expectedFieldVersion: number): boolean {
  const m = draft.manifest
  const index = m.library.profiles.findIndex((p: Profile) => p.id === profileId)
  if (index < 0 || !m.saved[index] || m.saved[index] === m.activeSnapshotId) return false
  const change = new PreferenceEdit()
  change.profileId = profileId
  change.snapshotId = m.saved[index]
  change.group = group
  change.value = value
  change.editedVersion = expectedFieldVersion
  return apply(draft, change)
}

export class PreferenceLedger {
  private readonly epoch: string
  private readonly snapshotId: string
  private readonly profileId: string
  private readonly fields: Map<string, PendingEdit> = new Map<string, PendingEdit>()
  private seq: number = 0
  private closed: boolean = false

  constructor(epoch: string, snapshotId: string, profileId: string) {
    this.epoch = epoch
    this.snapshotId = snapshotId
    this.profileId = profileId
    if (![epoch, snapshotId, profileId].every((k: string) => /^[a-f0-9]{32}$/.test(k))) throw new Error('identity')
  }

  begin(m: JournalManifest, group: string, value: string, seq: number, op: string): PreferenceEdit {
    if (this.closed || !Number.isSafeInteger(seq) || seq <= this.seq || !/^[a-f0-9]{32}$/.test(op) ||
      m.activeEpoch !== this.epoch || m.activeSnapshotId !== this.snapshotId || !m.snapshots.some((s: StructuralSnapshot) =>
        s.snapshotId === this.snapshotId && s.profileId === this.profileId)) throw new Error('expired')
    const change = new PreferenceEdit()
    change.epoch = this.epoch
    change.profileId = this.profileId
    change.snapshotId = this.snapshotId
    change.group = group
    change.value = value
    change.seq = seq
    change.op = op
    change.editedVersion = stamp(m, this.profileId, group)?.editedVersion || 0
    this.fields.set(group, new PendingEdit(change))
    this.seq = seq
    return change
  }

  confirm(change: PreferenceEdit, receiptVersion: number, actual: string): boolean {
    const field = this.fields.get(change.group)
    if (!field || !matches(field.change, change) || !Number.isSafeInteger(receiptVersion) ||
      receiptVersion <= field.lastSeen) return false
    field.lastSeen = receiptVersion
    field.confirmed = actual === change.value
    return field.confirmed
  }

  current(change: PreferenceEdit): boolean {
    const field = this.fields.get(change.group)
    return !!field && field.confirmed && matches(field.change, change)
  }

  project(draft: JournalDraft, change: PreferenceEdit): boolean {
    return this.current(change) && draft.manifest.activeEpoch === change.epoch &&
      draft.manifest.activeSnapshotId === change.snapshotId && apply(draft, change)
  }

  end(): void {
    this.closed = true
    this.fields.clear()
  }
}
