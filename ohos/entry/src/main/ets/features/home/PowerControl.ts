export class PowerControl {
  readonly icon: string
  readonly label: string
  readonly enabled: boolean

  constructor(icon: string, label: string, enabled: boolean = true) {
    this.icon = icon
    this.label = label
    this.enabled = enabled
  }
}

const running = new PowerControl('stop', '断开 VPN')
const starting = new PowerControl('progress', '停止连接')
const stopping = new PowerControl('progress', '断开中', false)
const changing = new PowerControl('progress', '等待确认', false)
const unknown = new PowerControl('warning', '尝试停止')
const add = new PowerControl('plus', '添加配置')
const test = new PowerControl('start', '离线自检')
const start = new PowerControl('start', '连接 VPN')
const retry = new PowerControl('start', '重新连接')

export function powerControl(phase: string, configured: boolean, sample: boolean): PowerControl {
  if (phase === 'active') return running
  if (phase === 'starting') return starting
  if (phase === 'stopping') return stopping
  if (phase === 'changing') return changing
  if (phase !== 'idle' && phase !== 'failed') return unknown
  if (!configured) return add
  if (sample) return test
  return phase === 'failed' ? retry : start
}
