export class ResolverDraft {
  servers: string[] = []
  error: string = ''
}

// Use the tunnel's validator for canonical addresses, reporting positions only.
export function resolverDraft(text: string, dual: boolean, parse: (value: string, ipv6: boolean) => string[]): ResolverDraft {
  const draft = new ResolverDraft()
  if (text.length > 512) {
    draft.error = '地址列表超过 512 个字符，请检查输入。'
    return draft
  }
  const values = text.trim().split(/[\s,，;；]+/).filter((v: string) => !!v)
  if (!values.length) {
    draft.error = '请填写 DNS 服务器地址，或关闭自定义 DNS。'
    return draft
  }
  const servers: string[] = []
  for (let i = 0; i < values.length; i++) {
    const position = '第 ' + (i + 1) + ' 项'
    let ip: string
    try {
      ip = parse(values[i], true)[0]
    } catch {
      draft.error = position + '不可用。请填写服务器 IP，不带端口。'
      return draft
    }
    if (!dual && ip.includes(':')) {
      draft.error = position + '是 IPv6 地址，请开启双栈或改用 IPv4 地址。'
      return draft
    }
    const previous = servers.indexOf(ip)
    if (previous >= 0) {
      draft.error = position + '与第 ' + (previous + 1) + ' 项重复，请保留一个地址。'
      return draft
    }
    if (servers.length >= 4) {
      draft.error = '最多可填写 4 个地址，请移除多余项。'
      return draft
    }
    servers.push(ip)
  }
  draft.servers = servers
  return draft
}
