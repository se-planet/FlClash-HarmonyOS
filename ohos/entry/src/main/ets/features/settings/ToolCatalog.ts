export class Tool {
  label: string
  target: string
  icon: string
  value: string
  terms: string

  constructor(label: string, target: string, icon: string, value: string = '', terms: string = '') {
    this.label = label
    this.target = target
    this.icon = icon
    this.value = value
    this.terms = terms
  }
}

export class ToolSection {
  heading: string
  items: Tool[]
  hint: string

  constructor(heading: string, items: Tool[], hint: string = '') {
    this.heading = heading
    this.items = items
    this.hint = hint
  }
}

export const notes: Record<string, string> = {
  'VPN 与虚拟网卡': 'FlClash 使用系统 VPN 扩展和虚拟网卡接管 IPv4，可在「DNS 与 IPv6」中开启双栈。系统同一时间只允许一条 VPN。断开后应用会恢复系统网络。',
  '连接通知与卡片': '允许通知后，轻触运行通知返回 FlClash。桌面服务卡片显示上次确认的状态和时间，点开后重新核对会话。',
  '系统代理与开机自启': '本版没有修改系统全局代理或开机自动连接。请从仪表盘、快捷方式或服务卡片进入应用。',
  '端口与外部控制': '未开放 HTTP、SOCKS、混合端口、局域网访问或网页控制器。客户端与扩展只通过私有沙箱交换加密消息。',
  'GeoData 与规则集': 'GEOIP 用于按地区分流。更新保存在应用缓存，清除缓存后使用内置版。暂不支持 ASN 和 GEOSITE。',
  '语言、字号与热键': '界面使用简体中文，文字大小跟随系统。支持系统返回和分屏，未注册全局热键。',
  '按需运行': '当前未启用基于 Wi-Fi 名称的自动连接，也不会读取位置。切换网络后，请在仪表盘确认连接状态。',
  '订阅请求': '订阅支持 HTTP、HTTPS 和安全重定向，保留证书校验并限制跳转目标。当前使用客户端内置的用户代理，不能单独修改。',
  '内核选项': '当前不支持单独编辑 Hosts 或追加系统 DNS。可以在「DNS 与 IPv6」中设置解析服务器，下次连接时验证并生效。',
  'Tailscale': '当前鸿蒙客户端没有接入 Tailscale。无法登录组网账户、注册设备或配置子网路由。',
  '筛选与图标集': '当前可在代理页搜索和筛选节点。未提供全局正则筛选器或外部图标集导入。',
  'HTTPS 解密': '当前未开放 HTTPS 解密、模块导入或主机名设置。客户端不会生成解密证书，连接页不提供请求正文。',
}

const directory: Record<string, ToolSection[]> = {
  '工具': [
    new ToolSection('', [
      new Tool('请求', '连接管理', 'request', '', '连接详情 策略链 DNS 查询 关闭连接 主机概览 域名汇总 活动 时间线 筛选'),
      new Tool('资源', '资源', 'archive', '', '地理数据库 Geo 规则集'),
      new Tool('流量统计', '流量统计', 'traffic', '', '上传 下载 日 周 月 直连 代理 排行 域名 应用 节点 历史 明细'),
    ]),
    new ToolSection('设置', [
      new Tool('语言', '语言、字号与热键', 'language', '简体中文'),
      new Tool('主题', '外观与隐私', 'theme', '', '界面与交互 深色 浅色 隐藏 鸿蒙 沉浸光感 底栏 左手 右手'),
      new Tool('访问控制', '按应用分流', 'scope', '', '系统与网络 应用名单 绕过 仅接管'),
      new Tool('备份与恢复', '备份与恢复', 'backup'),
      new Tool('进阶配置', '进阶配置', 'advanced'),
      new Tool('常规', '常规', 'settings'),
    ]),
    new ToolSection('其他', [
      new Tool('免责声明', '免责声明', 'notice'),
      new Tool('关于', '关于 FlClash', 'about', '', '版本 开源许可'),
    ]),
    new ToolSection('诊断', [
      new Tool('规则', '规则', 'rules', '', '规则管理 分流规则 规则试算 规则测试 自定义规则'),
      new Tool('日志', '运行日志', 'log', '', '日志级别 暂停 清空'),
      new Tool('测试', '网络测试', 'test', '', '网站测速 服务检测 延迟 解锁 网站测试'),
    ]),
  ],
  '资源': [
    new ToolSection('Geo', [
      new Tool('地理数据库', 'GeoData 与规则集', 'archive', '更新 GEOIP', 'GEOIP MMDB ASN GEOSITE'),
    ], '更新订阅不会更新地理数据库。'),
    new ToolSection('外部资源', [
      new Tool('代理集合与链式代理', '代理集合与链式代理', 'proxy'),
      new Tool('规则集', 'GeoData 与规则集', 'rules', '文本导入'),
    ], '核对来源后下载，预览后再保存。'),
  ],
  '备份与恢复': [
    new ToolSection('配置', [
      new Tool('配置恢复中心', '配置恢复中心', 'backup', '', '整库 历史版本 重连 回退 手动备份'),
      new Tool('加密备份与 WebDAV', '加密备份与 WebDAV', 'cloud', '', '备份与维护 本地 远程 导出 下载 恢复'),
    ], '本地和 WebDAV 均可保存整库（.fclib）或单份配置（.fcb）。'),
    new ToolSection('本机', [
      new Tool('布局备份与恢复', '布局备份与恢复', 'backup'),
      new Tool('操作记录', '操作记录', 'clock'),
    ], '布局备份只保存界面和测速设置。'),
  ],
  '进阶配置': [
    new ToolSection('', [
      new Tool('网络', '网络', 'network'),
      new Tool('DNS', 'DNS 与 IPv6', 'globe', '', '系统与网络 解析服务器 双栈'),
      new Tool('附加规则', '规则', 'scope'),
      new Tool('脚本', '规则脚本', 'log', '仅规则'),
    ]),
    new ToolSection('内核', [
      new Tool('异常记录中心', '异常记录中心', 'clock', '', '故障 降级 冷却 保护期 内核'),
      new Tool('内核版本', '内核版本', 'settings', '', '稳定版 候选版 回退 切换 Concord'),
    ]),
    new ToolSection('组网', [new Tool('Tailscale', 'Tailscale', 'network', '未接入')]),
    new ToolSection('自定义', [
      new Tool('代理', '代理集合与链式代理', 'proxy', '集合与链式代理'),
      new Tool('规则集', 'GeoData 与规则集', 'rules'),
      new Tool('筛选与图标集', '筛选与图标集', 'list', '说明'),
    ]),
    new ToolSection('MITM', [new Tool('HTTPS 解密', 'HTTPS 解密', 'shield', '未接入', '模块 主机名 证书')]),
    new ToolSection('配置检查', [
      new Tool('用户代理', '订阅请求', 'request', '内置'),
      new Tool('运行时配置', '运行时配置', 'log'),
      new Tool('连接诊断', '连接诊断', 'test'),
    ]),
  ],
  '网络': [
    new ToolSection('VPN', [
      new Tool('VPN 与虚拟网卡', 'VPN 与虚拟网卡', 'shield'),
      new Tool('系统代理与开机自启', '系统代理与开机自启', 'settings', '说明'),
      new Tool('排除域名', '排除域名', 'rules', '直连规则', 'DIRECT 域名后缀 完整域名'),
      new Tool('应用接管范围', '按应用分流', 'scope'),
      new Tool('DNS 与 IPv6', 'DNS 与 IPv6', 'globe'),
    ], '修改应用范围或 DNS 后需重连。'),
    new ToolSection('诊断', [new Tool('连接诊断', '连接诊断', 'test')]),
  ],
  '排除域名': [
    new ToolSection('按域名直连', [
      new Tool('添加直连域名', '添加直连域名', 'rules', 'DIRECT'),
    ], '域名匹配后走 DIRECT。VPN 接管的应用范围保持不变。'),
    new ToolSection('查看与验证', [
      new Tool('管理与测试规则', '规则', 'scope'),
    ], '切回规则模式并保存后，用新请求核对匹配结果。'),
  ],
  '常规': [
    new ToolSection('启动与后台', [
      new Tool('启动页面', '启动页面', 'home'),
      new Tool('系统代理与开机自启', '系统代理与开机自启', 'settings', '说明'),
      new Tool('按需运行', '按需运行', 'clock', '说明'),
      new Tool('连接通知与卡片', '连接通知与卡片', 'notice'),
    ]),
    new ToolSection('请求', [new Tool('订阅请求', '订阅请求', 'request', '说明', '用户代理 TLS 证书校验')]),
    new ToolSection('入站', [new Tool('端口与外部控制', '端口与外部控制', 'network', '未开放')]),
    new ToolSection('连接', [
      new Tool('测速设置', '测速设置', 'test'), new Tool('流量统计', '流量统计', 'traffic'),
      new Tool('请求显示设置', '显示设置', 'scope', '', '紧凑表格 列'),
    ]),
    new ToolSection('内核', [
      new Tool('内核选项', '内核选项', 'advanced', '说明'),
      new Tool('DNS 与 IPv6', 'DNS 与 IPv6', 'globe'),
    ]),
    new ToolSection('日志与诊断', [
      new Tool('运行日志', '运行日志', 'log'), new Tool('诊断预览', '诊断预览', 'test'),
      new Tool('使用帮助', '使用帮助', 'help'),
    ]),
    new ToolSection('界面与交互', [
      new Tool('仪表盘布局', '首页布局', 'list'), new Tool('外观与隐私', '外观与隐私', 'theme'),
      new Tool('语言、字号与热键', '语言、字号与热键', 'language'),
    ]),
  ],
  '免责声明': [
    new ToolSection('使用前请注意', [],
      'FlClash 鸿蒙版是一款开源网络客户端，用于管理配置、匹配规则和转发流量。项目不提供节点、订阅、账号或网络接入服务。请特别注意下文的连接风险、数据处理、无担保与责任限制。'),
    new ToolSection('合法使用与授权', [],
      '请依法使用本软件，并遵守所在地及使用地的法律法规和所在单位的网络管理要求。仅在有权使用的设备、网络和账号上操作。不得利用本软件侵害他人权益、干扰网络或从事违法活动。使用者依法对自己的行为负责。'),
    new ToolSection('第三方服务与交易', [],
      '节点、订阅、规则集和外部资源由用户选择。开发者不经营这些服务，不代收费用，也不为其内容或履约能力担保。第三方的商业推广、收费分发或捆绑销售不代表项目认可。请核实服务方身份、费用和退款条件，交易争议请先联系实际服务方。'),
    new ToolSection('连接与证书风险', [],
      '连接需要系统 VPN 授权。分流规则、应用范围、网络切换或连接中断都可能使部分流量不经过 VPN。连接成功不代表所有流量都已加密或匿名。跳过证书校验可能让他人冒充服务器。来源不明或身份无法核实时，请停止连接。'),
    new ToolSection('网络请求与第三方可见信息', [],
      '更新订阅和资源、定时刷新、域名解析、测速及出口检测会向相应服务发送请求。服务方可能获知 IP 地址、请求时间、查询的域名等信息。节点运营方可能看到连接目标和未加密的内容。请先了解各服务方的数据处理规则。'),
    new ToolSection('本机记录与隐私', [],
      '配置、用量和诊断信息可能包含敏感内容。应用在本机保存配置和用量。应用、域名和节点的历史排行默认关闭，开启后在本机加密记录最近 30 天的统计，可在流量统计中关闭或清空。提交反馈前请遮住订阅链接、账号、地址和日志中的个人信息。'),
    new ToolSection('备份、恢复与删除', [],
      '备份可能包含节点凭据和订阅地址。选择 WebDAV 整库备份时，加密文件会上传到你指定的服务器，服务方可看到文件名、大小和访问时间。请分开保管文件与加密短语，遗失短语可能无法恢复。恢复会替换当前配置库，删除或覆盖前请先保留可用副本。'),
    new ToolSection('无担保说明', [],
      '在适用法律允许的范围内，除另有书面承诺外，软件按现状提供。开发者和贡献者不保证软件持续可用、无错误、适合特定用途，也不保证第三方服务安全可靠。系统更新、权限变化或网络故障可能影响连接、统计和恢复。重要用途请先测试并准备替代方案。'),
    new ToolSection('责任限制与例外', [],
      '在适用法律允许的范围内，除另有书面约定外，开发者和贡献者对使用或无法使用本软件造成的数据丢失、服务中断、收益损失等损害不承担赔偿责任。本声明不排除或限制依法不得免除的责任，包括造成人身损害，以及因故意或重大过失造成对方财产损失的责任。'),
    new ToolSection('开源许可与再分发', [],
      '本项目依 GNU GPL 第 3 版发布。复制、修改和分发时请遵守许可，按要求保留声明并提供对应源码。第三方组件遵循各自许可。修改版、重新签名包和第三方分发渠道请注明来源，避免误认。本声明不增加许可条件，也不限制开源许可授予的权利。'),
    new ToolSection('版本与反馈', [],
      '本声明适用于随附本版本的 FlClash 鸿蒙版。功能和数据处理方式变化时，声明会随版本更新，可在「关于」中查阅。如需了解条款含义或报告问题，请通过项目 GitHub 仓库反馈。请勿在公开讨论中提交真实配置、密钥或备份文件。'),
  ],
}

export function categoryExists(name: string): boolean {
  return name === '搜索工具' || (name !== '工具' && Object.keys(directory).includes(name))
}

export function toolGroups(name: string): ToolSection[] {
  return directory[name] || []
}

interface ToolMatch {
  item: Tool
  rank: number
}

export function searchTools(input: string): Tool[] {
  const query = input.trim().toLowerCase()
  const matches = new Map<string, ToolMatch>()
  for (const key of Object.keys(directory)) {
    for (const group of directory[key]) {
      for (const item of group.items) {
        const label = item.label.toLowerCase()
        const target = item.target.toLowerCase()
        const rank = !query || label === query || target === query ? 0 :
          label.includes(query) || target.includes(query) ? 1 :
          item.terms.toLowerCase().includes(query) ? 2 :
          [key, group.heading, notes[item.target] || ''].join(' ').toLowerCase().includes(query) ? 3 : -1
        if (rank < 0) continue
        const previous = matches.get(item.target)
        if (!previous || rank < previous.rank) matches.set(item.target, { item: item, rank: rank })
      }
    }
  }
  return Array.from(matches.values()).sort((a, b) => a.rank - b.rank).map(entry => entry.item)
}
