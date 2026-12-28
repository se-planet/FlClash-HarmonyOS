import type { ParameterDelta } from '../domain/UpdateRisk'
import bridge from 'libflclash.so'
import { util } from '@kit.ArkTS'
import { Routing, Scope, enabledLines, storedScope } from '../domain/State'

export class LanGrant {
  purpose: string = 'proxy'
  sourceVersion: string = ''
  revision: string = ''
  host: string = ''
  ip: string = ''
  port: number = 0
  family: number = 4
}

export class Request {
  op: string = ''
  home?: string
  dir?: string
  text?: string
  data?: string
  key?: string
  mode?: string
  node?: string
  group?: string
  protected?: boolean
  epoch?: string
  revision?: string
  picks?: Record<string, string>
  dns?: string[]
  ipv6?: boolean
  customDns?: boolean
  passphrase?: string
  script?: string
  custom?: string[]
  muted?: string[]
  fallback?: string
  scope?: Scope
  host?: string
  port?: number
  names?: string[]
  kind?: string
  target?: string
  url?: string
  probeDoh?: boolean
  nodeTimeoutMs?: number
  details?: boolean
  offset?: number
  pageVersion?: number
  detailToken?: string
  leaseMs?: number
  sourceVersion?: string
  lanGrants?: LanGrant[]
  memory?: boolean
}

export class SanitizedSubscription {
  nodeSkipCount: number = 0
  text: string = ''
  removed: number = 0
}

export function profileRequest(text: string, routing: Routing): Request {
  const request = new Request()
  request.op = 'parse'
  request.text = text
  request.custom = enabledLines(routing)
  request.muted = routing.muted
  request.fallback = routing.fallback
  const scope = storedScope(routing.scope)
  if (scope.mode !== 'all') request.scope = scope
  return request
}

class Result<T> {
  ok: boolean = false
  code: string = ''
  data?: T
}

export async function core<T>(command: Request): Promise<T> {
  let result = JSON.parse(await bridge.invoke(JSON.stringify(command))) as Result<T>
  if (!result.ok || result.data === undefined) throw new Error(result.code || 'reply')
  return result.data
}

export function id(): string {
  return util.generateRandomUUID(true).replace(/-/g, '')
}

export function reserveSession(epoch: string): boolean {
  return bridge.reserveSession(epoch) === 1
}

export function stageTunnel(epoch: string, fd: number): boolean {
  return bridge.stageTunnel(epoch, fd) === 1
}

export function signalStop(epoch: string): number {
  return bridge.signalStop(epoch)
}

export function resourceState(epoch: string): number {
  return bridge.resourceState(epoch)
}

export function ownSocketPeer(fd: number): boolean {
  return bridge.ownSocketPeer(fd)
}

export function releasePage(token: string): void {
  bridge.releasePage(token)
}

export function kernelMode(): number {
  return bridge.kernel()
}

export async function prepareCandidate(): Promise<void> {
  if (!await bridge.prepareCandidate()) throw new Error('kernel')
}

export function activateKernel(candidate: boolean): void {
  if (bridge.kernel(candidate) !== (candidate ? 3 : 2)) throw new Error('kernel')
}

export async function probeKernel<T>(request: Request, candidate: boolean): Promise<T> {
  if (request.op !== 'parse' && request.op !== 'selftest') throw new Error('input')
  const result = JSON.parse(await bridge.probe(JSON.stringify(request), candidate)) as Result<T>
  if (!result.ok || result.data === undefined) throw new Error(result.code || 'kernel')
  return result.data
}

// Older candidate builds lack this read-only operation. Keep the selected kernel untouched.
export async function compareParameters(before: string, after: string): Promise<ParameterDelta | undefined> {
  const request: Request = { op: 'parameter-diff', text: before, data: after }
  try {
    if (kernelMode() !== 3) return await core<ParameterDelta>(request)
    const result = JSON.parse(await bridge.probe(JSON.stringify(request), false)) as Result<ParameterDelta>
    return result.ok ? result.data : undefined
  } catch { return undefined }
}
