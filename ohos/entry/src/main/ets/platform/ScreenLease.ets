import { commonEventManager, power } from '@kit.BasicServicesKit'

const OFF: string = commonEventManager.Support.COMMON_EVENT_SCREEN_OFF
const ON: string = commonEventManager.Support.COMMON_EVENT_SCREEN_ON
const LOCKED: string = commonEventManager.Support.COMMON_EVENT_SCREEN_LOCKED
const UNLOCKED: string = commonEventManager.Support.COMMON_EVENT_SCREEN_UNLOCKED

export class ScreenLease {
  private generation: number = 0
  private subscriber?: commonEventManager.CommonEventSubscriber
  private locked: boolean = false
  private off: boolean = false
  private ready: boolean = false

  allowed(): boolean {
    if (!this.ready || this.off || this.locked) return false
    try { return power.isActive() } catch { return false }
  }

  async start(changed: (kind: string) => void): Promise<boolean> {
    if (this.ready) return true
    this.stop()
    const generation = this.generation
    try {
      this.off = !power.isActive()
      const subscriber = commonEventManager.createSubscriberSync({ events: [OFF, ON, LOCKED, UNLOCKED] })
      this.subscriber = subscriber
      await commonEventManager.subscribeToEvent(subscriber, event => {
        if (generation !== this.generation) return
        if (event.event === OFF) { this.off = true; changed('off') }
        if (event.event === ON) { this.off = false; changed('on') }
        if (event.event === LOCKED) { this.locked = true; changed('locked') }
        if (event.event === UNLOCKED) { this.locked = false; changed('unlocked') }
      })
      if (generation !== this.generation) {
        try { commonEventManager.unsubscribe(subscriber) } catch {}
        return false
      }
      this.ready = true
      return true
    } catch {
      if (generation === this.generation) this.stop()
      return false
    }
  }

  stop(): void {
    this.generation++
    this.ready = false
    if (this.subscriber) {
      try { commonEventManager.unsubscribe(this.subscriber) } catch {}
      this.subscriber = undefined
    }
  }
}
