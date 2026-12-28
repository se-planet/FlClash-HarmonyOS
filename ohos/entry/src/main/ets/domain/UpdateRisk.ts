import type { Profile, Details } from './State'
import type { ProfileChanges } from './ProfileChanges'

export class ParameterDelta {
  counts: number[] = []
  positions: number[] = []
  matched: number = 0
  changed: number = 0
  groupsChanged: boolean = false
  policyChanged: boolean = false
  otherChanged: boolean = false
  rulesChanged: boolean = false
  lastRuleChanged: boolean = false
}

export class UpdateRisk {
  high: boolean = false
  summary: string = ''
  otherRisks: string = ''
  parameters: string = ''
}

function validDelta(d: ParameterDelta): boolean {
  if (!Number.isInteger(d.matched) || d.matched < 0 || d.matched > 4096 ||
    !Number.isInteger(d.changed) || d.changed < 0 || d.changed > d.matched ||
    typeof d.groupsChanged !== 'boolean' || typeof d.policyChanged !== 'boolean' || typeof d.otherChanged !== 'boolean' ||
    typeof d.rulesChanged !== 'boolean' || typeof d.lastRuleChanged !== 'boolean' ||
    (d.lastRuleChanged && !d.rulesChanged) || !Array.isArray(d.counts) || d.counts.length !== 7 ||
    !Array.isArray(d.positions) || d.positions.length !== Math.min(d.changed, 8)) return false
  let total = 0
  for (const n of d.counts) {
    if (!Number.isInteger(n) || n < 0 || n > d.changed) return false
    total += n
  }
  let previous = 0
  for (const pos of d.positions) {
    if (!Number.isInteger(pos) || pos <= previous || pos > 4096) return false
    previous = pos
  }
  return total >= d.changed
}

export function assessUpdate(before: Profile, after: Profile, diff: ProfileChanges, urlChanged: boolean,
  skip: number, delta?: ParameterDelta): UpdateRisk {
  const report = new UpdateRisk()
  const severe: string[] = []
  const review: string[] = []
  if (urlChanged) severe.push('订阅地址改变')
  if (skip > 0) severe.push('节点跳过证书校验')
  if (diff.lostPicks || diff.lostFavorites) severe.push('选择或收藏失效')
  if (diff.removed && diff.removed * 3 >= before.info.nodes.length) severe.push('移除至少三分之一节点')
  else if (diff.removed) review.push('移除节点')
  if (diff.protocols) severe.push('节点协议改变')
  if (diff.changedGroups || diff.removedGroups || diff.addedGroups) review.push('策略组调整')
  if (before.mode !== after.mode) review.push('代理模式改变')
  if (JSON.stringify(before.routing.scope) !== JSON.stringify(after.routing.scope)) severe.push('应用范围改变')
  if (JSON.stringify(before.routing) !== JSON.stringify(after.routing)) review.push('本地分流设置改变')
  if (!delta || !validDelta(delta)) {
    severe.push('参数对比不完整')
    report.parameters = '无法完整比较参数和规则，请核对来源与配置。'
  } else {
    const labels = ['地址或端口', '协议或加密', '认证', 'TLS', '传输', '链路或解析', '其他参数']
    const parts: string[] = []
    for (let i = 0; i < labels.length; i++) {
      if (delta.counts[i]) parts.push(labels[i] + ' ' + delta.counts[i])
    }
    if (delta.counts[1] || delta.counts[2] || delta.counts[3]) severe.push('协议、认证或 TLS 参数改变')
    else if (delta.changed) review.push('节点参数改变')
    if (delta.policyChanged) severe.push('DNS、主机或网络安全设置改变')
    if (delta.groupsChanged && !diff.changedGroups && !diff.removedGroups && !diff.addedGroups) review.push('策略组参数或顺序改变')
    if (delta.otherChanged) review.push('其他全局配置改变')
    if (delta.lastRuleChanged) severe.push('末条规则改变')
    else if (delta.rulesChanged) review.push('规则内容或顺序改变')
    report.parameters = '同名节点 ' + delta.matched + ' 个，参数变化 ' + delta.changed + ' 个。' +
      (parts.length ? parts.join('、') + '。新版原文序号（最多 8 个）' + delta.positions.join('、') + '。' : '') +
      (delta.rulesChanged ? '原始规则内容或顺序有变化。' : '原始规则未变。')
  }
  report.high = severe.length > 0
  report.otherRisks = severe.concat(review).filter((item: string) => item !== '节点跳过证书校验').join('、')
  report.summary = (report.high ? '高风险' : review.length ? '中风险' : '低风险') + ' · ' +
    (severe.concat(review).join('、') || '未发现需特别关注的变更')
  return report
}

export function nodeTrustTitle(count: number, total: number): string {
  if (!count) return ''
  return (count === total ? '全部 ' + count : count > total ? count.toString() : count + ' / ' + total) + ' 个节点跳过证书校验'
}

export function connectionTrust(info: Details): string {
  const count = info.nodeSkipCount || 0
  if (!count) return ''
  const who = count === info.nodes.length ? '所有节点都' : count + ' 个节点'
  return '\n' + who + '跳过身份验证，服务器可能被冒充。'
}

export function vpnPrompt(name: string, profile: Profile, restart: boolean, custom: boolean): string {
  const scope = profile.routing.scope
  const range = scope.mode === 'all' ? '全部应用' : (scope.mode === 'only' ? '仅限选中的 ' : '已排除 ') +
    scope.bundles.length + ' 个应用'
  const note = restart ? '先备份再重连。切换期间可能不经过 VPN。' : '部分流量可能不经过 VPN。'
  return '「' + name + '」 · ' + range + '\n' + note + connectionTrust(profile.info) +
    (custom ? '\n将用 example.org 检查自定义 DNS。' : '')
}

export function restoreTrust(profiles: Profile[], previous: Profile[]): string {
  const active = profiles.some((p: Profile) => !!p.info.nodeSkipCount)
  const past = previous.some((p: Profile) => !!p.info.nodeSkipCount)
  if (!active && !past) return ''
  const source = active && past ? '配置和历史版本' : active ? '配置' : '历史版本'
  return '\n' + source + '中有节点跳过身份验证，服务器可能被冒充。'
}

export const nodeTrustHelp: string =
  '这份配置关闭了证书校验，无法确认服务器的身份。这不代表证书已过期。' +
  '\n\n请向服务商索取开启校验的配置。'
