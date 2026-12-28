export class DeviceApp {
  bundleName: string = ''
  label: string = ''
  badge?: string
  uid?: number
}

export class DeviceCatalog {
  syncedAt: number = 0
  items: DeviceApp[] = []
}

class CommonApp extends DeviceApp {
  aliases: string = ''

  constructor(label: string, bundle: string, aliases: string = '') {
    super()
    this.label = label
    this.bundleName = bundle
    this.aliases = aliases
  }
}

export const commonApps: CommonApp[] = [
  new CommonApp('浏览器', 'com.huawei.hmos.browser', '华为浏览器 browser'),
  new CommonApp('微信', 'com.tencent.wechat', 'wx weixin wechat'),
  new CommonApp('支付宝', 'com.alipay.mobile.client', 'alipay zfb'),
  new CommonApp('QQ', 'com.tencent.mqq', '企鹅 qq'),
  new CommonApp('抖音', 'com.ss.hm.ugc.aweme', 'douyin'),
  new CommonApp('哔哩哔哩', 'yylx.danmaku.bili', 'b站 bilibili'),
  new CommonApp('应用市场', 'com.huawei.hmsapp.appgallery', '华为应用市场 appgallery'),
  new CommonApp('小红书', 'com.xingin.xhs_hos', 'red xhs'),
  new CommonApp('微博', 'com.sina.weibo.stage', 'weibo'),
  new CommonApp('豆包', 'com.larus.nova.hm'),
  new CommonApp('百度', 'com.baidu.baiduapp'),
  new CommonApp('夸克', 'com.quark.ohosbrowser', 'quark'),
  new CommonApp('QQ浏览器', 'com.tencent.mtthm'),
  new CommonApp('UC浏览器', 'com.uc.mobile'),
  new CommonApp('淘宝', 'com.taobao.taobao4hmos', 'taobao'),
  new CommonApp('京东', 'com.jd.hm.mall', 'jd'),
  new CommonApp('拼多多', 'com.xunmeng.pinduoduo.hos'),
  new CommonApp('闲鱼', 'com.taobao.idlefish4ohos'),
  new CommonApp('美团', 'com.sankuai.hmeituan'),
  new CommonApp('大众点评', 'com.sankuai.dianping'),
  new CommonApp('高德地图', 'com.amap.hmapp', 'amap gaode'),
  new CommonApp('百度地图', 'com.baidu.hmmap'),
  new CommonApp('钉钉', 'com.dingtalk.hmos', 'dingtalk'),
  new CommonApp('腾讯会议', 'com.tencent.meeting.app', 'tencent meeting'),
  new CommonApp('WPS移动版', 'cn.wps.mobileoffice.hap', 'wps office'),
  new CommonApp('QQ邮箱', 'com.tencent.qqmail.hmos'),
  new CommonApp('百度网盘', 'com.baidu.netdisk.hmos', '百度云'),
  new CommonApp('腾讯视频', 'com.tencent.videohm'),
  new CommonApp('爱奇艺', 'com.qiyi.video.hmy'),
  new CommonApp('优酷视频', 'com.youku.next'),
  new CommonApp('QQ音乐', 'com.tencent.hm.qqmusic', 'qq music'),
  new CommonApp('酷狗音乐', 'com.kugou.hmmusic'),
  new CommonApp('喜马拉雅', 'com.ximalaya.ting.xmharmony'),
  new CommonApp('剪映', 'com.lemon.hm.lv'),
  new CommonApp('快手', 'com.kuaishou.hmapp'),
  new CommonApp('今日头条', 'com.ss.hm.article.news'),
  new CommonApp('铁路12306', 'com.chinarailway.ticketingHM', '12306'),
  new CommonApp('滴滴出行', 'com.sdu.didi.hmos.psnger'),
  new CommonApp('携程旅行', 'com.ctrip.harmonynext'),
  new CommonApp('去哪儿旅行', 'com.qunar.hos'),
  new CommonApp('交管12123', 'com.tmri.app.harmony12123'),
  new CommonApp('中国银行', 'com.boc.bocsoft.mbs.personal'),
  new CommonApp('中国工商银行', 'com.icbc.harmonyclient'),
  new CommonApp('中国建设银行', 'com.ccb.mobilebank.hm'),
  new CommonApp('中国农业银行', 'com.bankabc.openharmonyapp.release'),
  new CommonApp('番茄免费小说', 'com.dragon.read.next'),
  new CommonApp('西瓜视频', 'com.ss.hm.article.video'),
  new CommonApp('红果免费短剧', 'com.phoenix.read.next'),
  new CommonApp('唯品会', 'com.vip.hosapp'),
  new CommonApp('阿里巴巴', 'com.alibaba.wireless_hmos'),
  new CommonApp('得物', 'com.dewu.hos'),
  new CommonApp('王者荣耀', 'com.tencent.tmgp.sgame.hw'),
  new CommonApp('和平精英', 'com.tencent.tmgp.pubgmhd.hw'),
  new CommonApp('金铲铲之战', 'com.tencent.jkchess.huawei'),
  new CommonApp('开心消消乐', 'com.happyelements.OhosAnimal'),
  new CommonApp('地铁跑酷', 'com.kiloo.subwaysurf.huaweihm'),
  new CommonApp('图库', 'com.huawei.hmos.photos'),
  new CommonApp('文件管理', 'com.huawei.hmos.filemanager', '文件管理器'),
  new CommonApp('文件管理', 'com.huawei.hmos.files', '文件管理器'),
  new CommonApp('日历', 'com.huawei.hmos.calendar'),
  new CommonApp('联系人', 'com.ohos.contacts'),
  new CommonApp('设置', 'com.huawei.hmos.settings'),
]

export class AppRow extends DeviceApp {
  synced: boolean = false
  common: boolean = false
  keywords: string = ''
  rowKey: string = ''
  position: number = 0
}

function isIcon(value: string): boolean {
  return typeof value === 'string' && value.length >= 100 && value.length <= 65536 && value.length % 4 === 0 &&
    value.startsWith('iVBORw0KGgoAAAANSUhEUgAAAGAAAABgCAYA') && /^[A-Za-z0-9+/]+={0,2}$/.test(value) &&
    /(?:AElFTkSuQmCC|SUVORK5CYII=|JRU5ErkJggg==)$/.test(value)
}

export function parseCatalog(raw: string, valid: (name: string) => boolean, now: number,
  previous: DeviceCatalog = new DeviceCatalog()): DeviceCatalog {
  const items = JSON.parse(raw) as DeviceApp[]
  if (!Array.isArray(items) || !items.length || items.length > 12000) throw new Error('catalog')
  const catalog = new DeviceCatalog()
  const retained = new Map<string, string>()
  for (const old of previous.items) {
    if (old.badge) retained.set(old.bundleName, old.badge)
  }
  let budget = 1536 * 1024
  const seen = new Set<string>()
  for (const input of items) {
    if (!input || typeof input.bundleName !== 'string' || !valid(input.bundleName) || seen.has(input.bundleName)) continue
    const app = new DeviceApp()
    app.bundleName = input.bundleName
    if (input.uid !== undefined && Number.isSafeInteger(input.uid) && input.uid > 0 &&
      input.uid <= 2147483647) app.uid = input.uid
    if (typeof input.label === 'string') {
      app.label = input.label.replace(/[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202e\u2066-\u2069]/g, '').trim().slice(0, 80)
    }
    if (typeof input.badge === 'string' && input.badge.length <= budget && isIcon(input.badge)) {
      app.badge = input.badge
      budget -= input.badge.length
    }
    seen.add(app.bundleName)
    catalog.items.push(app)
  }
  if (!catalog.items.length) throw new Error('catalog')
  for (const app of catalog.items) {
    const existing = retained.get(app.bundleName)
    if (!app.badge && existing && existing.length <= budget && isIcon(existing)) {
      app.badge = existing
      budget -= existing.length
    }
  }
  catalog.syncedAt = now
  return catalog
}

export function appRows(catalog: DeviceCatalog, selected: string[]): AppRow[] {
  const index = new Map<string, AppRow>()
  for (const app of commonApps) {
    const row = new AppRow()
    row.common = true
    row.bundleName = app.bundleName
    row.label = app.label
    row.keywords = app.label + ' ' + app.aliases
    index.set(row.bundleName, row)
  }
  for (const app of catalog.items) {
    const row = index.get(app.bundleName) || new AppRow()
    row.synced = true
    row.badge = app.badge
    row.bundleName = app.bundleName
    row.label = app.label || row.label || app.bundleName
    index.set(row.bundleName, row)
  }
  for (const name of selected) {
    if (index.has(name)) continue
    const row = new AppRow()
    row.bundleName = name
    row.label = '清单外应用'
    index.set(name, row)
  }
  const chosen = new Set<string>(selected)
  // Stable rank buckets keep the original common-app and device order within each group.
  const groups: AppRow[][] = [[], [], [], []]
  index.forEach((row: AppRow) => {
    row.keywords = (row.keywords + ' ' + row.label + ' ' + row.bundleName).toLowerCase()
    const rank = chosen.has(row.bundleName) ? 0 : row.synced ? (row.common ? 1 : 2) : 3
    groups[rank].push(row)
  })
  return groups[0].concat(groups[1], groups[2], groups[3])
}

export function filterApps(rows: AppRow[], view: string, query: string, selected: string[]): AppRow[] {
  const q = query.toLowerCase().trim()
  const chosen = view === 'selected' ? new Set<string>(selected) : undefined
  return rows.filter((row: AppRow) => {
    if (chosen && !chosen.has(row.bundleName)) return false
    if (view === 'common' && !row.common) return false
    if (view === 'synced' && !row.synced) return false
    return !q || row.keywords.includes(q)
  })
}

// Owned by one editor. The arrays contain references to the same rows, not copies of icon data.
export class AppDirectory {
  iconCount: number = 0
  combined: boolean = false
  count: number = 0
  private nextKey: number = 0
  private byBundle: Map<string, AppRow> = new Map<string, AppRow>()
  private all: AppRow[] = []
  private common: AppRow[] = []
  private synced: AppRow[] = []
  private lastView: string = ''
  private lastQuery: string = ''
  private matches: AppRow[] = []

  update(catalog: DeviceCatalog, selected: string[]): void {
    const rows = appRows(catalog, selected)
    const index = new Map<string, AppRow>()
    const common: AppRow[] = []
    const synced: AppRow[] = []
    let icons = 0
    for (let i = 0; i < rows.length; i++) {
      const row = rows[i]
      const previous = this.byBundle.get(row.bundleName)
      // AppIcon holds the original row. Recreate it when artwork changes, even at the same timestamp.
      if (previous && previous.label === row.label && previous.synced === row.synced &&
        previous.common === row.common && previous.badge === row.badge) {
        row.rowKey = previous.rowKey
      } else {
        row.rowKey = (++this.nextKey).toString()
      }
      row.position = i
      index.set(row.bundleName, row)
      if (row.common) common.push(row)
      if (row.synced) synced.push(row)
      if (row.badge) icons++
    }
    this.all = rows
    this.byBundle = index
    this.common = common
    this.synced = synced
    this.iconCount = icons
    this.combined = synced.length > 0 || rows.length > common.length
    this.count = rows.length
    this.lastView = ''
    this.lastQuery = ''
    this.matches = []
  }

  search(view: string, query: string, selected: Set<string>): AppRow[] {
    const q = query.toLowerCase().trim()
    if (view === 'selected') {
      // Up to 256 selected bundles, independent of the device directory size.
      const found: AppRow[] = []
      selected.forEach((name: string) => {
        const row = this.byBundle.get(name)
        if (row && (!q || row.keywords.includes(q))) found.push(row)
      })
      return found.sort((a: AppRow, b: AppRow) => a.position - b.position)
    }
    if (view === this.lastView && q === this.lastQuery) return this.matches
    let candidates = view === 'common' ? this.common : view === 'synced' ? this.synced : this.all
    if (view === this.lastView && this.lastQuery && q.startsWith(this.lastQuery)) candidates = this.matches
    this.lastView = view
    this.lastQuery = q
    this.matches = q ? candidates.filter((row: AppRow) => row.keywords.includes(q)) : candidates
    return this.matches
  }
}

// A synced name is only a hint. UIDs may be shared or reassigned after reinstall.
export function trafficNames(catalog: DeviceCatalog, now: number): Map<string, string> {
  const names = new Map<string, string>()
  if (!(catalog.syncedAt > 0 && catalog.syncedAt <= now && now - catalog.syncedAt < 7 * 86400000)) return names
  for (const item of catalog.items) {
    if (!item.uid) continue
    const key = 'UID ' + item.uid
    names.set(key, names.has(key) ? '' : item.label || item.bundleName)
  }
  return names
}
