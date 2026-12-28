import { fileIo as fs } from '@kit.CoreFileKit'
import { formProvider, formBindingData } from '@kit.FormKit'

export class CardData {
  text: string = '状态待核对'
  stamp: string = '轻触打开核对'
}

class History {
  version: number = 2
  phase: string = ''
  at: number = 0
  command: string = ''
}

function identity(dir: string): string {
  const c = fs.lstatSync(dir + '/command')
  if (!c.isFile() || c.mtimeNs === undefined) throw new Error('command')
  return c.ino.toString() + '-' + c.mtimeNs.toString()
}

export function cardCommand(dir: string): string {
  try { return identity(dir) } catch { return '' }
}

function history(dir: string): History {
  const path = dir + '/summary'
  const file = fs.lstatSync(path)
  if (!file.isFile() || file.size > 512) throw new Error('summary')
  const h = JSON.parse(fs.readTextSync(path)) as History
  if (h.version !== 2 || !Number.isSafeInteger(h.at) || h.at <= 0 || h.command !== identity(dir)) throw new Error('summary')
  return h
}

export function lastCard(dir: string): CardData {
  const data = new CardData()
  try {
    const h = history(dir)
    const age = Date.now() - h.at
    if (age < 0 || age > 6500) return data
    const time = new Date(h.at)
    data.text = h.phase === 'active' ? '上次已连接' : h.phase === 'idle' ? '上次已断开' :
      h.phase === 'failed' ? '上次未完成' : '状态待核对'
    data.stamp = (time.getMonth() + 1) + '/' + time.getDate() + ' ' + time.getHours().toString().padStart(2, '0') + ':' +
      time.getMinutes().toString().padStart(2, '0') + ' · 轻触核对'
  } catch {}
  return data
}

class Dispatch {
  private static pending: Map<string, Promise<void>> = new Map<string, Promise<void>>()

  static submit(dir: string, name: string): void {
    const prior = Dispatch.pending.get(name) ?? Promise.resolve()
    const next: Promise<void> = prior.then(async () => {
      if (Dispatch.pending.get(name) !== next) return
      try {
        await formProvider.updateForm(name.slice(5), formBindingData.createFormBindingData(lastCard(dir)))
      } catch {}
    })
    Dispatch.pending.set(name, next)
    next.finally(() => { if (Dispatch.pending.get(name) === next) Dispatch.pending.delete(name) })
  }
}

export function updateCards(dir: string, phase: string, at: number, observed?: string): void {
  const tmp = dir + '/summary.part'
  try {
    const h = new History()
    h.command = identity(dir)
    if (observed !== undefined && observed !== h.command) return
    if (!Number.isSafeInteger(at) || at <= 0 || at > Date.now()) return
    try {
      const earlier = history(dir)
      if (earlier.at > at || (earlier.at === at && (earlier.phase === 'idle' || earlier.phase === 'failed' ||
        (phase === 'active' && earlier.phase !== 'starting')))) return
    } catch {}
    h.at = at
    h.phase = ['active', 'idle', 'failed', 'starting', 'stopping'].includes(phase) ? phase : 'unknown'
    const raw = JSON.stringify(h)
    const f = fs.openSync(tmp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC | fs.OpenMode.NOFOLLOW)
    try {
      if (fs.writeSync(f.fd, raw) !== raw.length) throw new Error('write')
    } finally { fs.closeSync(f) }
    if (h.command !== identity(dir)) throw new Error('expired')
    fs.renameSync(tmp, dir + '/summary')
  } catch {
    try { fs.unlinkSync(tmp) } catch {}
  }
  try {
    fs.listFileSync(dir).filter((n: string) => /^form-\d{1,24}$/.test(n)).forEach((name: string) => {
      Dispatch.submit(dir, name)
    })
  } catch {}
}
