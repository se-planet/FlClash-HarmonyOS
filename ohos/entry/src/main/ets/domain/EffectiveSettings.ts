export function pendingFields(profileChanged: boolean, activeDns: string[] | undefined, savedDns: string[] | undefined,
  activeDual: boolean | undefined, savedDual: boolean | undefined): string[] {
  const changes: string[] = []
  if (profileChanged) changes.push('配置内容')
  const running = activeDns ?? []
  const saved = savedDns ?? []
  if (running.length !== saved.length || running.some((server: string, i: number) => server !== saved[i])) changes.push('DNS')
  if ((activeDual === true) !== (savedDual === true)) changes.push('IPv6')
  return changes
}

export function networkLabel(dual: boolean, dns: string[]): string {
  return (dual ? '双栈' : 'IPv4') + ' · ' + (dns.length ? '自定义 DNS（' + dns.length + ' 个）' : '跟随网络 DNS')
}

export function versionStatus(phase: string, id: string, revision: string, activeId: string,
  activeRevision: string, pending: string[]): string {
  if (phase === 'idle') return '未连接'
  if (phase === 'failed') return '连接未完成'
  if (phase !== 'active' || !activeId || !activeRevision) return '生效状态待确认'
  if (activeId !== id) return '正在使用其他配置'
  if (revision !== activeRevision) return '运行中 ' + activeRevision.slice(0, 8) + ' · 重连后更新'
  return pending.length ? pending.join('、') + ' 待重连' : '已生效'
}
