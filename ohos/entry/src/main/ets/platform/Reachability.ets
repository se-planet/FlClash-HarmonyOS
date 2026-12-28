import { connection, socket } from '@kit.NetworkKit'
import { providerAddress } from '../domain/ProviderPolicy'
import { core } from './Core'

class Endpoint {
  host: string = ''
  port: number = 0
}

async function candidates(host: string): Promise<string[]> {
  const addresses = /^[0-9.]+$/.test(host) ? [host] :
    (await connection.getAddressesByName(host)).map((v: connection.NetAddress) => v.address)
  const unique: string[] = []
  for (const address of addresses) {
    // This diagnostic only uses IPv4. Keep malformed answers for whole-set validation.
    if (!address.includes(':') && !unique.includes(address)) unique.push(address)
  }
  return unique
}

function reach(host: string, port: number, net: number): Promise<string> {
  const start = Date.now()
  const deadline = start + 7000
  return new Promise<string>((resolve) => {
    const clients: socket.TCPSocket[] = []
    const timers: number[] = []
    let done = false
    let pending = 0
    let resolving = true
    const release = async (client: socket.TCPSocket): Promise<void> => {
      const i = clients.indexOf(client)
      if (i < 0) return
      clients.splice(i, 1)
      try { await client.close() } catch {}
    }
    const finish = (message: string): void => {
      if (done) return
      done = true
      timers.forEach((timer: number) => clearTimeout(timer))
      clients.slice().forEach((client: socket.TCPSocket) => { release(client) })
      resolve(message)
    }
    const attempt = async (ip: string): Promise<void> => {
      if (done) return
      let client: socket.TCPSocket | undefined = undefined
      try { await physicalNetwork(net) } catch { finish('网络发生变化，请重试。'); return }
      if (done) return
      try {
        client = socket.constructTCPSocketInstance()
        clients.push(client)
        await client.bind({ address: '0.0.0.0', port: 0, family: 1 })
        if (done) return
        const remaining = deadline - Date.now()
        if (remaining <= 0) { finish('TCP 超时'); return }
        await client.connect({ address: { address: ip, port: port, family: 1 }, timeout: remaining })
        const elapsed = Date.now() - start
        finish(elapsed >= 7000 ? 'TCP 超时' : 'TCP 已连接 · ' + elapsed + ' ms')
      } catch {
        pending--
        if (!pending) finish(Date.now() >= deadline - 100 ? 'TCP 超时' : 'TCP 连接失败')
      } finally {
        if (client) release(client)
      }
    }
    timers.push(setTimeout(() => finish(resolving ? '域名解析超时' : 'TCP 超时'), 7000))
    candidates(host).then((addresses: string[]) => {
      if (done) return
      resolving = false
      if (addresses.length && !providerAddress(addresses)) { finish('已跳过非公网地址'); return }
      const ips = addresses.slice(0, 3)
      pending = ips.length
      if (!pending) { finish('没有 IPv4 地址'); return }
      for (let i = 1; i < ips.length; i++) {
        const ip = ips[i]
        timers.push(setTimeout(() => { attempt(ip) }, i * 200))
      }
      attempt(ips[0])
    }).catch(() => finish('域名解析失败'))
  })
}

export async function checkRoute(text: string, node: string): Promise<string> {
  const net = await physicalNetwork(-1)
  const endpoint = await core<Endpoint>({ op: 'endpoint', text: text, node: node })
  await physicalNetwork(net)
  const results = await Promise.all([reach('www.cloudflare.com', 443, net), reach(endpoint.host, endpoint.port, net)])
  await physicalNetwork(net)
  return '公网对照  ·  ' + results[0] + '\n所选节点  ·  ' + results[1]
}

class SampleEndpoint extends Endpoint {
  label: string = ''
  kind: string = ''
}

class EndpointPage {
  items: SampleEndpoint[] = []
  total: number = 0
}

export class EndpointResult {
  label: string = ''
  status: string = ''
  connected: boolean = false

  constructor(node: SampleEndpoint, status: string, connected: boolean) {
    this.label = node.label + '  ·  ' + node.kind.toUpperCase()
    this.status = status
    this.connected = connected
  }
}

async function physicalNetwork(expected: number): Promise<number> {
  const net = await connection.getDefaultNet()
  if (expected >= 0 && net.netId !== expected) throw new Error('network')
  const available = await connection.getAllNets()
  if (!available.some((item: connection.NetHandle) => item.netId === net.netId)) throw new Error('network')
  for (const item of available) {
    const caps = await connection.getNetCapabilities(item)
    if (caps.bearerTypes.includes(connection.NetBearType.BEARER_VPN)) throw new Error('conflict')
  }
  return net.netId
}

// The next address waits for close, even when the SDK has not yet settled connect().
class EndpointAttempt {
  cancel: () => void = () => {}

  run(ip: string, port: number, until: number): Promise<string> {
    return new Promise<string>((resolve) => {
      const client = socket.constructTCPSocketInstance()
      let timer = -1
      let closed = false
      const finish = async (status: string): Promise<void> => {
        if (closed) return
        closed = true
        clearTimeout(timer)
        try { await client.close() } catch {}
        resolve(status)
      }
      this.cancel = () => { finish('cancelled') }
      timer = setTimeout(() => { finish('timeout') }, Math.max(1, until - Date.now()))
      const connect = async (): Promise<void> => {
        try {
          await client.bind({ address: '0.0.0.0', port: 0, family: 1 })
          if (closed) return
          const remaining = until - Date.now()
          if (remaining <= 0) { finish('timeout'); return }
          await client.connect({ address: { address: ip, port: port, family: 1 }, timeout: remaining })
          finish(Date.now() >= until ? 'timeout' : 'connected')
        } catch {
          finish(Date.now() >= until ? 'timeout' : 'failed')
        }
      }
      connect()
    })
  }
}

export class EndpointChecks {
  total: number = 0
  private cancelled: boolean = false
  private pending: Array<() => void> = []
  private attempted: Set<string> = new Set<string>()

  cancel(): void {
    this.cancelled = true
    this.pending.slice().forEach((stop: () => void) => stop())
    this.attempted.clear()
  }

  private test(node: SampleEndpoint, net: number): Promise<EndpointResult> {
    const start = Date.now()
    return new Promise<EndpointResult>((resolve, reject) => {
      const attempt = new EndpointAttempt()
      let done = false
      let timeout = -1
      let phase = '域名解析'
      const finish = (message: string, connected: boolean = false, error: string = ''): void => {
        if (done) return
        done = true
        clearTimeout(timeout)
        const i = this.pending.indexOf(abort)
        if (i >= 0) this.pending.splice(i, 1)
        attempt.cancel()
        if (error) reject(new Error(error))
        else resolve(new EndpointResult(node, message, connected))
      }
      const abort = (): void => finish('', false, 'expired')
      this.pending.push(abort)
      timeout = setTimeout(() => finish(phase + '超时'), 7000)
      const run = async (): Promise<void> => {
        try {
          const addresses = await candidates(node.host)
          if (done) return
          if (!addresses.length) { finish('没有 IPv4 地址'); return }
          // Validate the entire answer once, then pin numeric targets for the whole sample.
          if (!providerAddress(addresses)) { finish('已跳过非公网地址'); return }
          const count = Math.min(3, addresses.length)
          let timedOut = false
          let tried = false
          for (let i = 0; i < count; i++) {
            phase = '网络核对'
            await physicalNetwork(net)
            if (done) return
            phase = 'TCP 连接'
            const key = addresses[i] + ':' + node.port
            if (this.attempted.has(key)) continue
            this.attempted.add(key)
            tried = true
            const now = Date.now()
            const budget = Math.floor((start + 7000 - now) / (count - i))
            if (budget <= 0) { finish('TCP 连接超时'); return }
            const status = await attempt.run(addresses[i], node.port, now + budget)
            if (done) return
            if (status === 'connected') {
              finish('已连接 · ' + (Date.now() - start) + ' ms', true)
              return
            }
            if (status === 'timeout') timedOut = true
          }
          finish(!tried ? '已跳过相同 TCP 入口' : timedOut ? 'TCP 连接超时' : 'TCP 连接失败')
        } catch (e) {
          if (phase === '网络核对') {
            finish('', false, (e as Error).message === 'conflict' ? 'conflict' : 'network')
          } else {
            finish(phase + (Date.now() - start >= 6900 ? '超时' : '失败'))
          }
        }
      }
      run()
    })
  }

  async check(text: string, progress: (complete: number, total: number) => void,
    offset: number = 0, kind: string = '', node: string = ''): Promise<EndpointResult[]> {
    const net = await physicalNetwork(-1)
    if (this.cancelled) throw new Error('expired')
    const page = await core<EndpointPage>({ op: 'endpoints', text: text, offset: offset, kind: kind, node: node })
    if (this.cancelled) throw new Error('expired')
    const list = page.items
    if (!Array.isArray(list) || !Number.isInteger(page.total) || page.total < 0 || page.total > 4096 ||
      list.length !== Math.min(5, Math.max(0, page.total - offset)) || (node && page.total > 1) ||
      (kind && list.some((entry: SampleEndpoint) => entry.kind !== kind))) throw new Error('size')
    this.total = page.total
    if (!list.length) return []
    await physicalNetwork(net)
    if (this.cancelled) throw new Error('expired')
    let next = 0
    let completed = 0
    const results: EndpointResult[] = []
    progress(0, list.length)
    const worker = async (): Promise<void> => {
      while (!this.cancelled && next < list.length) {
        const i = next++
        results[i] = await this.test(list[i], net)
        if (!this.cancelled) progress(++completed, list.length)
      }
    }
    try {
      await Promise.all([worker(), worker()])
      await physicalNetwork(net)
      if (this.cancelled) throw new Error('expired')
      return results
    } finally {
      this.cancel()
    }
  }
}
