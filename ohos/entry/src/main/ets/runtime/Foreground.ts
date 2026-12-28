export class Foreground {
  private networkTimer?: number
  private sessionTimer?: number
  private settling: boolean = false
  private checks: number = 0
  private network: () => void
  private session: () => void

  constructor(network: () => void, session: () => void) {
    this.network = network
    this.session = session
  }

  sync(visible: boolean, monitoring: boolean, stopping: boolean = false): void {
    if (visible && this.networkTimer === undefined) {
      this.networkTimer = setInterval(this.network, 10000)
    } else if (!visible && this.networkTimer !== undefined) {
      clearInterval(this.networkTimer)
      this.networkTimer = undefined
    }
    const settling = visible && monitoring && stopping
    if (settling !== this.settling) {
      this.settling = settling
      // A receipt can change without a phase change. Only accelerate polling, never infer release.
      this.checks = settling ? 12 : 0
      this.clearSession()
    }
    if (!visible || !monitoring) this.clearSession()
    else if (this.sessionTimer === undefined) {
      this.sessionTimer = setInterval(() => {
        if (this.checks > 0 && --this.checks === 0) {
          this.clearSession()
          this.sessionTimer = setInterval(this.session, 1000)
        }
        this.session()
      }, this.checks > 0 ? 150 : 1000)
    }
  }

  private clearSession(): void {
    if (this.sessionTimer !== undefined) clearInterval(this.sessionTimer)
    this.sessionTimer = undefined
  }
}
