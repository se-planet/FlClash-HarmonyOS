import { BusinessError } from '@kit.BasicServicesKit'
import { fileIo as fs } from '@kit.CoreFileKit'

const MOVED_TO: number = 0x00000080

export class ChangeFeed {
  private watcher?: fs.Watcher
  private generation: number = 0
  private running: boolean = false
  private pending: boolean = false
  private callback?: () => Promise<void>

  private files: string[] = []
  private stamp: string = ''
  private polling: boolean = false

  start(dir: string, name: string, changed: () => Promise<void>, alternate: string = ''): boolean {
    this.stop()
    const generation = this.generation
    this.callback = changed
    try {
      this.watcher = fs.createWatcher(dir, MOVED_TO, event => {
        if (this.generation !== generation || !(event.event & MOVED_TO)) return
        const file = event.fileName
        if (file === name || file === dir + '/' + name ||
          (alternate && (file === alternate || file === dir + '/' + alternate))) this.wake()
      })
      this.watcher.start()
    } catch {
      this.detach()
    }
    if (alternate) {
      this.files = [dir + '/' + name, dir + '/' + alternate]
      this.poll()
    } else this.wake()
    return this.watcher !== undefined
  }

  // The visible idle page already has a slow network tick. Only re-read the encrypted records on change.
  async poll(): Promise<void> {
    if (this.polling || !this.files.length) return
    const generation = this.generation
    this.polling = true
    let next = ''
    try {
      for (const path of this.files) {
        if (generation !== this.generation) return
        try {
          const file = await fs.lstat(path)
          if (!file.isFile() || file.mtimeNs === undefined) throw new Error('feed')
          next += '/' + file.ino.toString() + '-' + file.mtimeNs.toString()
        } catch (error) {
          if ((error as BusinessError).code !== 13900002) throw new Error('feed')
          next += '/missing'
        }
      }
    } catch { next = '' }
    if (generation !== this.generation) return
    this.polling = false
    if (next && this.stamp === next) return
    this.stamp = next
    this.wake()
  }

  wake(): void {
    if (!this.callback) return
    this.pending = true
    if (this.running) return
    this.running = true
    this.drain(this.generation)
  }

  private async drain(generation: number): Promise<void> {
    while (this.generation === generation && this.pending && this.callback) {
      this.pending = false
      try { await this.callback() } catch {}
    }
    if (this.generation === generation) this.running = false
  }

  private detach(): void {
    try { this.watcher?.stop() } catch {}
    this.watcher = undefined
  }

  stop(): void {
    this.generation++
    this.files = []
    this.stamp = ''
    this.polling = false
    this.pending = false
    this.running = false
    this.callback = undefined
    this.detach()
  }
}
