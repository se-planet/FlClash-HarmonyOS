import { changeHistory } from '../storage/HistoryStore'
import { AppFeedback, FeedbackCard } from '../ui/Feedback'
import { KernelEvent, eventTitle } from '../domain/KernelHealth'
import { Destination, inspectChanges } from '../domain/SubscriptionDiff'
import { ExtractRow, extractRows, RecoveryRow, recoveryRows } from '../features/settings/Recovery'
import { kernelLabel } from '../domain/KernelPolicy'
import { switchChecked } from '../features/settings/KernelSwitch'
import { commitRefresh, readSchedules, writeSchedules } from '../storage/SubscriptionTransaction'
import { LibraryTransfer } from '../ui/LibraryTransfer'
import { customResolvers } from '../domain/Network'
import { checkTransfer } from '../storage/PortableCatalog'
import { CatalogCopy, HistoryEntry } from '../storage/CommitJournal'
import { compareParameters } from '../platform/Core'
import { assessUpdate, UpdateRisk, nodeTrustTitle, nodeTrustHelp, vpnPrompt, restoreTrust } from '../domain/UpdateRisk'
import { profileChanges, ProfileChanges } from '../domain/ProfileChanges'
import { UpdateSchedule, scheduleFor, reschedule, nextCheck } from '../domain/UpdateSchedule'
import { runDueUpdate } from '../features/profiles/RunDueUpdate'
import { prepareUpdate, SubscriptionUpdate } from '../features/profiles/UpdateSubscription'
import { pendingFields, networkLabel, versionStatus } from '../domain/EffectiveSettings'
import { BusinessError, deviceInfo, pasteboard } from '@kit.BasicServicesKit'
import { accessibility } from '@kit.AccessibilityKit'
import { connection } from '@kit.NetworkKit'
import { CommonModifier, uiMaterial, LengthMetrics } from '@kit.ArkUI'
import { notificationManager } from '@kit.NotificationKit'
import { common } from '@kit.AbilityKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import { util } from '@kit.ArkTS'
import { nodeTile } from '../features/proxy/NodeTile'
import { Foreground } from '../runtime/Foreground'
import { OfflineProbe } from '../runtime/OfflineProbe'
import { DelaySummary, mergeDelays, nodeTone, protocolLabel } from '../domain/NodeResults'
import { NodePresentation } from '../domain/NodePresentation'
import { Panes } from '../ui/FoldLayout'
import { noticePages, noticeDocuments, NoticeDocument } from '../ui/NoticePages'
import { dockClearance, dockHeight, dockMargin, frameFor, DockFrame, dockFrame } from '../ui/WindowLayout'
import { DockItem, DockPreview, dockLight } from '../ui/DockItem'
import { NetworkSettings } from '../features/settings/NetworkSettings'
import { GeoResource } from '../features/settings/GeoResource'
import { ProviderCenter } from '../features/proxy/ProviderCenter'
import { RuleScript } from '../features/rules/RuleScript'
import { NodeCheck } from '../features/proxy/NodeCheck'
import { BackupCenter } from '../features/settings/BackupCenter'
import { AppDialog } from '../ui/AppDialog'
import { checkRoute } from '../platform/Reachability'
import { Layout, Point, ProbeItem, Snapshot, TrafficSummary, Flow, accepting, bytes, modules, services,
  sites, defaultProbeUrl, serviceTitles, probeLabel, probeUrl, siteTitle, siteKey, siteLimit, upgradeLayout, dashboardTabs, batchAction } from '../domain/Dashboard'
import { DETAIL_TESTED } from '../runtime/DetailChannel'
import { resetPages } from '../features/activity/RequestList'
import { EventRow, Observation } from '../runtime/Observation'
import { toolGroups, ToolSection } from '../features/settings/ToolCatalog'
import { FirstUse } from '../features/home/FirstUse'
import { Home } from '../features/home/Home'
import { ProfileSort } from '../features/profiles/ProfileSort'
import { scanSubscription, ProfileBatch } from '../features/profiles/ProfileImport'
import { UsageDay, UsageBook, addSample } from '../domain/Usage'
import { TrafficStats } from '../features/activity/TrafficStats'
import { ProfileList } from '../features/profiles/ProfileList'
import { glyph, overflowGlyph } from '../ui/Controls'
import { Connections, Listing, Logs, FlowDetails } from '../features/activity/Activity'
import { SettingsList, ToolCategory, isToolCategory, notes } from '../features/settings/SettingsList'
import { acceptCatalog } from '../storage/AppCatalogStore'
import { HomeProfile, groupRules, pickedNode, setSubscriptionName, editLibrary, editProfile, retainedPicks, routesChanged,
  favoriteTarget, selectedPhase, sessionView, runtimeProfile, keepVersion, current, reconcile, describe, Details, Group,
  Library, Payload, Profile, Receipt, Summary, Routing, ruleExit, routePath, scopeLabel } from '../domain/State'
import { identifySubscription } from '../domain/Subscription'
import { core, id, kernelMode, profileRequest, SanitizedSubscription } from '../platform/Core'
import { download, localFile, sample, recognizeImport, ImportSource, ImportCandidate } from '../platform/Import'
import { inspectExit } from '../platform/Exit'
import { Vault } from '../storage/Vault'
import { RuleCenter } from '../features/rules/RuleCenter'
import { Session } from '../runtime/Session'
import { NetworkRecovery } from '../runtime/NetworkRecovery'
import { RestartPlan } from '../runtime/NetworkFacts'
import { ScreenLease } from '../platform/ScreenLease'
import { ChangeFeed } from '../platform/ChangeFeed'

const ABOUT: string = '关于 FlClash'
const titles: string[] = ['仪表盘', '代理', '配置', '工具']
const icons: Resource[] = [$r('app.media.ic_house'), $r('app.media.ic_policy'), $r('app.media.ic_folder'), $r('app.media.ic_settings')]
const modes: string[] = ['rule', 'global', 'direct']
const labels: string[] = ['规则', '全局', '直连']
const states: Record<string, string> = {
  'idle': '未连接', 'starting': '正在连接', 'active': 'VPN 已启动', 'failed': '连接未完成',
  'stopping': '正在断开', 'changing': '等待内核确认', 'unknown': '状态待确认'
}
const ink: Resource = $r('app.color.ink')
const muted: Resource = $r('app.color.muted')
const accent: Resource = $r('app.color.accent')
const card: Resource = $r('app.color.card')
const tint: Resource = $r('app.color.tint')
const surface: Resource = $r('app.color.surface')
const danger: Resource = $r('app.color.danger')

function stamp(at: number): string {
  const t = new Date(at)
  return (t.getMonth()+1) + '月' + t.getDate() + '日 ' + t.getHours().toString().padStart(2, '0') + ':' +
    t.getMinutes().toString().padStart(2, '0')
}

function copy<T>(obj: T): T { return JSON.parse(JSON.stringify(obj)) as T }

@Entry
@Component
struct Index {
  private readonly noProfile: Profile = new Profile()
  private nodes: NodePresentation = new NodePresentation()
  private lastSnapshot?: Snapshot
  private liveDelays?: ProbeItem[]
  private lastWebsites?: ProbeItem[]
  private lastServices?: ProbeItem[]
  private networkRead: number = 0
  private vault: Vault = new Vault()
  private session: Session = new Session(this.vault)
  private networkRecovery: NetworkRecovery = new NetworkRecovery(this.vault)
  @State private recoveryPrompt: string = ''
  private screenLease: ScreenLease = new ScreenLease()
  private tabs: TabsController = new TabsController()
  private readonly dockStyle: CommonModifier = new CommonModifier()
  @State private page: number = 0
  @State private tabIds: number[] = [0, 2, 3]
  @State private localAddress: string = ''
  private receiptFeed: ChangeFeed = new ChangeFeed()
  private foreground: Foreground = new Foreground(() => { this.readNetwork(); if (!this.locked()) this.receiptFeed.poll(); if (this.protection) this.updateProtection(); this.checkDue() }, () => { this.refresh() })
  private reading: boolean = false
  private refreshAgain: boolean = false
  private recheckAgain: boolean = false
  private material?: uiMaterial.ImmersiveMaterial
  private viewport: number = 356
  private payload: Payload = new Payload()
  private mounted: boolean = true
  private visible: boolean = true
  private visit: number = 0
  private appDraft: boolean = false
  @State private lib: Library = new Library()
  @State private receipt: Receipt = new Receipt()
  @State @Watch('syncTimers') private phase: string = 'idle'
  @State private reason: string = ''
  @State private historical: HistoryEntry[] = []
  @State private historyInspected: boolean = false
  @State private canInspect: boolean = false
  @State private ready: boolean = false
  @State private busy: boolean = false
  @State private ruleSection: string = ''
  @State private highlightedTab: number = 0
  @State private reduceMotion: boolean = false
  @State private panel: string = ''
  @State private focusId: string = ''
  @State private kind: string = ''
  @State private title: string = ''
  @State private input: string = ''
  @State private error: string = ''
  @State private cleanedTransportTrust: number = 0
  @State private nodeSkipCount: number = 0

  private async catalog(persistUpgrade: boolean = false): Promise<Library> {
    return persistUpgrade ? this.vault.openLibrary() : this.vault.library()
  }
  @State private updateRisk: UpdateRisk = new UpdateRisk()
  @State private changes: ProfileChanges = new ProfileChanges()
  private previewBase: string = ''
  private previewTarget: string = ''
  @State private previewNotice: string = ''
  @State private inspection: string = ''
  @State private moreNodes: boolean = false
  private inspectedNodes: number = 0
  @State private showChanges: boolean = false
  @State private pending: Profile = new Profile()
  @State private filter: string = ''
  @State private onlyStars: boolean = false
  @State private hideFailed: boolean = false
  @State private located: string = ''
  @State private waitingNodes: Set<string> = new Set<string>()
  @State private lastDelayAt: number = 0
  private latencyJob?: OfflineProbe
  private latencyContext: string = ''
  private measurementNet: number = -1
  @State private limit: number = 40
  @State private glassAvailable: boolean = false
  @State private check: string = '尚未运行'
  @State private lastExit: string = ''
  @State private checkingExit: boolean = false
  @State private notices: boolean = false
  private legal: string[] = []
  private legalTitle: string = ''
  @State private legalPage: number = 0
  @State private dock: DockFrame = dockFrame(356, 3, 0)
  @State private previewWidth: number = 0
  @State private split: boolean = false
  @State private shortWindow: boolean = false
  @StorageLink('jump') @Watch('receiveJump') jump: string = ''
  @StorageLink('importInput') importInput: string = ''
  @StorageProp('windowPanes') panes: Panes = new Panes()
  @State private lowHeight: boolean = false


  private observe: Observation = new Observation(this.vault, () => this.syncView())
  private layoutQueue: Promise<void> = Promise.resolve()
  private trail: string[] = []
  private offsets: number[] = []
  private scrollPanel: Scroller = new Scroller()
  private homeScroll: Scroller = new Scroller()
  private directSection: string = ''
  @State private scopeOwner: string = ''
  private failedRevision: string = ''
  @State private extractItems: ExtractRow[] = []
  @State private extractCount: number = 12
  private extractSource: RecoveryRow = new RecoveryRow('', '')
  @State private copies: RecoveryRow[] = []
  @State private copyStatus: string = ''
  private copyRead: number = 0
  @State private kernel: number = kernelMode()
  @State private incidents: KernelEvent[] = []
  @State private held: boolean = false
  @State private cooling: boolean = false
  @State private protection: string = ''
  private checkedEpoch: string = ''
  @State private kernelHint: string = ''
  @State private restartCopy: string = ''
  @State private restartUnreadable: boolean = false
  private failedOp: string = ''
  private failedKey: string = ''
  private failedDns: string[] = []
  private failedDual: boolean = false
  private restarting: string = ''
  private restartId: string = ''
  private restartRevision: string = ''
  private stopToken: string = ''
  private restartPlan?: RestartPlan
  private restartVisit: number = -1
  private lastNetwork: number = 0
  private defaultNet: number = -1
  private lastEvent?: EventRow
  private lastGeneration: number = 0
  @State private compact: boolean = false
  @State private proxySheet: boolean = false
  @State private proxyOpen: string[] = []
  @State private collapsedSingleGroup: string = ''
  @State private proxyBrowse: string = ''
  @State private proxyQuickGroup: string = ''
  @State private proxyQuickQuery: string = ''
  @State private proxySearch: boolean = false
  @State private proxySearchOpen: string[] = []
  @State private proxyTabs: boolean = false
  @State private proxySpacing: number = 1
  @State private proxySize: number = 1
  @State private proxyIcons: number = 0
  @State private proxyProbe: string = ''
  private openProxyAfterSummary: boolean = false
  @State private feedbackSource: string = ''
  @State private profileSheet: boolean = false
  @State private editingHome: boolean = false
  @State private disclosure: boolean = true
  @State private usageDays: UsageDay[] = []
  private book: UsageBook = new UsageBook()
  private usageFlush: number = 0
  @State private usageReady: boolean = false
  private usageDirty: boolean = false
  @State private layout: Layout = new Layout()
  @State private savedLayout: boolean = false
  @State private view: Snapshot = new Snapshot()
  @State private chart: Point[] = []
  @State private delays: ProbeItem[] = []
  @State private websiteResults: ProbeItem[] = []
  @State private serviceResults: ProbeItem[] = []
  @State private logRevision: number = 0
  @State private logRows: EventRow[] = []
  @State private progress: string = ''
  @State private feedback: string = ''
  @State private collecting: boolean = false
  @State private channelUnavailable: boolean = !DETAIL_TESTED
  private captureEpoch: string = ''
  private captureOp: string = ''
  @State private listing: Listing = new Listing()
  @State private flow: Flow = new Flow()
  @State private flowEpoch: string = ''
  @State private seed: string = ''
  @State private seedKind: string = ''
  @State private network: string = '待确认'
  @State private newSite: string = ''
  @State private editSite: number = -1
  @State private serviceTab: boolean = false
  @State private settingsQuery: string = ''
  @State private profileNote: string = ''
  @State private schedules: UpdateSchedule[] = []
  private updatingDue: boolean = false
  @State private updateResults: string[] = []
  @State private multi: boolean = false
  @State private marked: string[] = []
  @State private inspected: string = ''
  @State private groupQuery: string = ''
  @State private failedFrom: string = ''
  @State private narrow: boolean = false

  private flushUsage(): void {
    if (!this.usageReady || !this.usageDirty) return
    this.usageDirty = false
    this.usageFlush = Date.now()
    this.vault.save('usage', this.book).catch(() => {
      this.usageDirty = true
      if (this.mounted && this.visible) this.toast('本次流量统计未保存')
    })
  }

  private syncView(): void {
    if (!this.mounted) return
    if (this.lastSnapshot !== this.observe.view) {
      this.lastSnapshot = this.observe.view
      this.view = this.observe.view
      if (this.usageReady && addSample(this.book, this.view.epoch, this.view.at, this.view.tx, this.view.rx,
        this.view.proxyTx, this.view.proxyRx)) {
        this.usageDays = this.book.days
        this.usageDirty = true
        if (Date.now() - this.usageFlush >= 30000) this.flushUsage()
      }
      this.chart = this.observe.trend.window(this.layout.period, Date.now())
    }
    if (this.panel === '连接详情' && this.flowEpoch === this.view.epoch && !this.flow.end) {
      const active = this.view.flows.find((r: Flow) => r.id === this.flow.id)
      const updated = this.view.history.find((r: Flow) => r.id === this.flow.id) || active
      if (updated) this.flow = copy(updated)
    }
    if (this.collecting) {
      this.channelUnavailable = this.observe.detailUnavailable
      if (this.listing.offset > 0 && this.view.details && this.view.gap === 'resync' && this.view.pageVersion === 0) {
        resetPages(this.listing)
      }
      if (this.channelUnavailable || (!this.view.details && this.flowEpoch)) {
        this.flow = new Flow()
        this.flowEpoch = ''
      }
    }
    if (this.phase !== 'active') this.liveDelays = undefined
    else if (this.liveDelays !== this.observe.delays) {
      this.liveDelays = this.observe.delays
      this.lastDelayAt = this.observe.lastDelayAt
      this.delays = this.observe.delays
    }
    if (this.lastWebsites !== this.observe.websites) {
      this.lastWebsites = this.observe.websites
      this.websiteResults = this.observe.websites
    }
    if (this.lastServices !== this.observe.services) {
      this.lastServices = this.observe.services
      this.serviceResults = this.observe.services
    }
    if (this.lastEvent !== this.observe.events[0] || (!this.observe.events.length && this.logRows.length)) {
      this.lastEvent = this.observe.events[0]
      this.logRows = this.observe.events.slice()
    }
    if (!this.latencyJob) {
      if (!this.observe.progress) this.proxyProbe = ''
      this.progress = this.observe.progress
      if (this.phase === 'active' || this.feedbackSource !== 'delay') this.feedback = this.observe.message
    }
  }

  private pinMeasurementNetwork(netId: number, continuing: boolean = false): void {
    // A default-network lookup started before VPN teardown can return after the probe's physical check.
    this.networkRead++
    if (this.measurementNet >= 0 && this.measurementNet !== netId) {
      if (continuing) throw new Error('network')
      this.delays = []
      this.lastDelayAt = 0
    }
    this.measurementNet = netId
  }

  private async readNetwork(): Promise<void> {
    if (!this.visible || Date.now() - this.lastNetwork < 1000) return
    const read = ++this.networkRead
    this.lastNetwork = Date.now()
    try {
      const net = await connection.getDefaultNet()
      const cap = await connection.getNetCapabilities(net)
      if (!this.mounted || read !== this.networkRead) return
      // The last displayed network may be a VPN. Compare only with the network that ran the offline probes.
      if (!this.locked() && this.defaultNet >= 0 && this.defaultNet !== net.netId) this.pathResult = ''
      if (!this.locked() && this.measurementNet >= 0 && (this.measurementNet !== net.netId ||
        cap.bearerTypes.includes(connection.NetBearType.BEARER_VPN))) {
        const measured = !!this.latencyJob || this.delays.length > 0
        this.clearTests()
        if (measured) {
          this.feedbackSource = 'delay'
          this.feedback = '网络已切换，旧延迟已清除，请重新测速'
        }
      }
      this.defaultNet = net.netId
      if (!this.lib.privacy && !this.layout.hidden.includes('内网 IP')) {
        connection.getConnectionProperties(net).then((props: connection.ConnectionProperties) => {
          if (!this.mounted || this.lib.privacy || read !== this.networkRead) return
          this.localAddress = props.linkAddresses.map((v: connection.LinkAddress) => v.address.address).join(' · ')
        }).catch(() => { if (read === this.networkRead) this.localAddress = '' })
      } else this.localAddress = ''
      this.network = cap.bearerTypes.includes(connection.NetBearType.BEARER_VPN) ? 'VPN' :
        cap.bearerTypes.includes(connection.NetBearType.BEARER_WIFI) ? 'WLAN' :
        cap.bearerTypes.includes(connection.NetBearType.BEARER_CELLULAR) ? '移动网络' : '其他网络'
    } catch {
      if (!this.mounted || read !== this.networkRead) return
      if (!this.locked() && (this.latencyJob || this.delays.length)) {
        this.clearTests()
        this.feedbackSource = 'delay'
        this.feedback = '暂时无法核对当前网络，请重新测速'
      }
      this.defaultNet = -1
      this.localAddress = ''
      this.network = '未取得网络信息'
    }
  }

  private cancelLatency(): void {
    if (this.latencyJob) {
      this.latencyJob.cancel()
      this.latencyJob = undefined
      this.proxyProbe = ''
      this.waitingNodes = new Set<string>()
      this.progress = ''
      this.feedback = '已停止测速，保留已完成的结果'
    } else if (this.progress && this.feedbackSource === 'delay') this.observe.cancel()
  }

  private delayContext(): string {
    const p = this.shown()
    return p.id + '/' + p.info.revision + '/' + this.layout.url
  }

  private async probeNodes(names: string[]): Promise<void> {
    if (this.progress || this.busy || !this.ready || !names.length) return
    if (this.lib.privacy) { this.toast('请先关闭名称隐藏'); return }
    if (this.phase === 'active') { this.request('delay', names); return }
    if (this.locked()) { this.toast('请等待 VPN 状态确认'); return }
    const p = this.shown()
    if (!p.id || p.source === '示例') { this.toast('离线示例无法测速，请使用实际配置'); return }
    const selected = Array.from(new Set<string>(names))
    let job = new OfflineProbe(this.getUIContext().getHostContext()!.cacheDir, this.probeDoh)
    this.latencyJob = job
    this.latencyContext = this.delayContext()
    this.waitingNodes = new Set<string>(selected)
    this.delays = this.delays.filter((r: ProbeItem) => !this.waitingNodes.has(r.name))
    if (!this.delays.length) this.lastDelayAt = 0
    this.feedbackSource = 'delay'
    this.progress = '测速中 0 / ' + selected.length
    this.feedback = ''
    const counts = new DelaySummary()
    let nameMismatch = false
    let denied = false
    try {
      // Keep long probes within the native 360 s disposable session.
      const timeout = this.layout.nodeTimeoutMs
      const limit = timeout > 5000 ? 96 : 128
      for (let offset = 0; offset < selected.length; offset += limit) {
        if (this.latencyJob !== job || this.latencyContext !== this.delayContext()) return
        const run: OfflineProbe = offset === 0 ? job : new OfflineProbe(this.getUIContext().getHostContext()!.cacheDir, this.probeDoh)
        this.latencyJob = run
        job = run
        await run.check(this.vault, p, selected.slice(offset, offset + limit), this.layout.url, (rows: ProbeItem[], probes: ProbeItem[]) => {
          if (!this.mounted || this.latencyJob !== run || this.lib.privacy || this.locked() || this.latencyContext !== this.delayContext()) return
          this.delays = mergeDelays(this.delays, rows)
          counts.addFrame(rows, probes)
          if (rows.some((r: ProbeItem) => r.status === 'tlsName')) nameMismatch = true
          if (rows.some((r: ProbeItem) => r.status === 'dialDenied')) denied = true
          if (rows.some((r: ProbeItem) => r.status !== 'skipped')) this.lastDelayAt = Date.now()
          rows.forEach((row: ProbeItem) => { this.waitingNodes.delete(row.name) })
          this.progress = '测速中 ' + counts.done + ' / ' + selected.length + ' · 可用 ' + counts.ok
        }, timeout, (netId: number) => {
          if (!this.mounted || this.latencyJob !== run || this.lib.privacy || this.locked() ||
            this.latencyContext !== this.delayContext()) throw new Error('expired')
          this.pinMeasurementNetwork(netId, counts.checked > 0)
        })
        if (this.latencyJob !== run) return
      }
      this.feedback = counts.message()
      if (!counts.ok && nameMismatch) {
        this.feedback += '。检测到证书域名不符，请向服务商核对节点和 DNS 证书。'
      } else if (!counts.ok && denied && !this.probeDoh) {
        this.feedback += '。连接被拒。若系统 DNS 返回虚拟地址，可在测速设置中试用加密 DNS。'
      }
    } catch (err) {
      if (this.latencyJob !== job) return
      const code = (err as Error).message
      if (['conflict', 'network', 'expired', 'networkCheck', 'dns'].includes(code)) {
        this.measurementNet = -1
        this.delays = []
        this.lastDelayAt = 0
      }
      this.feedback = code === 'conflict' ? '系统已有 VPN，请先断开' : code === 'network' ? '网络发生变化，已停止测速。网络稳定后请重新测速，或先筛选少量节点。' :
        code === 'networkCheck' ? '暂时无法核对当前网络，已停止测速' :
        code === 'socketBind' ? '网络绑定失败，已停止测速' :
        code === 'timeout' ? '测速等待超时，请重试' : '测速失败 · ' + describe(code)
    } finally {
      if (this.latencyJob === job) {
        this.latencyJob = undefined
        this.proxyProbe = ''
        this.waitingNodes = new Set<string>()
        this.progress = ''
      }
    }
  }

  private testAction(kind: string): string {
    return batchAction(kind, this.phase, this.lib.privacy, this.progress ? this.feedbackSource : '',
      kind === 'site' ? this.layout.websites.length : services.length)
  }

  private toggleTests(kind: string): void {
    const action = this.testAction(kind)
    if (action === 'cancel') this.observe.cancel()
    else if (action === 'start') this.request(kind, kind === 'site' ? this.layout.websites : services)
  }

  private request(kind: string, names: string[], target: string = ''): void {
    if (this.phase !== 'active' || !accepting(this.view, this.receipt.epoch, this.receipt.op, Date.now())) {
      this.toast(this.phase === 'active' ? '等待本次连接的监测快照' : '请连接 VPN 后再测试')
      return
    }
    if (this.progress) { this.toast('请先结束当前检测'); return }
    if (kind !== 'disconnect' && this.lib.privacy) { this.toast('请先在工具的主题设置中关闭名称隐藏'); return }
    if (!names.length && kind !== 'disconnect') return
    if (kind !== 'delay') this.proxyProbe = ''
    this.feedbackSource = kind
    this.observe.request(kind, names, this.mode() === 'direct' ? 'DIRECT' : this.group().name, this.layout.url, target,
      this.layout.nodeTimeoutMs)
  }

  private confirmClose(target: string): void {
    if (target !== 'all' && target !== 'history' && (this.flowEpoch !== this.receipt.epoch || !target)) {
      this.toast('原会话已结束')
      return
    }
    const epoch = this.receipt.epoch
    AppDialog.warning(this.getUIContext(), {
      title: target === 'history' ? '清空关闭记录？' : target === 'all' ? '关闭全部活跃连接？' : '关闭此连接？',
      message: target === 'history' ? '只清空当前会话的历史。' : '进行中的请求会中断，VPN 仍会保持开启。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: target === 'history' ? '清空记录' : target === 'all' ? '关闭全部' : '关闭连接', action: () => {
        if (epoch !== this.receipt.epoch || this.phase !== 'active') { this.toast('原会话已结束'); return }
        this.request('disconnect', [], target)
        if (this.panel === '连接详情') this.back()
      } }
    })
  }

  private toast(message: string): void {
    if (this.mounted && this.visible) AppFeedback.toast(this.getUIContext(), message, this.shortWindow)
  }

  private readViewPreferences(): void {
    this.proxyTabs = this.layout.proxyTabs
    this.proxySpacing = this.layout.proxySpacing
    this.proxySize = this.layout.proxySize
    this.proxyIcons = this.layout.proxyIcons
    this.updateDock()
    this.updateMaterial()
  }

  private appearance(): void {
    try {
      this.getUIContext().getHostContext()!.getApplicationContext().setColorMode(this.layout.theme)
    } catch { this.toast('无法调整外观') }
  }

  private persist(): void {
    const next = copy(this.layout)
    this.layout = next
    this.validateMeasurements()
    this.layoutQueue = this.layoutQueue.then(() => this.vault.save('dashboard', next)).catch(() => { this.toast('布局未保存') })
  }

  private prefer(key: string, value: number): void {
    if (key === 'theme') { this.layout.theme = value; this.appearance() }
    if (key === 'period') {
      this.layout.period = value
      this.chart = this.observe.trend.window(value, Date.now())
    }
    if (key === 'start') this.layout.start = value
    if (key === 'sort') this.layout.sort = value
    this.persist()
  }

  private draft(): Profile { return current(this.lib.profiles, this.shown().id) || this.shown() }
  private changed(): boolean {
    return this.phase === 'active' && this.draft().info.revision !== this.receipt.revision
  }
  private pendingSettings(): string[] {
    if (this.phase !== 'active' || !this.receipt.id || this.draft().id !== this.receipt.id) return []
    return pendingFields(this.changed(), this.receipt.dnsServers, this.lib.dnsServers, this.receipt.ipv6, this.lib.ipv6)
  }
  private result(name: string): string {
    const found = this.nodes.result(this.delays, name)
    if (found?.status === 'skipped') return '已跳过'
    return found ? probeLabel(found, false) : ''
  }
  private leaf(): string {
    if (this.mode() === 'direct') return 'DIRECT'
    const p = this.shown()
    const g = this.group()
    if (g.kind === 'load-balance') return '负载均衡 · 多个出口'
    const path = routePath(p, g.name, this.phase === 'active' ? this.receipt.state.picks : p.picks, this.phase === 'active')
    return path[path.length - 1] || '待选择'
  }

  private destination(name: string): void {
    if (name === 'power') this.power()
    else if (name === '快捷代理') {
      if (this.lib.privacy) { this.toast('请先在主题中关闭隐藏名称'); return }
      if (!this.shown().id) { this.open('添加配置'); return }
      if (this.mode() === 'direct') { this.toast('切换到规则或全局后可选择节点'); return }
      this.prepareProxyQuick()
      if (this.profileSheet) {
        this.openProxyAfterSummary = true
        this.profileSheet = false
      } else this.proxySheet = true
    } else if (name === '当前配置详情') {
      if (this.locked()) { this.open('连接诊断'); return }
      this.focusId = this.selected().id
      this.open(this.focusId ? '配置详情' : '添加配置')
    } else if (name === '配置摘要') {
      if (!this.shown().id) this.open('添加配置')
      else this.profileSheet = true
    } else if (name === '单独更新') {
      const p = this.draft()
      if (p.source !== '订阅' || !p.id || this.busy) return
      this.focusId = p.id
      this.work(() => this.preview('订阅', true))
    } else if (name === '服务状态') { this.serviceTab = true; this.open('网络测试') }
    else if (name === '添加卡片') this.open('首页布局')
    else if (name === '代理') this.go(1)
    else if (name === '订阅') this.go(2)
    else if (name === '设置') this.go(3)
    else if (name === '规则') this.rules()
    else if (name === '添加直连域名') { this.seed = ''; this.seedKind = ''; this.rules('添加规则') }
    else if (name === '按应用分流') this.rules(name)
    else if (name === '选择节点') { this.filter = ''; this.onlyStars = false; this.hideFailed = false; this.located = ''; this.limit = 40; this.open(name) }
    else if (name === '规则入口') {
      if (this.mode() !== 'rule') { this.toast('请先切回规则模式'); return }
      this.groupQuery = ''
      this.open(name)
    } else if (name === '延迟排序') { this.prefer('sort', 1); this.go(1) }
    else if (name === '测当前') {
      const target = this.mode() === 'direct' ? 'DIRECT' :
        this.phase === 'active' ? this.group().name : this.chosen(this.group())
      this.probeNodes([target])
    }
    else if (name === '添加网站') this.siteEdit(-1)
    else if (name === '全部网站') { this.serviceTab = false; this.open('网络测试') }
    else if (name === '检查出口') this.checkExit()
    else if (name === '检查IPv6出口') this.checkExit(true)
    else if (name === 'cancelNext') this.work(() => this.select(this.draft()))
    else this.open(name)
  }

  private askRestart(p: Profile): void {
    if (this.phase !== 'active' || this.busy || p.source === '示例') return
    const plan = new RestartPlan(this.receipt, p, this.lib)
    const visit = this.visit
    AppDialog.show(this.getUIContext(), {
      title: '重新连接 VPN？',
      message: vpnPrompt(this.nickname(p), p, true, !!this.lib.dnsServers?.length),
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: p.info.nodeSkipCount ? '仍要重连' : '重连', action: () => {
        if (this.busy || this.restartId || visit !== this.visit || !this.visible || !this.mounted ||
          !plan.active(this.receipt, this.session.command) || !plan.matches(this.lib, false)) return
        this.restartPlan?.close()
        this.restartPlan = plan
        const valid = (): boolean => this.restartPlan === plan && this.mounted && this.visible && this.visit === visit &&
          this.phase === 'active' && plan.active(this.receipt, this.session.command) && plan.ready()
        // Keep the stop button usable while obtaining the optional restart baseline.
        plan.arm().then(async () => {
          const disk = await this.catalog()
          if (this.busy || !valid() || !plan.matches(this.lib, false) || !plan.matches(disk, false)) throw new Error('expired')
          await this.work(async () => {
            const checkpoint = await this.vault.saveLibraryCopy('restart', this.lib, valid, this.receipt)
            if (!valid() || !plan.matches(this.lib, false)) throw new Error('expired')
            this.restartCopy = checkpoint.id
            if (this.lib.selected !== p.id) {
              const data = editLibrary(this.lib)
              data.selected = p.id
              await this.commit(data)
            }
            if (!valid() || !plan.matches(this.lib, true)) throw new Error('expired')
            const origin = current(this.lib.profiles, this.receipt.id, this.receipt.revision) ||
              current(this.lib.previous, this.receipt.id, this.receipt.revision)
            if (!origin) throw new Error('expired')
            this.failedOp = ''
            this.failedKey = origin.payloadKey || ''
            this.failedFrom = this.receipt.id
            this.failedRevision = this.receipt.revision
            this.failedDns = (this.receipt.dnsServers || []).slice()
            this.failedDual = this.receipt.ipv6 === true
            await this.issue('stop')
            this.stopToken = this.session.command.op
            this.restartVisit = visit
            this.restartId = p.id
            this.restartRevision = p.info.revision
            this.go(0)
          })
        }).catch(() => {
          if (this.restartPlan === plan && this.visible && this.mounted && this.phase === 'active') {
            this.toast('重连已取消。请检查网络和配置后重试。')
          }
        }).finally(() => {
          if (this.restartPlan !== plan || !this.restartId) plan.close()
        })
      } }
    }, !!p.info.nodeSkipCount)
  }

  private async continueRestart(): Promise<void> {
    if (!this.restartId || this.busy) return
    if (this.phase === 'stopping' && this.session.command.op === this.stopToken) return
    const plan = this.restartPlan
    const p = current(this.lib.profiles, this.restartId, this.restartRevision)
    const token = this.stopToken
    try {
      if (!plan || !p || this.phase !== 'idle' || !plan.released(this.receipt, this.session.command, token) ||
        !plan.matches(this.lib, true) || !plan.matches(await this.catalog(), true)) throw new Error('expired')
      await plan.verify()
      const currentPlan = (): boolean => this.restartPlan === plan && this.restartId === p.id && this.stopToken === token &&
        this.mounted && this.visible && this.visit === this.restartVisit && this.phase === 'idle' &&
        plan.ready() && plan.released(this.receipt, this.session.command, token)
      if (this.busy || !currentPlan() || !plan.matches(this.lib, true)) throw new Error('expired')
      await this.work(async () => {
        await this.session.issue('start', p, '', '', '', currentPlan)
        this.failedOp = this.session.command.op
        this.restarting = this.failedOp
        try { await this.vault.recordRestart(this.restartCopy, this.session.command) }
        catch { this.toast('未能记录重连进度，已保留恢复副本') }
        this.phase = 'starting'
        this.reason = ''
        this.resetGroup()
      })
    } catch {
      if (this.restartPlan === plan && this.visible && this.mounted) this.toast('重连未完成。请在系统设置确认 VPN 已断开，再手动连接。')
    } finally {
      plan?.close()
      if (this.restartPlan === plan) {
        this.restartId = ''
        this.restartPlan = undefined
      }
    }
  }

  private confirmUpdates(): void {
    const baseline = this.lib
    const visit = this.visit
    const n = baseline.profiles.filter((p: Profile) => p.source === '订阅').length
    if (!n) { this.toast('还没有可更新的订阅'); return }
    AppDialog.show(this.getUIContext(), {
      title: '更新订阅？',
      message: '检查 ' + n + ' 份订阅并保留上一版。高风险变化需单独预览。' +
        (this.locked() ? '当前连接会继续使用原版本。' : ''),
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '更新', action: () => {
        if (!this.visible || !this.mounted || this.visit !== visit || this.lib !== baseline) {
          this.toast('订阅列表已变化，请重新确认。')
          return
        }
        this.work(() => this.batchUpdate())
      } }
    })
  }

  private async saveSchedules(rows: UpdateSchedule[]): Promise<void> {
    try {
      this.schedules = await writeSchedules(this.vault, this.lib, this.schedules, rows)
    } catch {
      this.schedules = []
      throw new Error('scheduleWrite')
    }
  }

  private scheduleText(p: Profile): string {
    const row = scheduleFor(this.schedules, p)
    if (!row) return '已关闭'
    if (row.review) return '已暂停，请单独检查更新'
    return '每 ' + row.hours + ' 小时 · ' + (row.failures ? '重试 ' : '下次检查 ') + stamp(nextCheck(row, p.updated))
  }

  private setIntervalHours(p: Profile, hours: number): void {
    this.work(async () => {
      const live = current(this.lib.profiles, p.id)
      if (!live || !live.payloadKey || live.payloadKey !== p.payloadKey) throw new Error('expired')
      await this.saveSchedules(reschedule(this.schedules, live, hours))
      this.toast(hours ? '已开启前台自动更新' : '已关闭自动更新')
    })
  }

  private async checkDue(): Promise<void> {
    if (this.updatingDue || !this.schedules.length) return
    const visit = this.visit
    const rows = this.schedules
    const allowed = (): boolean => this.mounted && this.visible && this.ready && this.visit === visit &&
      !this.busy && !this.disclosure && !this.panel && !this.jump && !this.lib.privacy && this.screenLease.allowed() &&
      this.phase === 'idle' && !this.restartId && !this.restartCopy && !this.restartUnreadable && !this.latencyJob && !this.progress && this.schedules === rows
    if (!allowed()) return
    this.updatingDue = true
    try {
      await runDueUpdate({
        rows: rows, allowed: allowed, latest: () => this.lib,
        read: (p: Profile) => this.vault.payload(p),
        backup: (data: Library, p: Profile) => this.backup(data, p),
        work: (job: () => Promise<void>) => this.work(job),
        save: (next: UpdateSchedule[]) => this.saveSchedules(next),
        commit: (update: SubscriptionUpdate) => this.commit(update.data, '自动更新订阅', update.item, update.payload),
        notify: (message: string) => this.toast(message)
      })
    } finally { this.updatingDue = false }
  }

  private async batchUpdate(): Promise<void> {
    this.updateResults = []
    const visit = this.visit
    const live = (): boolean => this.visit === visit && this.visible && this.mounted && this.screenLease.allowed()
    const subscriptions = this.lib.profiles.filter((p: Profile) => p.source === '订阅')
    if (!subscriptions.length) { this.toast('还没有可更新的订阅'); return }
    for (const p of subscriptions) {
      if (!live()) break
      try {
        const original = await this.vault.payload(p)
        if (!live()) break
        const update = await prepareUpdate(p, original, () => this.lib,
          (data: Library, source: Profile) => this.backup(data, source))
        if (!update) {
          this.updateResults = this.updateResults.concat([this.nickname(p) +
            ' · 含跳过证书校验的节点。已保留原版，请使用「预览更新」。'])
          continue
        }
        if (!live() || this.lib !== update.baseline) throw new Error('expired')
        await this.commit(update.data, '更新订阅', update.item, update.payload)
        const staged = this.locked() && this.receipt.id === p.id && this.receipt.revision !== update.item.info.revision
        this.updateResults = this.updateResults.concat([this.nickname(update.item) + (staged ? ' · 已暂存' : ' · 更新成功')])
      } catch (e) {
        this.updateResults = this.updateResults.concat([this.nickname(p) + ' · ' + describe((e as Error).message)])
      }
    }
    await this.vault.prune(this.lib)
  }

  private updateDock(): void {
    this.dock = dockFrame(this.viewport, this.tabIds.length, this.layout.dockPosition)
    this.dockStyle.translate({ x: this.dock.x })
  }

  private updateMaterial(): void {
    this.material = undefined
    try {
      if (this.layout.dockStrength > 0 && uiMaterial.isImmersiveMaterialSupported() &&
        uiMaterial.getMaterialInfo().state !== uiMaterial.MaterialState.DISABLE) {
        const styles = [uiMaterial.ImmersiveStyle.THIN, uiMaterial.ImmersiveStyle.REGULAR, uiMaterial.ImmersiveStyle.THICK]
        this.material = new uiMaterial.ImmersiveMaterial({ style: styles[this.layout.dockStrength - 1],
          materialColor: $r('app.color.dock_glass'), applyShadow: false, interactive: !this.reduceMotion,
          lightEffect: this.reduceMotion ? null : {} })
      }
    } catch {}
    this.glassAvailable = this.material !== undefined
  }

  aboutToAppear(): void {
    this.dockStyle.shadow({ radius: 18, color: '#22191B2C', offsetY: 2 })
    this.loadWorkspace()
  }

  private async transferred(text: string, live: () => boolean): Promise<CatalogCopy> {
    return checkTransfer(text, async (p: Profile, body: Payload): Promise<Details> => {
      const request = profileRequest(body.text, p.routing)
      request.revision = p.info.revision
      return core<Details>(request)
    }, customResolvers, live, true)
  }

  private async exportCatalog(): Promise<string> {
    const baseline = this.lib
    const visit = this.visit
    const valid = (): boolean => this.mounted && this.visible && this.visit === visit && this.screenLease.allowed() &&
      !this.busy && !this.locked() && this.lib === baseline && this.panel === '加密备份与 WebDAV'
    if (!valid() || !baseline.profiles.length) throw new Error('expired')
    const text = JSON.stringify(await this.vault.saveLibraryCopy('transfer', baseline, valid))
    await this.transferred(text, valid)
    return text
  }

  private async previewLocal(slot: string): Promise<void> {
    const visit = this.visit
    const active = (): boolean => this.visit === visit && this.mounted && this.visible &&
      this.canInspect && !this.ready && this.screenLease.allowed()
    if (this.busy || !active()) return
    try {
      const local = await this.vault.libraryCopy(slot)
      const archive: CatalogCopy = { slot: 'transfer', id: local.id, at: local.at,
        library: local.library, bodies: local.bodies }
      await this.previewCatalog(JSON.stringify(archive), active)
    } catch {
      if (active()) this.toast('无法核对副本，请换一份备份。原库未更改。')
    }
  }

  private async previewCatalog(text: string, active: () => boolean): Promise<void> {
    const visit = this.visit
    const op = this.session.command.op
    const baseline = this.lib
    const panel = this.panel
    const recovery = !this.ready && this.canInspect
    const valid = (): boolean => active() && this.mounted && this.visible &&
      (recovery ? !this.ready && this.canInspect : this.ready) && this.visit === visit &&
      this.panel === panel && this.screenLease.allowed() && this.lib === baseline && this.session.command.op === op &&
      !this.locked() && !this.restartId && !this.batch.running
    if (!valid() || this.busy) throw new Error('expired')
    const copy = await this.transferred(text, valid)
    const lib = copy.library
    let nodes = 0
    let scoped = 0
    for (const p of lib.profiles) {
      nodes += p.info.nodes.length
      if (p.routing.scope.mode !== 'all') scoped++
    }
    if (!valid() || this.busy) throw new Error('expired')
    let decided = false
    const warning = restoreTrust(lib.profiles, lib.previous)
    const replace = !recovery && baseline.profiles.length > 0
    const action = recovery ? '恢复' : replace ? '替换' : '导入'
    AppDialog.show(this.getUIContext(), {
      title: recovery ? '恢复到新库？' : replace ? '替换当前配置库？' : '导入配置库？',
      message: stamp(copy.at) + ' · ' + lib.profiles.length + ' 份配置，' + nodes + ' 个节点' +
        (lib.previous.length ? '，' + lib.previous.length + ' 个历史版本' : '') + '\n' +
        (recovery ? '保留原库，另建新库。' : replace ? '先备份，再覆盖当前配置和网络设置。' : '') +
        '导入后需手动连接。' + warning +
        (scoped ? '\n请检查 ' + scoped + ' 份配置的应用范围。' : '') +
        (lib.dnsServers.length ? '\n备份含自定义 DNS。' : ''),
      primaryButton: { value: '取消', action: () => { decided = true } },
      secondaryButton: { value: warning ? '仍要' + action : action, action: () => {
        if (decided || !valid() || this.busy) return
        decided = true
        if (recovery) {
          this.work(async () => {
            await this.vault.recoverLibrary(copy, valid)
          }).then(() => { if (!this.error && this.mounted && this.visible) this.loadWorkspace() })
          return
        }
        this.work(async () => {
          this.lib = await this.vault.importLibrary(copy, baseline, valid)
          if (this.lib.privacy) await changeHistory(this.vault, false).catch(() => {})
          this.updateResults = []
          this.failedFrom = ''
          this.restarting = ''
          this.schedules = []
          this.acknowledgeRestart()
          this.syncTabs()
          this.validateMeasurements()
          this.resetGroup()
          this.go(2)
          this.toast('配置库已恢复')
        })
      } }
    }, replace || !!warning)
  }

  private acknowledgeRestart(): void {
    const token = this.restartCopy
    if (!token) return
    this.vault.save('restartAcknowledged', token).then(() => {
      if (this.restartCopy === token) {
        this.restartCopy = ''
        this.failedFrom = ''
      }
    }).catch(() => { this.toast('确认结果未保存，已保留恢复提示') })
  }

  private async refreshCopies(): Promise<void> {
    const read = ++this.copyRead
    const baseline = this.lib
    const active = (): boolean => this.mounted && this.panel === '配置恢复中心' && read === this.copyRead
    this.copies = []
    this.copyStatus = '正在读取本机副本…'
    try {
      const rows = await recoveryRows(baseline, await this.vault.storeFiles(),
        (slot: string) => this.vault.libraryCopy(slot), active)
      if (!active()) return
      if (baseline !== this.lib) { this.copyStatus = '配置已变化，请刷新'; return }
      this.copies = rows
      this.copyStatus = ''
    } catch {
      if (active()) this.copyStatus = '读取失败，请稍后刷新'
    }
  }

  private listCopy(row: RecoveryRow): void {
    const visit = this.visit
    this.work(async () => {
      const copy = await this.vault.libraryCopy(row.slot)
      if (this.visit !== visit || this.panel !== '配置恢复中心' || !this.visible || !this.screenLease.allowed() ||
        copy.id !== row.token) throw new Error('expired')
      this.extractSource = row
      this.extractItems = extractRows(copy)
      this.extractCount = 12
      this.open('提取单份配置')
    })
  }

  private askExtract(item: ExtractRow): void {
    const row = this.extractSource
    const base = this.lib
    const visit = this.visit
    const valid = (): boolean => this.mounted && this.visible && this.ready && this.screenLease.allowed() &&
      this.visit === visit && this.lib === base && this.extractSource === row && this.panel === '提取单份配置' &&
      !this.locked() && !this.restartId && !this.batch.running
    if (this.busy || !valid()) { this.toast('请先断开连接并等待当前操作结束'); return }
    AppDialog.show(this.getUIContext(), {
      title: '另存为新配置？',
      message: row.title + ' · ' + stamp(row.at) + ' · ' + item.text +
        '。\n\n保留分流设置与收藏。订阅地址、用量和更新计划不会随副本保存。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '另存', action: () => {
        if (!valid() || this.busy) return
        this.work(async () => {
          this.lib = await this.vault.extractCopy(row.slot, row.token, item.index, base,
            async (p: Profile, body: Payload) => !p.info.nodeSkipCount && await this.verifyHistory(p, body), valid)
          this.syncTabs()
          this.validateMeasurements()
          this.resetGroup()
          this.go(2)
          this.toast('已提取为独立配置')
        })
      } }
    })
  }

  private libraryAction(slot: string, save: boolean = false, token: string = ''): void {
    const baseline = this.lib
    const op = this.session.command.op
    const visit = this.visit
    const panel = this.panel
    const valid = (): boolean => this.visible && this.mounted && this.ready && this.screenLease.allowed() &&
      this.panel === panel && this.visit === visit && this.lib === baseline && !this.locked() &&
      this.session.command.op === op && !this.restartId && !this.batch.running
    if (!valid() || this.busy) { this.toast('请先断开连接并等待当前操作结束'); return }
    if (save && !baseline.profiles.length) { this.toast('当前配置库为空，已保留已有备份'); return }
    this.work(async () => {
      if (!save && !(await this.vault.storeFiles()).includes('catalog-' + slot)) {
        this.toast('本机还没有这份备份')
        return
      }
      let copy: CatalogCopy | undefined
      if (!save) {
        try { copy = await this.vault.libraryCopy(slot) }
        catch { throw new Error('catalogRead') }
      }
      if (!valid()) return
      if (token && copy?.id !== token) {
        this.toast('副本已变化，请重新查看')
        this.refreshCopies()
        return
      }
      const lib = copy ? copy.library : baseline
      const summary = (copy ? stamp(copy.at) + ' · ' : '') + lib.profiles.length + ' 份配置、' +
        lib.previous.length + ' 个历史版本。'
      const nextIds = new Set<string>(lib.profiles.map((p: Profile) => p.id))
      const removed = copy ? baseline.profiles.filter((p: Profile) => !nextIds.has(p.id)).length : 0
      const warning = save ? '' : restoreTrust(lib.profiles, lib.previous)
      AppDialog.show(this.getUIContext(), {
        title: save ? '备份配置库？' : '替换配置库？',
        message: summary + '\n\n' + (save ? '本机最多保留 3 份手动备份。存满后替换最旧一份，卸载会删除本机备份。' :
          '会覆盖当前配置和网络设置。' + (removed ? '将移除 ' + removed + ' 份配置。' : '') +
          (slot === 'undo' ? '本次不会自动备份当前库。' : '替换前会备份当前库。') + '恢复后需手动连接。' + warning),
        primaryButton: { value: '取消', action: () => {} },
        secondaryButton: { value: save ? '备份' : warning ? '仍要替换' : '替换', action: () => {
          if (!valid() || this.busy) return
          this.work(async () => {
            if (!copy) {
              for (const p of baseline.profiles.concat(baseline.previous)) {
                if (!valid() || !await this.verifyHistory(p, await this.vault.payload(p))) throw new Error('revision')
              }
              await this.vault.saveLibraryCopy('manual', baseline, valid)
              if (this.panel === '配置恢复中心') this.refreshCopies()
              this.toast('整库备份已保存并核验')
              return
            }
            if (slot !== 'undo') await this.vault.saveLibraryCopy('undo', baseline, valid)
            try {
              this.lib = await this.vault.restoreLibraryCopy(slot, copy.id, baseline,
                (p: Profile, body: Payload) => this.verifyHistory(p, body), valid)
            } catch (e) {
              throw new Error((e as Error).message === 'revision' ? 'catalogRevision' : (e as Error).message)
            }
            if (this.lib.privacy) await changeHistory(this.vault, false).catch(() => {})
            this.failedFrom = ''
            this.restarting = ''
            this.schedules = []
            this.acknowledgeRestart()
            this.syncTabs()
            this.validateMeasurements()
            this.resetGroup()
            this.updateResults = []
            this.go(2)
            this.toast('配置库已恢复')
          })
        } }
      }, !save)
    })
  }

  private async verifyHistory(p: Profile, body: Payload, isolated: boolean = false): Promise<boolean> {
    const request = profileRequest(body.text, p.routing || new Routing())
    request.revision = p.info.revision
    const parsed = await core<Details>(request)
    const count = parsed.nodeSkipCount ?? 0
    if (parsed.revision !== p.info.revision || parsed.nodes.length !== p.info.nodes.length ||
      parsed.rules !== p.info.rules || !Number.isSafeInteger(count) || count < 0 || count > parsed.nodes.length) return false
    if (!isolated) return count === (p.info.nodeSkipCount ?? 0)
    p.info = parsed
    return true
  }

  private inspectHistory(): void {
    if (!this.canInspect || this.ready || !this.screenLease.allowed()) return
    this.work(async () => {
      const visit = this.visit
      const rows = await this.vault.inspectHistory((p: Profile, body: Payload) => this.verifyHistory(p, body, true))
      if (this.visit !== visit || !this.screenLease.allowed()) return
      this.historical = rows
      this.historyInspected = true
    })
  }

  private recoverHistory(row: HistoryEntry): void {
    const visit = this.visit
    const valid = (): boolean => this.visit === visit && this.visible && this.mounted && !this.ready &&
      this.canInspect && this.screenLease.allowed() && this.historical.some((r: HistoryEntry) => r.token === row.token)
    if (!row.verified || !valid()) return
    AppDialog.show(this.getUIContext(), {
      title: '恢复到独立库？',
      message: row.nodes + ' 个节点、' + row.rules + ' 条规则。保留原库，恢复后需手动连接。' +
        (row.skipCount ? '\n' + row.skipCount + ' 个节点跳过身份验证，服务器可能被冒充。' : ''),
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: row.skipCount ? '仍要恢复' : '恢复副本', action: () => {
        if (!valid() || this.busy) return
        this.work(async () => {
          await this.vault.recoverCopy(row.token, (p: Profile, body: Payload) => this.verifyHistory(p, body, true), valid)
          this.historyInspected = false
          this.historical = []
        }).then(() => { if (!this.error && this.mounted && this.visible) this.loadWorkspace() })
      } }
    }, !!row.skipCount)
  }

  private loadWorkspace(): void {
    if (this.busy || this.ready || !this.mounted) return
    this.work(async () => {
      const host = this.getUIContext().getHostContext()!
      // The unsigned lab HAP runs with the ohosTest sandbox on API 26. Keep
      // that isolated package's data in the same directory as its test module.
      // Production bundles retain the platform-provided module filesDir.
      // Keep the test-only package discriminator out of the production HAP's
      // literal table while retaining the isolated lab data directory.
      const labPackage = ['cn.seplanet', 'flclash', 'lab'].join('.')
      const lab = host.applicationInfo.name === labPackage
      const batch = String(AppStorage.get<string>('labdir') || '')
      const dir = lab ? (batch.match(/^[a-f0-9]{32}$/) ?
        '/data/storage/el2/base/files/' + ['lab', '-'].join('') + batch : '/data/storage/el2/base/files') : host.filesDir
      if (lab && batch.match(/^[a-f0-9]{32}$/)) {
        try { await fs.mkdir(dir, true) } catch {}
      }
      this.historical = []; this.historyInspected = false
      this.canInspect = false
      try {
        await this.vault.unlock(dir, true, !lab)
        this.lib = await this.catalog(true)
        if (this.lib.privacy) await changeHistory(this.vault, false).catch(() => {})
      } catch (e) {
        this.canInspect = (e as Error).message === 'readonly'
        throw new Error((e as Error).message)
      }
      try {
        this.schedules = await readSchedules(this.vault, this.lib)
      } catch { this.toast('无法读取自动更新设置，本次暂停自动更新') }
      this.disclosure = !(await this.vault.read<boolean>('disclosure', false))
      try {
        this.book = await this.vault.read<UsageBook>('usage', new UsageBook())
        if (!Array.isArray(this.book.days) || this.book.days.some((d: UsageDay) =>
          !d || !Number.isSafeInteger(d.up) || !Number.isSafeInteger(d.down) || d.up < 0 || d.down < 0 ||
          !/^\d{4}-\d{2}-\d{2}$/.test(d.day))) throw new Error('store')
        this.usageDays = this.book.days
        this.usageReady = true
      } catch { this.toast('无法读取流量统计') }
      try {
        const initial = new Layout()
        initial.dockStrength = this.lib.material === false ? 0 : 2
        initial.dockPosition = this.lib.follow ? 3 : 0
        const saved = await this.vault.read<Layout>('dashboard', initial)
        const version = saved.websiteVersion
        const migrated = saved.layoutVersion !== 5 || saved.dockPosition === undefined || saved.dockStrength === undefined
        this.layout = upgradeLayout(saved, initial.dockStrength, initial.dockPosition)
        this.readViewPreferences()
        if (migrated || version !== this.layout.websiteVersion) this.persist()
        this.savedLayout = await this.vault.read<boolean>('layoutSaved', false)
        this.appearance()
      } catch { this.toast('无法读取布局，已使用默认显示') }
      this.observe.event('启动 FlClash V0.9.6.8 · ArkUI', 'Debug')
      this.readNetwork()
      try {
        if ((await this.vault.storeFiles()).includes('catalog-restart')) {
          const saved = await this.vault.libraryCopy('restart')
          if (await this.vault.read<string>('restartAcknowledged', '') !== saved.id) this.restartCopy = saved.id
        }
      } catch { this.restartUnreadable = true }
      await this.refresh()
      this.kernel = kernelMode()
      this.updateProtection()
      if (this.vault.kernelWarning && !this.protection) {
        this.kernelHint = '候选内核启动未完成或版本记录异常，已改用稳定版。'
        this.toast(this.kernelHint)
      }
      try { await this.vault.confirmKernelBoot() } catch {
        this.kernelHint = '未能保存启动结果，下次启动将重新检查内核。'
      }
      this.ready = true
      this.listenForReceipts()
      this.syncTimers()
      if (!this.jump && this.layout.start > 0) this.go(this.layout.start)
      this.route()
      try { this.notices = await notificationManager.isNotificationEnabled() } catch {}
    }).then(() => {
      if (this.phase === 'failed') this.recoverNetwork()
    })
  }

  private listenForReceipts(): void {
    if (this.visible && this.ready && this.mounted) {
      const visit = this.visit
      this.receiptFeed.start(this.vault.dir, 'receipt', async () => {
        await this.session.afterWrites()
        if (this.mounted && this.visible && visit === this.visit) await this.refresh(false, true)
      }, 'command')
    }
  }

  private watchHiddenSession(): void {
    const visit = this.visit
    const active = this.receipt
    const p = this.selected()
    const lib = this.lib
    const valid = (): boolean => this.mounted && !this.visible && this.ready && this.visit === visit &&
      !this.busy && !this.disclosure && !this.restartId && !this.restartCopy && !this.restartUnreadable &&
      this.phase === 'active' && this.lib === lib && this.kernel !== 3 && !this.protection &&
      this.session.command.epoch === active.epoch && this.session.command.op === active.op &&
      this.session.command.action !== 'stop' && p.id === active.id && p.info.revision === active.revision &&
      (lib.ipv6 === true) === active.ipv6 && JSON.stringify(lib.dnsServers || []) === JSON.stringify(active.dnsServers || [])
    if (!valid()) return
    this.receiptFeed.start(this.vault.dir, 'receipt', async () => {
      if (!valid()) return
      const signal = await this.vault.receipt()
      await this.networkRecovery.background(active, signal, this.session, p, lib, valid, () => this.catalog())
    }, 'command')
  }

  onPageShow(): void {
    this.receiptFeed.stop()
    this.mounted = true
    this.visible = true
    this.screenLease.start((kind: string) => {
      if (kind === 'off' || kind === 'locked') {
        this.stopDetails()
        this.observe.pause(true)
        this.clearTests()
      }
      if (kind === 'unlocked' && this.visible && this.ready) this.refresh(true)
    }).then((allowed: boolean) => {
      if (allowed && this.ready && this.visible && this.phase === 'failed') this.refresh(true)
    })
    try { this.reduceMotion = accessibility.isAnimationReduceEnabledSync() } catch {}
    if (this.ready) {
      this.updateMaterial()
      this.readNetwork()
      this.route()
      this.listenForReceipts()
    }
    this.syncTimers()
  }

  private validateMeasurements(): void {
    if (this.latencyContext && (this.latencyContext !== this.delayContext() || this.lib.privacy || this.locked())) this.clearTests()
  }

  private syncTimers(): void {
    this.foreground.sync(this.visible && this.ready, this.locked(), this.phase === 'stopping')
    this.validateMeasurements()
  }

  private receiveJump(): void {
    if (this.jump && this.ready && this.visible) this.route()
  }

  onPageHide(): void {
    this.historical = []; this.historyInspected = false
    this.visible = false
    this.receiptFeed.stop()
    this.refreshAgain = false
    this.recheckAgain = false
    this.stopDetails()
    this.flushUsage()
    this.visit++
    this.networkRead++
    this.lastNetwork = 0
    this.foreground.sync(false, false)
    if (this.mounted && this.ready && this.phase === 'active') this.watchHiddenSession()
    if (this.latencyJob) this.cancelLatency()
    this.observe.pause(true)
  }
  aboutToDisappear(): void { this.mounted = false; this.onPageHide(); this.screenLease.stop(); this.session.clearObserver() }
  onBackPress(): boolean {
    if (this.disclosure) { this.quit(); return true }
    if (this.proxySheet || this.profileSheet) { this.proxySheet = false; this.profileSheet = false; return true }
    if (!this.panel && this.editingHome) { this.editingHome = false; return true }
    if (this.panel === '规则' && this.ruleSection) { this.exitSection(); return true }
    if (this.panel) { this.back(); return true }
    if (this.page === 2 && this.multi) { this.multi = false; this.marked = []; return true }
    if (this.page !== 0) { this.go(0); return true }
    return false
  }

  private route(): void {
    if (this.disclosure || !this.visible || !this.jump || (this.busy && this.jump.startsWith('profile-'))) return
    const key = this.jump
    this.jump = ''
    if (this.batchActive() || (!key.startsWith('apps-') && (['按应用分流', '添加规则', '编辑规则'].includes(this.ruleSection) ||
      this.panel === '预览配置' ||
      this.panel === '编辑订阅' || (this.panel === '输入配置' && !!this.input)))) {
      this.toast('请先完成当前编辑，再重新打开快捷入口')
      return
    }
    if (key.startsWith('profile-')) {
      this.work(async () => {
        const body = await this.vault.transfer(key)
        if (!body.url && /^https?:\/\/\S+$/i.test(body.text.trim())) {
          this.beginImport('订阅', body.text.trim())
          return
        }
        const cleaned = await core<SanitizedSubscription>({ op: 'sanitize', text: body.text })
        body.text = cleaned.text
        if (!Number.isSafeInteger(cleaned.nodeSkipCount) || cleaned.nodeSkipCount < 0) throw new Error('reply')
        this.nodeSkipCount = cleaned.nodeSkipCount
        this.cleanedTransportTrust = cleaned.removed
        const item = new Profile()
        item.id = id()
        item.source = body.url ? '订阅' : '文件'
        item.info = await core<Details>(profileRequest(body.text, item.routing))
        if (body.url) identifySubscription(item, body.url, '')
        this.title = body.url ? '' : '电脑导入 · 文件'
        this.payload = body
        this.pending = item
        this.open('预览配置')
      })
    } else if (key === 'import-uri') {
      const raw = this.importInput.trim()
      this.importInput = ''
      if (!raw) return
      const candidate = recognizeImport(raw, new ImportSource('url', raw))
      const kind = candidate.subscriptionUrl || candidate.subscriptionUrls.length ? '订阅' :
        candidate.nodeLinks.length ? '节点分享' : '文本'
      this.beginImport(kind, raw)
    }
    if (key.startsWith('apps-')) {
      acceptCatalog(this.vault, key).catch(() => {
        this.toast('清单同步失败，请在电脑端重试')
      })
    }
    if (key === 'add') this.open('添加配置')
    if (key === 'profiles') this.go(2)
    if (key === 'home') this.go(0)
  }

  private async work(job: () => Promise<void>): Promise<void> {
    if (this.busy) return
    this.busy = true
    this.error = ''
    try { await job() }
    catch (e) { this.error = describe((e as Error).message || 'store') }
    finally { this.busy = false; this.receiveJump() }
  }

  private async refresh(recheck: boolean = false, notified: boolean = false): Promise<void> {
    if (!this.visible) return
    if (this.reading) {
      if (notified || recheck) this.refreshAgain = true
      if (recheck) this.recheckAgain = true
      return
    }
    const visit = this.visit
    this.reading = true
    const viewed = this.panel === '规则' ? this.ruleProfile().id : ''
    try {
      const sessionState = await this.session.read(recheck)
      if (!this.mounted || visit !== this.visit) return
      const c = this.session.command
      const r = this.session.receipt
      const view = sessionView(sessionState, c, r, this.lib, this.selected(), this.restarting, this.session.reason)
      const previous = this.phase
      this.phase = view.phase
      if (this.collecting && (!this.screenLease.allowed() || this.phase !== 'active' || this.captureEpoch !== r.epoch ||
        this.captureOp !== r.op || this.lib.privacy)) this.stopDetails()
      if (previous === 'active' && this.phase !== 'active') { this.flushUsage(); this.clearTests() }
      this.reason = view.reason
      if (!this.ready || previous !== this.phase) {
        this.observe.event(this.sessionLabel(), this.phase === 'failed' ? 'Error' : this.phase === 'unknown' ? 'Warn' : 'Info')
        this.logRows = this.observe.events.slice()
        if (this.phase === 'active') {
          const checkpoint = this.restartCopy
          if (checkpoint && !this.restartUnreadable) {
            this.vault.finishRestart(checkpoint, c).then((confirmed: boolean) => {
              if (confirmed && this.restartCopy === checkpoint) this.restartCopy = ''
            }).catch(() => {})
          }
          this.failedFrom = ''
          this.restarting = ''
        }
      }
      if (this.phase === 'active' && routesChanged(this.receipt, r, this.shown(),
        this.mode() === 'direct' ? 'DIRECT' : this.group().name)) {
        const testing = this.checkingExit || !!this.progress
        const keep = previous === 'active' && !this.lib.privacy && this.feedbackSource === 'delay' &&
          this.observe.keepLeafProbe(this.receipt, r, this.shown())
        if (keep) {
          this.lastGeneration++
          this.lastExit = ''
          this.pathResult = ''
        } else this.clearTests()
        if (!keep && previous === 'active' && this.receipt.op === r.op && testing) {
          this.toast('当前策略发生变化，请重新检测')
        }
      }
      if (this.phase !== 'active' || this.receipt.op !== r.op || this.receipt.epoch !== r.epoch) this.lastExit = ''
      if (r.receiptVersion !== this.receipt.receiptVersion || r.at !== this.receipt.at || r.op !== this.receipt.op || r.epoch !== this.receipt.epoch) {
        this.receipt = r
        if (this.located) {
          const group = this.group()
          const selection = this.chosen(group)
          this.located = group.nodes.includes(selection) ? selection : ''
        }
      }
      if (this.phase === 'active' && !this.busy && this.lib.appliedOp !== c.op && (c.action === 'mode' || c.action === 'pick')) {
        const data = editLibrary(this.lib, c.id)
        if (reconcile(data, c, r, Date.now())) {
          this.busy = true
          try { await this.commit(data) } finally { this.busy = false; this.receiveJump() }
        }
      }
      if (visit !== this.visit) return
      if (this.phase === 'active') {
        try {
          const details = this.collecting && this.screenLease.allowed() && !this.lib.privacy && this.visible &&
            (this.panel === '连接详情' || this.panel === '流量统计' || (this.panel === '连接管理' && !this.listing.dns))
          await this.observe.read(r, details, this.listing.offset, this.listing.pageVersion)
        } catch {
          if (visit === this.visit && (this.observe.view.at || !this.observe.message)) this.feedback = '未能读取监测数据'
        }
      } else if (previous === 'active' || this.view.at || !this.ready) this.observe.reset()
      if (!this.busy && sessionState === 'failed' && this.kernel !== 3 && c.epoch && c.epoch !== this.checkedEpoch) {
        try {
          await this.vault.recordStableFailure()
          this.checkedEpoch = c.epoch
          this.updateProtection()
        } catch { this.kernelHint = '无法核验本次异常记录。' }
      }
      if (this.kernel === 3 && !this.busy && (sessionState === 'failed' || sessionState === 'idle') &&
        c.epoch && c.epoch !== this.checkedEpoch) {
        try {
          await this.vault.reviewKernel()
          this.checkedEpoch = c.epoch
          this.updateProtection()
        } catch {
          this.protection = '未能核验内核运行记录，已暂停自动重连。请检查内核版本。'
        }
      }
      if (visit === this.visit) await this.continueRestart()
      if (visit === this.visit && (this.phase === 'failed' || this.phase === 'active')) this.recoverNetwork()
    } catch {
      if (visit !== this.visit) return
      this.stopDetails()
      if (this.phase !== 'unknown' || this.view.at || this.progress || this.flowEpoch) {
        this.clearTests()
        this.flow = new Flow()
        this.flowEpoch = ''
        this.observe.pause(true)
      }
      this.phase = 'unknown'
      this.reason = 'store'
    } finally {
      this.reading = false
      if (this.mounted) this.syncTabs()
      const repeat = this.refreshAgain || visit !== this.visit
      const explicit = this.recheckAgain
      this.refreshAgain = false
      this.recheckAgain = false
      if (visit === this.visit && this.panel === '规则' && viewed && this.ruleProfile().id !== viewed) this.open('')
      if (repeat && this.mounted && this.visible) this.refresh(explicit, true)
    }
  }

  private healthAction(action: string): void {
    const visit = this.visit
    const valid = (): boolean => this.visible && this.mounted && this.ready && visit === this.visit &&
      this.panel === '异常记录中心' && this.screenLease.allowed()
    const run = (): void => {
      if (this.busy || !valid()) return
      this.work(async () => {
        await this.vault.manageHealth(action, valid)
        if (valid()) this.updateProtection()
      })
    }
    if (action !== 'clear') { run(); return }
    AppDialog.confirmRemoval(this.getUIContext(), '清空异常记录？',
      '将删除本机异常记录。保护期、故障计数和停用状态会保留。', '清空', run)
  }

  private updateProtection(): void {
    const health = this.vault.kernelHealth
    this.kernel = kernelMode()
    this.incidents = health.events
    this.held = health.hold
    this.cooling = health.until > Date.now()
    this.protection = this.cooling ?
      '已触发降级保护，候选版暂停至 ' + stamp(health.until) + '。到期后仍需手动切换。' :
      this.kernel === 3 && health.strikes > 0 && Date.now() - health.last <= 600000 ?
        '候选版已出现一次异常。10 分钟内再次发生独立故障会触发回退。' : ''
  }

  private recoverNetwork(): void {
    if (this.phase === 'failed' && ['runtimeExit', 'worker', 'panic', 'tun'].includes(this.reason)) return
    const c = this.session.command
    const r = this.session.receipt
    const p = this.selected()
    if (this.phase === 'active') {
      this.recoveryPrompt = ''
      this.networkRecovery.arm(c, r, p).catch(() => {})
      return
    }
    if (this.reason === 'revoked') {
      this.networkRecovery.cancel().catch(() => {})
      return
    }
    const visit = this.visit
    const original = this.lib
    const valid = (): boolean => this.mounted && this.visible && visit === this.visit && this.ready &&
      !this.disclosure && this.screenLease.allowed() && !this.restartId && !this.restartCopy && !this.restartUnreadable && !this.latencyJob &&
      this.lib === original && this.phase === 'failed' && this.session.command.epoch === c.epoch &&
      this.session.command.op === c.op && this.selected().id === p.id && this.selected().info.revision === p.info.revision
    if (!valid() || this.busy) return
    this.networkRecovery.resume(c, r, p, original, valid, () => this.catalog(), async (safe: () => boolean) => {
      if (this.busy || !safe()) throw new Error('expired')
      this.busy = true
      try {
        await this.session.issue('start', p, '', '', '', safe)
        this.restarting = this.session.command.op
        this.phase = 'starting'
        this.reason = ''
        this.resetGroup()
        this.toast('网络已恢复，正在重连')
      } finally {
        this.busy = false
        this.receiveJump()
      }
    }).then((result: string) => {
      if (result === 'manual' && valid()) this.recoveryPrompt = c.epoch
    }).catch(() => {})
  }

  private async commit(data: Library, event: string = '', profile?: Profile, payload?: Payload): Promise<void> {
    if (!this.ready) throw new Error('store')
    if (event) data.history = [stamp(Date.now()) + '   ' + event].concat(data.history).slice(0, 25)
    if (profile && payload && profile.source === '订阅' && this.lib.profiles.some((p: Profile) => p.id === profile.id)) {
      const saved = await commitRefresh(this.vault, this.lib, this.schedules, data, profile, payload)
      this.lib = saved.library
      this.schedules = saved.rows
    } else {
      this.lib = await this.vault.commitLibrary(data, profile, payload, this.lib)
    }
    this.syncTabs()
    this.validateMeasurements()
    if (this.phase === 'failed' && selectedPhase(this.phase, this.session.command, this.selected(), this.restarting) === 'idle') {
      this.phase = 'idle'
      this.reason = ''
    }
  }

  private issueReason(): string {
    if (this.reason === 'handover') return '网络恢复后会尝试重连。'
    if (this.reason === 'interrupted' && this.recoveryPrompt && this.recoveryPrompt === this.session.command.epoch) {
      return '上次连接异常结束，原配置已保留，请确认后重新连接。'
    }
    if (this.phase === 'unknown' && this.session.command.action === 'stop' && this.reason === 'authorizationPending') {
      return '已请求停止。系统尚未返回 VPN 授权结果，暂不重复启动。'
    }
    if (['dialog', 'authorizationPending'].includes(this.reason) && deviceInfo.productModel.trim().toLowerCase() === 'emulator') {
      if (this.reason === 'dialog') return '模拟器未完成系统 VPN 授权。请检查镜像是否提供 VPN 授权窗口后重试。'
      return '模拟器尚未返回 VPN 授权。连接待核对，暂不重复启动。'
    }
    return describe(this.reason)
  }

  private sessionLabel(): string {
    if (this.phase === 'starting' && this.reason === 'handover') return '等待网络恢复'
    if (this.phase === 'unknown' && (this.reason === 'stop' ||
      (this.reason === 'authorizationPending' && this.session.command.action === 'stop'))) return '断开待核对'
    if (this.phase === 'unknown' && this.reason === 'authorizationPending') return '授权待核对'
    if (this.phase === 'failed' && ['physicalSwitch', 'physicalGone', 'network', 'resolverChanged'].includes(this.reason)) return '已断开'
    return states[this.phase]
  }
  private locked(): boolean { return this.phase !== 'idle' && this.phase !== 'failed' }
  private selected(): Profile { return current(this.lib.profiles, this.lib.selected) || this.noProfile }
  private shown(): Profile {
    if (this.phase === 'active') return runtimeProfile(this.lib, this.receipt.id, this.receipt.revision) || this.noProfile
    if (this.locked()) return runtimeProfile(this.lib, this.session.command.id, this.session.command.revision) || this.noProfile
    return this.selected()
  }
  private detail(): Profile { return current(this.lib.profiles, this.focusId) || this.noProfile }
  private nickname(p: Profile, distinguish: boolean = true): string {
    if (this.lib.privacy) return '配置 ' + p.id.slice(0, 6)
    if (distinguish && this.lib.profiles.some((item: Profile) => item.id !== p.id && item.name === p.name)) {
      const same = this.lib.profiles.filter((item: Profile) => item.name === p.name)
      if (same.filter((item: Profile) => item.info.nodes.length === p.info.nodes.length).length === 1) {
        return p.name + ' · ' + p.info.nodes.length + ' 节点'
      }
      return p.name + ' (' + (same.findIndex((item: Profile) => item.id === p.id) + 1) + ')'
    }
    return p.name
  }
  private redact(s: string): string { return this.lib.privacy ? '已隐藏' : s }
  private mode(): string { return this.phase === 'active' ? this.receipt.state.mode : this.shown().mode }
  private groupKey(g: Group, index: number): string {
    return JSON.stringify([this.nodes.snapshotKey(this.shown()), this.shown().id, this.shown().updated, this.shown().info.revision, this.mode(), index, g.name, g.kind, g.nodes.length])
  }
  private groups(): Group[] { return this.nodes.groups(this.shown(), this.mode()) }
  private groupIndexNow(): number { return this.nodes.index(this.shown(), this.mode(), this.inspected) }
  private group(): Group { return this.nodes.group(this.shown(), this.mode(), this.inspected) }
  private chosen(g: Group): string {
    const active = this.phase === 'active'
    return pickedNode(g, active ? this.receipt.state.picks : this.shown().picks, active)
  }
  private exitSection(): void {
    if (this.busy) return
    if (this.ruleSection === '按应用分流' && this.appDraft) {
      AppDialog.warning(this.getUIContext(), {
        title: '放弃应用名单修改？', message: '已保存的名单会保留。',
        primaryButton: { value: '继续编辑', action: () => {} },
        secondaryButton: { value: '放弃', action: () => { this.appDraft = false; this.exitSection() } }
      })
    } else {
      this.seed = ''
      this.seedKind = ''
      if (this.directSection && this.ruleSection === this.directSection) {
        this.ruleSection = ''
        this.directSection = ''
        this.back()
      } else this.ruleSection = ''
    }
  }

  private rules(section: string = '', targetId: string = this.lib.selected): void {
    this.appDraft = false
    this.scopeOwner = section === '按应用分流' ? targetId : ''
    this.directSection = section
    if (section !== '添加规则') { this.seed = ''; this.seedKind = '' }
    this.ruleSection = section
    this.open('规则')
  }

  private syncTabs(): void {
    if (this.phase === 'changing') return
    const ids = dashboardTabs(this.shown().id, this.mode())
    if (ids.length === this.tabIds.length) return
    if (!ids.includes(this.page)) {
      this.page = 0
      this.proxySheet = false
    }
    this.highlightedTab = this.page
    this.tabIds = ids
    this.updateDock()
  }

  private go(i: number): void {
    this.profileSheet = false
    this.proxySheet = false
    this.editingHome = false
    this.open('')
    const id = this.tabIds.includes(i) ? i : 0
    this.page = id
    this.highlightedTab = id
    this.tabs.changeIndex(this.tabIds.indexOf(id))
    if (id === 0) this.homeScroll.scrollEdge(Edge.Top)
  }

  private clearTests(): void {
    if (this.latencyJob) this.cancelLatency()
    this.lastDelayAt = 0
    this.proxyProbe = ''
    this.latencyContext = ''
    this.measurementNet = -1
    this.delays = []
    this.lastGeneration++
    this.lastExit = ''
    this.pathResult = ''
    this.feedbackSource = ''
    this.observe.invalidate()
  }

  private resetGroup(i: number = -1): void {
    if (i < 0) {
      this.proxyOpen = []
      this.collapsedSingleGroup = ''
      this.proxyBrowse = ''
      this.proxyQuickGroup = ''
      this.proxyQuickQuery = ''
      this.proxyProbe = ''
      this.proxySearch = false
      this.proxySearchOpen = []
    }
    if (i < 0 || this.locked()) this.clearTests()
    else {
      if (this.latencyJob) this.cancelLatency()
      this.feedback = ''
      this.pathResult = ''
    }
    this.located = ''
    this.hideFailed = false
    this.inspected = i < 0 ? '' : this.groups()[i]?.name || ''
    this.filter = ''
    this.limit = 40
    this.onlyStars = false
  }

  private open(name: string): void {
    if (!name && this.previewTarget) {
      this.previewBase = ''
      this.previewTarget = ''
      this.inspection = ''
      this.changes = new ProfileChanges()
    }
    if (this.latencyJob && name !== this.panel) this.cancelLatency()
    if (name && this.panel && name !== this.panel) {
      this.trail.push(this.panel)
      this.offsets.push(this.panel === '规则' ? 0 : this.scrollPanel.currentOffset()?.yOffset || 0)
    }
    this.profileSheet = false
    this.proxySheet = false
    if (name !== '规则' && !this.trail.includes('规则')) this.scopeOwner = ''
    if (this.panel === '流量统计' || (name !== '连接详情' && name !== '连接管理')) this.stopDetails()
    this.panel = name
    if (name === '配置恢复中心') this.refreshCopies()
    if (name === '内核版本') this.updateProtection()
    if (name === '异常记录中心') { this.updateProtection(); this.healthAction('read') }
    if (name === '连接诊断') this.pathResult = ''
    this.error = ''
    if (!name) {
      this.clearBatch()
      this.trail = []
      this.offsets = []
      this.seed = ''
      this.seedKind = ''
      this.ruleSection = ''
      this.directSection = ''
      this.input = ''
      this.title = ''
      this.payload = new Payload()
      this.pending = new Profile()
    }
    if (name && name !== '规则') setTimeout(() => {
      if (this.mounted && this.panel === name) this.scrollPanel.scrollTo({ xOffset: 0, yOffset: 0 })
    }, 32)
  }

  private pop(): void {
    if (this.panel === '预览配置' && this.previewTarget) {
      this.previewBase = ''
      this.previewTarget = ''
      this.inspection = ''
      this.changes = new ProfileChanges()
    }
    if (this.panel === '许可正文') this.legal = []
    if (this.latencyJob) this.cancelLatency()
    const parent = this.trail.pop()
    const offset = this.offsets.pop() || 0
    this.error = ''
    if (!parent) {
      this.open('')
    } else {
      if (this.panel === '流量统计' || (parent !== '连接详情' && parent !== '连接管理')) this.stopDetails()
      this.panel = parent
      if (parent === '配置恢复中心') this.refreshCopies()
      setTimeout(() => {
        if (this.mounted && parent !== '规则' && this.panel === parent) this.scrollPanel.scrollTo({ xOffset: 0, yOffset: offset })
      }, 32)
    }
  }

  private back(): void {
    if (this.busy) return
    if (this.batchActive()) { this.cancelBatch(); return }
    if (this.panel === '规则' && this.ruleSection) { this.exitSection(); return }
    if (this.panel === '预览配置' && this.trail[this.trail.length - 1] === '输入配置') {
      this.payload = new Payload()
      this.pending = new Profile()
      this.pop()
      return
    }
    if (this.panel === '预览配置' || ((this.panel === '输入配置' || this.panel === '编辑订阅') && !!this.input)) {
      AppDialog.warning(this.getUIContext(), {
        title: '退出编辑？', message: '本次未保存的内容会丢弃。',
        primaryButton: { value: '继续编辑', action: () => {} },
        secondaryButton: { value: '放弃', action: () => {
          this.input = ''; this.title = ''; this.payload = new Payload(); this.pending = new Profile()
          this.pop()
        } }
      })
    } else this.pop()
  }

  private async issue(action: string, mode: string = '', group: string = '', node: string = ''): Promise<void> {
    const p = this.shown()
    if (action === 'start' || action === 'mode' || action === 'stop') this.clearTests()
    if (action === 'pick' && this.latencyJob) this.cancelLatency()
    if (['start', 'stop', 'mode', 'pick'].includes(action)) this.stopDetails()
    if (action === 'stop') {
      this.restartId = ''
      this.networkRecovery.cancel().catch(() => {})
    }
    if (action === 'start' && this.kernel === 3 && this.session.command.epoch &&
      this.session.command.epoch !== this.checkedEpoch && (this.phase === 'failed' || this.phase === 'idle')) {
      await this.vault.reviewKernel()
      this.checkedEpoch = this.session.command.epoch
      this.updateProtection()
      if (this.kernel !== 3) { this.toast(this.protection); return }
    }
    if (action === 'start') await this.networkRecovery.cancel()
    if (action === 'start' || action === 'stop') this.restarting = ''
    if (action === 'start' && (!p.id || p.source === '示例')) { this.open('添加配置'); return }
    if (this.locked() && this.phase !== 'active' && action !== 'stop') return
    if (action === 'start' || action === 'stop' || this.phase === 'active') {
      await this.session.issue(action, p, mode, group, node)
      this.phase = action === 'start' ? 'starting' : action === 'stop' ? 'stopping' : 'changing'
      this.reason = ''
      if (action !== 'delay') {
        const label = action === 'start' ? '申请连接' : action === 'stop' ? '请求断开' : '调整策略'
        try {
          await this.commit(editLibrary(this.lib), label + ' · ' + p.id.slice(0, 6))
        } catch {
          if (this.mounted) this.toast('请求已提交，操作记录未保存。请查看连接状态。')
        }
      }
      return
    }
    const data = editLibrary(this.lib, p.id)
    let item = current(data.profiles, p.id)
    if (item) {
      if (action === 'mode') item.mode = mode
      if (action === 'pick') {
        item.picks[group] = node
        // Other selectors can delegate to this group. Keep only directly measured nodes.
        const leaves = new Set<string>(item.info.nodes)
        this.delays = this.delays.filter((r: ProbeItem) => leaves.has(r.name))
        if (!this.delays.length) this.lastDelayAt = 0
        this.located = ''
        this.pathResult = ''
        this.feedback = ''
      }
      await this.commit(data)
    }
  }

  private power(): void {
    if (!this.selected().id && !this.locked()) { this.open('添加配置'); return }
    if (this.locked()) {
      AppDialog.warning(this.getUIContext(), {
        title: this.phase === 'active' ? '断开 VPN？' : '停止连接？', message: '断开后，应用将使用系统网络。',
        primaryButton: { value: '取消', action: () => {} },
        secondaryButton: { value: this.phase === 'active' ? '断开' : '停止', action: () => { this.work(() => this.issue('stop')) } }
      })
    } else if (this.selected().source === '示例') {
      this.open('连接诊断')
      this.selfTest()
    } else {
      const selected = this.selected()
      const baseline = this.lib
      const visit = this.visit
      const revision = selected.info.revision
      const trust = selected.info.nodeSkipCount
      let decided = false
      AppDialog.show(this.getUIContext(), {
        title: '连接 VPN？',
        message: vpnPrompt(this.nickname(selected), selected, false, !!baseline.dnsServers?.length),
        primaryButton: { value: '取消', action: () => { decided = true } },
        secondaryButton: { value: trust ? '仍要连接' : '连接', action: () => {
          if (decided) return
          decided = true
          const target = this.selected()
          if (!this.visible || !this.mounted || this.visit !== visit || this.locked() || this.lib !== baseline ||
            target.id !== selected.id || target.info.revision !== revision || target.info.nodeSkipCount !== trust) {
            this.toast('连接状态或配置已变化，请重新确认。')
            return
          }
          this.work(() => this.issue('start'))
        } }
      }, !!trust)
    }
  }

  private async preview(kind: string, replacing: boolean = false, content: string = '', template: string = ''): Promise<void> {
    if (replacing) this.updateResults = []
    this.cleanedTransportTrust = 0
    this.nodeSkipCount = 0
    const previous = this.detail()
    const original = replacing ? JSON.stringify(previous) : ''
    const oldBody = replacing ? await this.vault.payload(previous) : new Payload()
    let body = new Payload()
    let p = new Profile()
    p.id = replacing ? previous.id : id()
    p.source = kind
    let headerName = ''
    if (kind === '集合快照') {
      if (!template || !content || (replacing && (previous.source !== kind || oldBody.template !== template))) {
        throw new Error('expired')
      }
      body.template = template
      this.title = replacing ? previous.name : '集合快照'
    }
    if (kind === '示例') {
      const other = this.lib.profiles.some((v: Profile) => v.name === '海岸计划')
      body.text = sample(other)
      this.title = other ? '青山计划' : '海岸计划'
    } else if (kind === '文件') {
      body.text = await localFile()
      if (!body.text) return
      // Files are untrusted input too. Route their contents through the same
      // classifier as text, clipboard and QR imports before parsing YAML.
      const candidate = recognizeImport(body.text, new ImportSource('file', body.text))
      if (candidate.batchText) {
        // A file may contain several labeled or newline-separated subscription
        // addresses. Hand all normalized entries to the existing batch flow so
        // none are silently dropped after classification.
        this.beginBatch(candidate.batchText)
        return
      } else if (candidate.subscriptionUrl) {
        const draft = new ProfileBatch()
        this.error = draft.add(candidate.subscriptionUrl) || draft.problem()
        if (this.error) return
        await this.checkExisting(draft)
        this.error = draft.problem()
        if (this.error) return
        body.url = candidate.subscriptionUrl
        const remote = await download(body.url)
        body.text = remote.text
        p.usage = remote.usage
        headerName = remote.title
        kind = '订阅'
        p.source = kind
      } else if (candidate.nodeLinks.length) {
        body.text = await core<string>({ op: 'share-links', text: candidate.nodeLinks.join('\n') })
        kind = '节点分享'
        p.source = kind
      } else if (candidate.configText) {
        body.text = candidate.configText
        kind = '文本'
        p.source = kind
      } else {
        this.error = this.importProblem(candidate)
        return
      }
    } else if (kind === '订阅') {
      const raw = content || (replacing ? oldBody.url : this.input.trim())
      const candidate = recognizeImport(raw, new ImportSource('text', raw))
      if (candidate.subscriptionUrl) {
        body.url = candidate.subscriptionUrl
        const remote = await download(body.url)
        body.text = remote.text
        p.usage = remote.usage
        headerName = remote.title
      } else if (candidate.nodeLinks.length) {
        body.text = await core<string>({ op: 'share-links', text: candidate.nodeLinks.join('\n') })
        kind = '节点分享'
        p.source = kind
      } else if (candidate.configText) {
        body.text = candidate.configText
        kind = '文本'
        p.source = kind
      } else {
        this.error = this.importProblem(candidate)
        return
      }
    } else { body.text = content || this.input }
    if (['订阅', '文本', '文件', '节点分享'].includes(kind)) {
      const sanitized = await core<SanitizedSubscription>({ op: 'sanitize', text: body.text })
      body.text = sanitized.text
      if (!Number.isSafeInteger(sanitized.nodeSkipCount) || sanitized.nodeSkipCount < 0) throw new Error('reply')
      this.nodeSkipCount = sanitized.nodeSkipCount
      this.cleanedTransportTrust = sanitized.removed
    }
    if (replacing) {
      p.routing = copy(previous.routing)
      // A parser revision can exclude comments, stripped keys and the subscription address.
      p.payloadKey = oldBody.url === body.url && oldBody.text === body.text ? previous.payloadKey : id()
    }
    try {
      p.info = await core<Details>(profileRequest(body.text, p.routing))
      if (kind === '集合快照') {
        const skip = p.info.nodeSkipCount
        if (skip === undefined || !Number.isSafeInteger(skip) || skip < 0) throw new Error('reply')
        this.nodeSkipCount = skip
      }
    } catch (e) {
      // Subscription downloads are untrusted input. Keep the parser's strict
      // transport policy, but tell the user why this subscription was rejected.
      const code = (e as Error).message
      if (['订阅', '文本', '文件', '节点分享'].includes(kind) && code === 'transportTrust') throw new Error('subscriptionTrust')
      throw new Error(code || 'reply')
    }
    if (kind === '订阅') {
      identifySubscription(p, body.url, headerName, replacing ? previous : undefined)
      this.title = !this.lib.privacy && p.manualName ? p.name : ''
    }
    if (replacing) {
      p.mode = previous.mode
      p.note = previous.note || ''
      p.pinned = !!previous.pinned
      p.favorites = previous.favorites.filter((n: string) => favoriteTarget(p, n))
      p.picks = retainedPicks(p.info, previous.picks, p.mode)
    }
    const delta = replacing ? await compareParameters(oldBody.text, body.text) : undefined
    if (replacing && (previous.id !== this.detail().id || original !== JSON.stringify(this.detail()))) {
      throw new Error('expired')
    }
    this.changes = replacing ? profileChanges(previous, p, this.lib.privacy) : new ProfileChanges()
    this.updateRisk = replacing ? assessUpdate(previous, p, this.changes, oldBody.url !== body.url,
      this.nodeSkipCount, delta) : new UpdateRisk()
    this.previewBase = original
    this.previewTarget = replacing ? p.id : ''
    this.inspection = ''
    this.inspectedNodes = 0
    this.moreNodes = false
    this.showChanges = false
    this.previewNotice = ''
    if (replacing) {
      const changed = oldBody.text !== body.text || oldBody.url !== body.url || previous.info.revision !== p.info.revision
      this.previewNotice = changed ? '保存后替换当前配置，并保留上一版。' : '配置未变。'
      if (this.locked() && this.phase !== 'active') this.previewNotice = '连接状态待确认，将另存为新配置。'
      else if (this.phase === 'active' && this.receipt.id === p.id && this.receipt.revision !== p.info.revision) {
        this.previewNotice += '重连后生效。'
      }
    }
    this.payload = body
    this.pending = p
    this.open('预览配置')
  }

  private dualStack(): boolean {
    return this.phase === 'active' ? this.receipt.ipv6 === true : this.lib.ipv6 === true
  }

  private previewCopy(text: string, title: string, source: Profile): void {
    const page = this.panel
    this.work(async () => {
      const p = new Profile()
      p.id = id()
      p.source = source.source === '示例' ? '示例' : '本地副本'
      if (source.id) {
        p.routing = copy(source.routing)
        p.mode = source.mode
      }
      p.info = await core<Details>(profileRequest(text, p.routing))
      const count = p.info.nodeSkipCount
      if (count === undefined || !Number.isSafeInteger(count) || count < 0) throw new Error('reply')
      if (!this.mounted || this.panel !== page) return
      const owner = page === '配置脚本' || page === '配置备份' ||
        (page === '代理集合与链式代理' && this.trail[this.trail.length - 1] === '配置详情') ? this.detail() :
        page === '代理集合与链式代理' ? this.draft() : this.shown()
      if (source.id && (owner.id !== source.id || owner.info.revision !== source.info.revision ||
        owner.updated !== source.updated)) throw new Error('expired')
      p.picks = retainedPicks(p.info, source.picks, p.mode)
      const body = new Payload()
      body.text = text
      this.nodeSkipCount = count
      this.cleanedTransportTrust = 0
      this.payload = body
      this.pending = p
      this.kind = p.source
      this.title = title
      this.open('预览配置')
    })
  }

  private compareSubscription(): void {
    const pending = this.pending
    const latest = this.payload
    const lib = this.lib
    const visit = this.visit
    const previous = current(lib.profiles, pending.id)
    if (!previous || this.previewTarget !== pending.id || this.previewBase !== JSON.stringify(previous)) {
      this.toast('配置已更改，请重新预览')
      return
    }
    const active = (): boolean => this.mounted && this.visible && this.visit === visit && this.screenLease.allowed() &&
      this.panel === '预览配置' && this.pending === pending && this.payload === latest && this.lib === lib
    this.work(async () => {
      const prior = await this.vault.payload(previous)
      const page = await inspectChanges(pending.info.nodes, previous.info.nodes, this.inspectedNodes,
        (old: boolean) => core<string[]>({ op: 'lines', text: old ? prior.text : latest.text }),
        (old: boolean, name: string) => core<Destination>({ op: 'endpoint', text: old ? prior.text : latest.text, node: name }), active)
      if (!active() || this.previewBase !== JSON.stringify(previous)) throw new Error('expired')
      this.inspection += (this.inspection ? '\n' : '') + page.text
      this.inspectedNodes = page.next
      this.moreNodes = page.next < page.total
    })
  }

  private async accept(confirmed: boolean = false): Promise<void> {
    if (this.previewTarget && this.previewTarget === this.pending.id &&
      this.previewBase !== JSON.stringify(current(this.lib.profiles, this.pending.id))) throw new Error('expired')
    const review = this.previewTarget === this.pending.id && this.updateRisk?.high
    if ((this.nodeSkipCount > 0 || review) && !confirmed) {
      const pending = this.pending
      const body = this.payload
      const count = this.nodeSkipCount
      AppDialog.warning(this.getUIContext(), {
        title: count ? '保存有证书风险的配置？' : '保存高风险更新？',
        message: count ? nodeTrustTitle(count, pending.info.nodes.length) + '，服务器可能被冒充。' +
          (review && this.updateRisk.otherRisks ? '\n' + this.updateRisk.otherRisks : '') : this.updateRisk.summary,
        primaryButton: { value: '取消', action: () => {} },
        secondaryButton: { value: '仍要保存', action: () => {
          if (!this.mounted || this.panel !== '预览配置' || this.pending !== pending || this.payload !== body ||
            count !== this.nodeSkipCount || this.busy) return
          this.work(() => this.accept(true))
        } }
      })
      return
    }
    const pending = this.pending
    const payload = this.payload
    const baseline = this.lib
    const visit = this.visit
    const p = editProfile(pending)
    const body = new Payload()
    body.text = payload.text
    body.url = payload.url
    if (payload.template) body.template = payload.template
    const checked = await core<Details>(profileRequest(body.text, p.routing))
    if (!this.mounted || !this.visible || this.visit !== visit || this.panel !== '预览配置' ||
      this.pending !== pending || this.payload !== payload || this.lib !== baseline ||
      body.text !== payload.text || body.url !== payload.url || body.template !== payload.template ||
      (this.previewTarget === p.id && this.previewBase !== JSON.stringify(current(baseline.profiles, p.id)))) {
      throw new Error('expired')
    }
    if (!checked.revision || checked.revision !== p.info.revision || checked.nodeSkipCount !== this.nodeSkipCount ||
      checked.rules !== p.info.rules || checked.effective !== p.info.effective ||
      JSON.stringify(checked.nodes) !== JSON.stringify(p.info.nodes)) throw new Error('previewChanged')
    p.info = checked
    // If HarmonyOS has not confirmed that the previous VPN session is gone,
    // protect the profile that may still back that session. A freshly imported
    // subscription is safe to keep as a separate profile, however. Forking it
    // here lets users finish importing while preserving the last known runtime
    // configuration and avoids treating a valid preview as an expired action.
    const guardedSession = this.locked() && this.phase !== 'active'
    p.updated = Date.now()
    const data = editLibrary(this.lib)
    let replacing = current(data.profiles, p.id)
    if (guardedSession && replacing) {
      p.id = id()
      p.payloadKey = id()
      replacing = undefined
    }
    if (p.source === '订阅') {
      if (!this.lib.privacy || !replacing) setSubscriptionName(p, this.title)
    } else p.name = this.title.trim() || p.source + ' · ' + stamp(p.updated)
    if (replacing && (replacing.info.revision !== p.info.revision || replacing.payloadKey !== p.payloadKey)) {
      this.backup(data, replacing)
    }
    if (replacing) data.profiles = data.profiles.map((v: Profile) => v.id === p.id ? p : v)
    else data.profiles = [p].concat(data.profiles)
    data.profiles.sort((a: Profile, b: Profile) => Number(!!b.pinned) - Number(!!a.pinned))
    if (!data.selected) data.selected = p.id
    await this.commit(data, (replacing ? '更新' : '导入') + ' · ' + p.id.slice(0, 6), p, body)
    await this.vault.prune(data)
    this.payload = new Payload()
    this.input = ''
    this.focusId = p.id
    this.resetGroup()
    if (this.batchActive()) { await this.advanceBatch(true); return }
    this.go(2)
  }

  private backup(data: Library, source: Profile): void {
    keepVersion(data, source, this.locked() ? this.session.command.id : '', this.session.command.revision)
  }

  private compareHistory(source: Profile): void {
    const baseline = this.lib
    const visit = this.visit
    this.work(async () => {
      const prior = current(baseline.previous, source.id)
      const active = current(baseline.profiles, source.id)
      if (!prior || !active || active.payloadKey !== source.payloadKey) throw new Error('expired')
      const oldBody = await this.vault.payload(prior)
      const newBody = await this.vault.payload(active)
      const delta = await compareParameters(oldBody.text, newBody.text)
      if (!this.mounted || !this.visible || visit !== this.visit || baseline !== this.lib) throw new Error('expired')
      const diff = profileChanges(prior, active)
      const risk = assessUpdate(prior, active, diff, oldBody.url !== newBody.url, active.info.nodeSkipCount || 0, delta)
      AppDialog.notice(this.getUIContext(), {
        title: '与上一版对比',
        message: risk.summary + '\n' + risk.parameters + '\n' + diff.summary +
          (oldBody.text === newBody.text ? '\n配置正文未变。' : '\n配置正文有变化。'),
        confirm: { value: '关闭', action: () => {} }
      })
    })
  }

  private restore(source: Profile, selectPrior: boolean = false): void {
    if (this.locked() || this.busy) return
    const baseline = this.lib
    const visit = this.visit
    const version = selectPrior ? this.failedRevision : ''
    const op = this.session.command.op
    const valid = (): boolean => this.lib === baseline && this.visit === visit && !this.locked() &&
      this.session.command.op === op && (!selectPrior || (this.phase === 'failed' &&
      !!op && op === this.failedOp && this.failedFrom === source.id && version === this.failedRevision && !!version))
    AppDialog.show(this.getUIContext(), {
      title: selectPrior ? '恢复连接前配置？' : '恢复上一版？',
      message: '「' + this.nickname(source) + '」。' + (selectPrior ? '恢复当时的配置、DNS 和 IPv6。需手动连接。' :
        '用上一版替换节点、规则和应用范围。当前版本会作为历史保留。'),
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '恢复', action: () => {
        this.work(async () => {
          if (!valid()) throw new Error('expired')
          const data = editLibrary(baseline, source.id)
          const item = current(data.profiles, source.id, source.info.revision)
          const prior = selectPrior && item?.info.revision === version ? item : current(data.previous, source.id, version)
          if (!prior || !item || source.payloadKey !== item.payloadKey ||
            (selectPrior && (prior.payloadKey || '') !== this.failedKey)) throw new Error('revision')
          const body = await this.vault.payload(prior)
          const request = profileRequest(body.text, prior.routing)
          request.revision = prior.info.revision
          const details = await core<Details>(request)
          if (!valid()) throw new Error('expired')
          if (prior.info.revision !== details.revision) throw new Error('revision')
          if (prior !== item) {
            this.backup(data, item)
            if (prior.source === '订阅') setSubscriptionName(prior, item.manualName ? item.name : '')
            data.profiles[data.profiles.indexOf(item)] = prior
          }
          if (selectPrior) {
            data.selected = prior.id
            data.dnsServers = this.failedDns.slice()
            data.ipv6 = this.failedDual
          }
          await this.commit(data, '恢复配置 · ' + source.id.slice(0, 6))
          if (selectPrior) {
            this.restarting = ''
            this.failedFrom = ''
            this.failedDns = []
            if (this.restartCopy) this.acknowledgeRestart()
          }
          this.resetGroup()
          this.go(2)
        })
      } }
    })
  }

  private ruleProfile(): Profile {
    return this.scopeOwner ? current(this.lib.profiles, this.scopeOwner) || this.noProfile : this.draft()
  }

  private async saveRouting(source: Profile, routing: Routing): Promise<Profile> {
    if (this.busy || (this.locked() && this.phase !== 'active') || this.ruleProfile().id !== source.id) throw new Error('expired')
    this.busy = true
    try {
      const data = editLibrary(this.lib, source.id)
      const p = current(data.profiles, source.id, source.info.revision)
      if (!p) throw new Error('revision')
      const body = await this.vault.payload(p)
      const before = editProfile(p)
      p.routing = copy(routing)
      p.info = await core<Details>(profileRequest(body.text, p.routing))
      if (before.info.revision !== p.info.revision) this.backup(data, before)
      await this.commit(data, '修改分流 · ' + p.id.slice(0, 6), p, body)
      if (!this.scopeOwner) this.directSection = ''
      this.appDraft = false
      if (this.phase === 'active' && this.receipt.id === source.id && this.lib.selected === source.id && this.changed()) setTimeout(() => {
        if (this.mounted && this.receipt.id === p.id && this.lib.selected === p.id && this.changed()) this.askRestart(p)
      }, 100)
      await this.vault.prune(data)
      return p
    } finally { this.busy = false; this.receiveJump() }
  }

  private async select(p: Profile, keepList: boolean = false): Promise<void> {
    const data = editLibrary(this.lib)
    data.selected = p.id
    this.restarting = ''
    await this.commit(data, '预选 · ' + p.id.slice(0, 6))
    if (!this.locked()) this.resetGroup()
    this.failedFrom = ''
    this.focusId = p.id
    if (keepList) this.toast('下次连接将使用该配置')
    else this.go(0)
  }

  private remove(p: Profile): void {
    if (this.locked() && p.id === this.session.command.id) return
    AppDialog.warning(this.getUIContext(), {
      title: '删除配置？', message: '将删除「' + this.nickname(p) + '」及其历史版本' +
        (p.source === '订阅' ? '和订阅地址。' : '。') + '已保存的备份会保留。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '删除', action: () => {
        this.work(async () => {
          if (this.locked() && p.id === this.session.command.id) return
          const data = editLibrary(this.lib)
          data.previous = data.previous.filter((v: Profile) => v.id !== p.id)
          data.profiles = data.profiles.filter((v: Profile) => v.id !== p.id)
          if (data.selected === p.id) data.selected = data.profiles[0]?.id || ''
          await this.commit(data, '删除 · ' + p.id.slice(0, 6))
          this.focusId = ''
          await this.vault.prune(data)
          this.resetGroup()
          this.open('')
        })
      } }
    })
  }

  private async checkExit(ipv6Only: boolean = false): Promise<void> {
    if (this.lib.privacy || (ipv6Only && !this.receipt.ipv6)) return
    if (this.checkingExit || this.phase !== 'active' || this.shown().routing.scope.mode === 'only') return
    const op = this.receipt.op
    const generation = this.lastGeneration
    const epoch = this.receipt.epoch
    this.checkingExit = true
    const family = ipv6Only ? 'IPv6' : 'IPv4'
    let message = family + ' 请求未成功，请检查网络或节点。'
    try {
      const region = await inspectExit(this.receipt.ipv6 === true, ipv6Only)
      message = family + ' 请求 · 网站看到 ' + region + ' · ' + stamp(Date.now())
    } catch {} finally { this.checkingExit = false }
    if (this.mounted && this.phase === 'active' && this.receipt.op === op && this.receipt.epoch === epoch &&
      generation === this.lastGeneration && Date.now() - this.receipt.at < 12000) this.lastExit = message
  }

  @State private pathResult: string = ''

  private baseline(): void {
    if (this.locked() || this.busy) return
    this.work(async () => {
      const p = this.shown()
      this.pathResult = '正在检查…'
      try {
        this.pathResult = await checkRoute((await this.vault.payload(p)).text, this.leaf())
      } catch (e) { this.pathResult = (e as Error).message === 'protocol' ?
        '该节点不支持 TCP 直连预检，请连接后测试网站。' : describe((e as Error).message) }
    })
  }

  private askKernel(): void {
    const baseline = this.lib
    const origin = kernelMode()
    const target = origin === 2
    const visit = this.visit
    const valid = (): boolean => this.mounted && this.visible && this.ready && this.visit === visit &&
      this.panel === '内核版本' && this.screenLease.allowed() && this.lib === baseline && !this.locked() &&
      !this.restartId && !this.latencyJob && !this.batch.running && !this.updatingDue && !this.progress
    if (!valid() || this.busy || origin < 2 || origin !== this.kernel) {
      this.toast('请先断开连接，等待当前操作结束后重试')
      return
    }
    AppDialog.show(this.getUIContext(), {
      title: target ? '切换到候选内核？' : '回退到稳定内核？',
      message: '先离线检查内核与 ' + baseline.profiles.length + ' 份配置' +
        (baseline.previous.length ? '及 ' + baseline.previous.length + ' 个历史版本' : '') + '。' +
        (target && baseline.profiles.length ? '切换前会更新内核备份。' : '') +
        '\n\n通过后，下次连接将使用所选内核。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: target ? '切换内核' : '回退内核', action: () => {
        if (!valid() || this.busy || kernelMode() !== origin) return
        this.work(async () => {
          this.kernelHint = '正在离线检查内核与配置…'
          try {
            await switchChecked(this.vault, baseline, target, this.getUIContext().getHostContext()!.cacheDir +
              (target ? '/kernel-candidate' : '/kernel-stable'), valid)
            this.updateProtection()
            this.check = '已通过 · 无网络接管'
            this.clearTests()
            this.kernelHint = '已启用' + kernelLabel(this.kernel) + '，下次连接时使用。'
          } catch (err) {
            this.kernel = kernelMode()
            this.kernelHint = (err as Error).message === 'cooldown' ? '候选版仍在保护期，请稍后重试。' :
              (err as Error).message === 'kernelSync' ? '已切换，但持久化未确认。请重启并核对内核版本。' :
              (err as Error).message === 'revision' ? '有配置不兼容，已保留原内核。' :
              '未能确认切换，请检查连接状态、配置或存储空间。'
          }
        })
      } }
    })
  }

  private selfTest(): void {
    this.work(async () => {
      const token = await this.vault.beginKernelCheck()
      this.check = '正在检查'
      const home = this.getUIContext().getHostContext()!.cacheDir + '/check'
      try {
        const a = await core<Details>({ op: 'parse', text: sample(false) })
        const b = await core<Details>({ op: 'parse', text: sample(true) })
        const stripped = await core<Details>({ op: 'parse', text: 'mixed-port: 8888\nallow-lan: true\nexternal-controller: 0.0.0.0:8889\n' + sample(false) })
        if (!stripped.stripped || stripped.revision !== a.revision) throw new Error('listener')
        if (a.revision === b.revision) throw new Error('revision')
        let rejected = false
        try { await core<Details>({ op: 'parse', text: 'proxies: [' }) } catch { rejected = true }
        if (!rejected) throw new Error('yaml')
        const state = await core<Summary>({ op: 'selftest', home: home, text: sample(false), mode: 'rule',
          custom: ['DOMAIN,private.example.org,REJECT'], fallback: 'DIRECT' })
        this.check = state.running && state.faults === 0 ? '已通过 · 无网络接管' : '内核异常'
      } catch (e) { this.check = '未通过'; throw e as Error }
      finally {
        if (token) {
          await this.vault.reviewKernel(token, this.check !== '已通过 · 无网络接管')
          this.updateProtection()
        }
      }
    })
  }

  private setPrivacy(v: boolean): void {
    if (this.lib.privacy === v || this.busy) return
    this.work(async () => {
      const data = editLibrary(this.lib)
      if (v) await changeHistory(this.vault, false)
      data.privacy = v
      this.stopDetails()
      this.localAddress = ''
      this.proxyQuickQuery = ''
      this.proxySearchOpen = []
      this.proxySearch = false
      this.filter = ''
      this.listing = new Listing()
      this.updateResults = []
      this.flow = new Flow()
      this.flowEpoch = ''
      this.observe.pause()
      this.clearTests()
      await this.commit(data)
    })
  }

  @Builder
  private symbol(icon: Resource, color: ResourceColor = accent, size: number = 21) {
    Image(icon).width(size).height(size).fillColor(color).objectFit(ImageFit.Contain).accessibilityLevel('no')
  }

  @Builder
  private note(text: () => string, color: ResourceColor = muted) {
    Text(text()).fontSize(14).lineSpacing(LengthMetrics.vp(4)).fontColor(color).width('100%').padding({ left: 5, right: 5, top: 3, bottom: 3 })
  }

  @Builder
  private heading(text: string) {
    Text(text).fontSize(18).fontWeight(FontWeight.Bold).fontColor(ink).width('100%')
      .padding({ left: 5, top: 10, bottom: 2 })
  }

  @Builder
  private action(label: string, click: () => void, primary: boolean = true, enabled: () => boolean = () => true) {
    Button(label).fontSize(16).fontWeight(FontWeight.Medium).width('100%').constraintSize({ minHeight: 50 })
      .fontColor(label === '删除网站' || label === '清空记录' ? $r('app.color.dialog_destructive') :
        primary ? Color.White : accent)
      .backgroundColor(label === '删除网站' || label === '清空记录' ? $r('app.color.danger_bg') :
        primary ? $r('app.color.primary') : tint)
      .enabled(!this.busy && enabled() && this.ready).onClick(click)
  }

  @Builder
  private menu(icon: Resource, title: () => string, summary: () => string, click: () => void) {
    Row({ space: 14 }) {
      Stack() { this.symbol(icon) }.width(42).height(42).borderRadius(16).backgroundColor(tint)
      Column({ space: 4 }) {
        Text(title()).fontSize(17).fontWeight(FontWeight.Medium).fontColor(ink)
        if (summary()) { Text(summary()).fontSize(13).fontColor(muted).maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis }) }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      this.symbol($r('app.media.ic_chevron'), muted, 16)
    }.width('100%').padding(16).backgroundColor(card).borderRadius(23).onClick(click)
    .accessibilityGroup(true).accessibilityText(summary() ? title() + '，' + summary() : title())
  }

  @Builder
  private badge(text: string, color: ResourceColor = accent) {
    Text(text).fontSize(12).fontWeight(FontWeight.Medium).fontColor(color).padding({ left: 10, right: 10, top: 5, bottom: 5 })
      .backgroundColor(tint).borderRadius(16)
  }

  @Builder
  private stat(label: string, value: () => string) {
    Row({ space: 12 }) {
      Text(label).fontSize(15).fontColor(muted)
      Text(value()).fontSize(15).textAlign(TextAlign.End).layoutWeight(1).fontColor(ink)
    }.constraintSize({ minHeight: 46 }).width('100%')
  }

  @Builder
  private home() {
    Home({ editing: this.editingHome, localAddress: this.localAddress, removeCard: (name: string) => {
        this.layout.hidden = this.layout.hidden.concat([name])
        this.persist()
      }, profile: new HomeProfile(this.shown(), this.group().name), nickname: this.nickname(this.shown()), phase: this.phase, status: this.sessionLabel(),
      privacy: this.lib.privacy, nextName: this.phase === 'active' && this.lib.selected !== this.receipt.id ? this.nickname(this.selected()) : '',
      since: this.receipt.since || 0, draft: this.pendingSettings().length > 0,
      problem: this.reason ? this.issueReason() : this.phase === 'unknown' ? '状态待确认' : '',
      group: this.group().name, node: this.chosen(this.group()), leaf: this.leaf(), mode: this.mode(),
      delay: this.result(this.mode() === 'direct' ? 'DIRECT' : this.group().name) || this.result(this.leaf()), lastExit: this.lastExit, checking: this.checkingExit,
      dual: this.dualStack(), network: this.network, system: deviceInfo.osFullName + '  ·  FlClash V0.9.6.8', layout: this.layout, view: new TrafficSummary(this.view),
      platformResults: this.serviceResults, checkPlatforms: (items: string[]) => this.request('service', items),
      siteAction: this.testAction('site'), serviceAction: this.testAction('service'),
      toggleTests: (kind: string) => this.toggleTests(kind), websites: this.websiteResults, points: this.chart, split: this.split, compact: this.compact, busy: this.busy || !this.ready ||
        (this.locked() && this.phase !== 'active' && this.phase !== 'unknown' && this.phase !== 'starting'), progress: this.progress,
      navigate: (key: string) => this.destination(key), choose: (v: number) => this.prefer('period', v),
      change: (mode: string) => { this.resetGroup(); this.work(() => this.issue('mode', mode)) },
      test: (urls: string[]) => this.request('site', urls) })
    if (this.protection && !this.locked()) {
      FeedbackCard({ kind: 'warning', message: this.protection, actionLabel: '查看内核版本',
        onAction: () => this.open('内核版本') })
    }
    if (!this.locked() && !this.restartId && (this.restartUnreadable || this.restartCopy)) {
      FeedbackCard({ kind: 'warning', title: this.restartUnreadable ? '重连备份无法核验' : '重连结果待确认',
        message: '已暂停自动重连和自动更新。请先核对当前配置。' })
      if (!this.restartUnreadable) {
        this.action('查看重连前备份', () => this.libraryAction('restart'), false)
        this.action('保留当前配置', () => this.acknowledgeRestart(), false)
      } else {
        this.action('本次继续使用', () => { this.restartUnreadable = false }, false)
      }
    }
    if (this.phase === 'failed' && this.failedFrom && this.failedOp && this.failedOp === this.session.command.op) {
      this.action('恢复原配置，下次连接使用', () => {
        const p = current(this.lib.profiles, this.failedFrom)
        if (!p) { this.toast('原配置已不存在'); return }
        if (!runtimeProfile(this.lib, p.id, this.failedRevision)) {
          this.toast('无法核实原配置版本，请手动选择配置')
          return
        }
        this.restore(p, true)
      }, false)
    }
    if (!this.shown().id) {
      this.menu($r('app.media.ic_flare'), () => '离线体验', () => '用示例检查规则与内核，不接管网络',
        () => this.work(() => this.preview('示例')))
    }
  }

  @State private profileQuery: string = ''

  @Builder
  private profiles() {
    ProfileList({
      lib: $lib, marked: $marked, multi: $multi, focusId: $focusId, profileQuery: $profileQuery,
      phase: this.phase, commandId: this.session.command.id, activeId: this.receipt.id,
      activeMode: this.mode(), statusLabel: this.sessionLabel(), draft: this.pendingSettings().length > 0, lowHeight: this.lowHeight,
      split: this.split, busy: this.busy, ready: this.ready, updateResults: this.updateResults,
      open: (name: string) => this.destination(name),
      toast: (message: string) => this.toast(message),
      useProfile: (key: string) => {
        const item = current(this.lib.profiles, key)
        if (item && !this.locked()) this.work(() => this.select(item, true))
      },
      operate: (key: string, action: string) => this.profileOperation(key, action),
      deleteMarked: () => this.deleteMarked()
    })
  }

  @Builder
  private profileHeader() {
    if (this.lib.profiles.length && !this.multi) {
      Row() {
        Stack() { glyph($r('sys.symbol.arrow_clockwise'), ink, 20) }.width(46).height(46)
          .onClick(() => this.confirmUpdates()).accessibilityText('更新全部订阅')
        Stack() { glyph($r('sys.symbol.sort'), ink, 20) }.width(46).height(46)
          .onClick(() => this.open('配置排序')).accessibilityText('配置排序')
      }.backgroundColor(card).borderRadius(24).enabled(this.ready && !this.busy)
      this.circle($r('sys.symbol.plus'), '添加配置', () => {
        this.profileQuery = ''
        this.open('添加配置')
      })
    }
  }

  private profileOperation(key: string, action: string): void {
    const p = current(this.lib.profiles, key)
    if (!p || this.busy || this.multi) return
    this.focusId = key
    if (action === '编辑' && !this.lib.privacy) {
      this.input = ''
      this.title = p.source === '订阅' && !p.manualName ? '' : p.name
      this.profileNote = p.note || ''
      this.open('编辑订阅')
    } else if (action === '同步' && p.source === '订阅') {
      this.work(() => this.preview('订阅', true))
    } else if (action === '删除') {
      if (this.locked() && this.session.command.id === key) { this.toast('当前配置受保护'); return }
      this.remove(p)
    } else if (action === '批量选择') {
      this.profileQuery = ''; this.marked = []; this.multi = true
      this.go(2)
    } else if (action === '扩展' || action === '配置详情') this.open(action)
  }

  private async saveProfileOrder(keys: string[]): Promise<void> {
    const data = editLibrary(this.lib)
    const profiles = new Map<string, Profile>()
    data.profiles.forEach((p: Profile) => { profiles.set(p.id, p) })
    if (keys.length !== data.profiles.length) throw new Error('expired')
    const ordered: Profile[] = []
    for (const key of keys) {
      const item = profiles.get(key)
      if (!item || !!item.pinned !== !!data.profiles[ordered.length].pinned) throw new Error('expired')
      ordered.push(item)
      profiles.delete(key)
    }
    data.profiles = ordered
    await this.commit(data)
    this.pop()
  }

  private nodeKind(name: string): string {
    return this.nodes.memberKind(this.shown(), name)
  }

  private delayColor(name: string): ResourceColor {
    const item = this.nodes.result(this.delays, name)
    if (!item) return accent
    if (item.status === 'skipped') return muted
    const tone = nodeTone(item.delay)
    return tone === 'fast' ? $r('app.color.fast') : tone === 'moderate' ? $r('app.color.moderate') : $r('app.color.slow')
  }

  private delayText(name: string): string {
    const pending = this.phase === 'active' ? this.observe.pending('delay', name) : this.waitingNodes.has(name) ? '待测' : ''
    return pending || this.result(name) || '测速'
  }

  private proxyCatalog(): Group[] {
    return this.nodes.catalog(this.shown(), this.mode())
  }

  private proxyCurrent(quick: boolean = false): Group {
    return this.nodes.browse(this.shown(), this.mode(), quick ? this.proxyQuickGroup : this.proxyBrowse, this.inspected)
  }

  private proxyFocused(g: Group, quick: boolean): boolean {
    return !!this.located && this.proxyCurrent(quick).name === g.name
  }

  private proxyRows(g: Group, quick: boolean): string[] {
    return this.nodes.members(g.nodes, this.shown().info.protocols, this.draft().favorites,
      quick ? this.proxyQuickQuery : this.filter, !quick && this.onlyStars, !quick && this.hideFailed,
      this.delays, this.proxyFocused(g, quick) ? this.chosen(g) : '', this.layout.sort,
      !!this.progress && !!this.proxyProbe && this.feedbackSource === 'delay')
  }

  private proxyResults(): Group[] {
    const groups = this.proxyCatalog()
    if (!this.filter.trim() && !this.onlyStars && !this.hideFailed) return groups
    return groups.filter((g: Group) => this.proxyRows(g, false).length > 0)
  }

  private prepareProxyQuick(): void {
    this.proxyQuickGroup = this.group().name
    this.proxyQuickQuery = ''
    this.located = ''
    this.limit = 40
  }

  private browseProxy(g: Group, quick: boolean, toggle: boolean = false): void {
    if (this.lib.privacy || !this.nodes.contains(this.shown(), this.mode(), g)) return
    this.located = ''
    this.limit = 40
    if (quick) this.proxyQuickGroup = g.name
    else {
      this.proxyBrowse = g.name
      if (toggle && !this.filter.trim() && this.proxyCatalog().length === 1) {
        this.collapsedSingleGroup = this.collapsedSingleGroup === g.name ? '' : g.name
      } else if (toggle) {
        const list = this.filter.trim() ? this.proxySearchOpen : this.proxyOpen
        const next = list.includes(g.name) ? list.filter((name: string) => name !== g.name) : list.concat([g.name])
        if (this.filter.trim()) this.proxySearchOpen = next
        else this.proxyOpen = next
      }
    }
  }

  private locateProxy(g: Group, quick: boolean): void {
    if (this.lib.privacy || !this.nodes.contains(this.shown(), this.mode(), g)) return
    if (this.proxyFocused(g, quick)) { this.located = ''; return }
    if (!g.nodes.includes(this.chosen(g))) { this.toast('本组没有已选节点'); return }
    this.browseProxy(g, quick)
    this.located = this.chosen(g)
    if (quick) this.proxyQuickQuery = ''
    else {
      this.filter = ''
      this.proxySearchOpen = []
      this.collapsedSingleGroup = ''
      if (!this.proxyOpen.includes(g.name)) this.proxyOpen = this.proxyOpen.concat([g.name])
    }
  }

  private probeProxy(g: Group, names: string[]): void {
    if (this.progress || this.busy || this.lib.privacy || !this.nodes.contains(this.shown(), this.mode(), g)) return
    this.nodes.freeze(this.delays)
    this.proxyProbe = g.name
    this.probeNodes(names)
    if (!this.progress) this.proxyProbe = ''
  }

  private favorite(g: Group, name: string): void {
    if (this.lib.privacy || !this.nodes.contains(this.shown(), this.mode(), g)) return
    this.work(async () => {
      const data = editLibrary(this.lib, this.shown().id)
      const item = current(data.profiles, this.shown().id)
      if (item) {
        if (!favoriteTarget(item, name)) { this.toast('待生效版本已移除此节点'); return }
        item.favorites = item.favorites.includes(name) ? item.favorites.filter((v: string) => v !== name) : item.favorites.concat([name])
        await this.commit(data)
      }
    })
  }

  private pickNode(g: Group, name: string): void {
    if (this.lib.privacy || this.busy || !this.ready || (this.locked() && this.phase !== 'active')) return
    if (!this.nodes.contains(this.shown(), this.mode(), g) || !g.nodes.includes(name)) {
      this.toast('配置已变化，请重新选择')
      return
    }
    if (g.kind !== 'select') { this.toast('本组会自动选节点'); return }
    this.work(async () => {
      if (this.chosen(g) !== name) {
        const online = this.phase === 'active'
        const background = this.mode() === 'global' && g.name !== 'GLOBAL'
        await this.issue('pick', '', g.name, name)
        this.toast(this.redact(g.name) + (online ? ' · 等待内核确认' : ' · 下次连接生效') +
          (background ? '，全局仍使用 GLOBAL' : ''))
      }
      this.located = ''
      if (this.proxySheet) this.proxySheet = false
      if (this.panel === '选择节点') this.pop()
    })
  }

  private proxyOption(key: string, index: number): void {
    if (key === '排序') { this.prefer('sort', index); return }
    if (key === '分组方式') {
      this.proxyTabs = index === 1
      this.layout.proxyTabs = this.proxyTabs
      if (!this.proxyTabs && !this.proxyOpen.includes(this.proxyCurrent().name)) {
        this.proxyOpen = this.proxyOpen.concat([this.proxyCurrent().name])
      }
    }
    if (key === '卡片间距') { this.proxySpacing = index; this.layout.proxySpacing = index }
    if (key === '卡片大小') { this.proxySize = index; this.layout.proxySize = index }
    if (key === '图标样式') { this.proxyIcons = index; this.layout.proxyIcons = index }
    this.persist()
  }

  @State private probeDoh: boolean = false
  @State private proxyPrefs: boolean = false
  @State private proxyMember: string = ''

  private toggleProxySearch(): void {
    this.proxySearch = !this.proxySearch
    this.proxyQuery(false, '')
  }

  @Builder
  private proxyChoices(key: string, choices: string[], selected: () => number) {
    Column({ space: 4 }) {
      Text(key).fontSize(14).fontColor(muted).width('100%').padding({ left: 8 })
      Row() {
        ForEach(choices, (label: string, i: number) => {
          this.pill(label, () => selected() === i, () => this.proxyOption(key, i))
        }, (label: string) => key + label)
      }.width('100%').padding(4).backgroundColor(card).borderRadius(26)
        .enabled(key !== '排序' || !this.progress)
    }.width('100%')
  }

  @Builder
  private proxyMenu() {
    Column({ space: 8 }) {
      Stack() {
        Text('代理设置').fontSize(18).fontWeight(FontWeight.Bold).fontColor(ink)
        Row() {
          this.circle($r('sys.symbol.xmark'), '关闭代理选项', () => { this.proxyPrefs = false })
        }.width('100%')
      }.width('100%')
      Scroll() {
        Column({ space: 12 }) {
          if (this.proxyTabs) {
            Button(this.located ? '显示全部节点' : '定位已选节点').fontSize(15).fontColor(accent)
              .height(44).width('100%').backgroundColor(tint).onClick(() => {
                this.proxyPrefs = false
                this.locateProxy(this.proxyCurrent(), false)
              })
          }
          this.proxyChoices('分组方式', ['列表', '标签页'], () => this.proxyTabs ? 1 : 0)
          this.proxyChoices('排序', ['默认', '延迟', '名称'], () => this.layout.sort)
          this.proxyChoices('卡片间距', ['宽松', '标准', '紧凑'], () => this.proxySpacing)
          this.proxyChoices('卡片大小', ['宽松', '标准', '紧凑'], () => this.proxySize)
          if (!this.proxyTabs) {
            this.proxyChoices('图标样式', ['色块', '纯图标', '隐藏'], () => this.proxyIcons)
          }
          Column() {
            this.switched('隐藏超时节点', () => this.hideFailed, (v: boolean) => { this.located = ''; this.hideFailed = v })
            this.switched('仅收藏', () => this.onlyStars, (v: boolean) => { this.located = ''; this.onlyStars = v })
            this.switched('精简卡片', () => this.layout.compact, (v: boolean) => { this.layout.compact = v; this.persist() })
          }.width('100%').backgroundColor(card).borderRadius(20)
          this.action('测速设置', () => { this.proxyPrefs = false; this.open('测速设置') }, false)
          this.action('集合与链式代理', () => { this.proxyPrefs = false; this.open('代理集合与链式代理') }, false)
        }.width('100%').padding({ bottom: 18 })
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Auto)
    }.width('100%').height('100%').padding({ left: 14, right: 14, top: 4 })
  }

  @Builder
  private proxyTestButton(g: Group) {
    Stack() {
      if (this.progress && this.proxyProbe === g.name) { glyph($r('sys.symbol.xmark'), accent, 16) }
      else { glyph($r('sys.symbol.bolt_fill'), ink, 17) }
    }.width(42).height(40).borderRadius(20).backgroundColor(surface)
      .onClick(() => { if (this.progress) this.cancelLatency(); else this.probeProxy(g, g.nodes) })
      .enabled(this.ready && !this.busy && !this.lib.privacy && (!this.progress || this.proxyProbe === g.name) && g.nodes.length > 0)
      .accessibilityText(this.progress && this.proxyProbe === g.name ? '取消检测' : this.redact(g.name) + '，全部测速')
  }

  @Builder
  private batchButton() {
    ForEach([this.proxyCurrent()], (g: Group) => {
      this.proxyTestButton(g)
    }, (g: Group) => this.shown().id + this.groupKey(g, 0))
  }

  @Builder
  private proxyActions() {
    if (this.shown().id && this.mode() !== 'direct' && !this.lib.privacy) {
      if (this.proxySearch) {
        this.circle($r('sys.symbol.xmark'), '退出搜索', () => this.toggleProxySearch())
      } else {
        this.circle($r('sys.symbol.magnifyingglass'), '搜索代理', () => this.toggleProxySearch())
      }
      if (this.proxyTabs && !this.progress) { this.batchButton() }
      else if (this.progress && this.feedbackSource === 'delay') {
        this.circle($r('sys.symbol.xmark'), '取消检测', () => this.cancelLatency())
      }
      Stack() { overflowGlyph(ink) }.width(48).height(48).borderRadius(24).backgroundColor(card)
        .enabled(this.ready && !this.busy).accessibilityGroup(true).accessibilityText('更多代理操作')
        .onClick(() => { this.proxyPrefs = true })
        .bindSheet($$this.proxyPrefs, this.proxyMenu(), {
          height: '78%', detents: ['78%', SheetSize.LARGE], showClose: false, dragBar: true, backgroundColor: surface
        })
    }
  }

  private proxyQuery(quick: boolean, text: string): void {
    this.located = ''
    this.limit = 40
    if (quick) this.proxyQuickQuery = text
    else {
      this.filter = text
      this.proxySearchOpen = text.trim() ? this.proxyResults().slice(0, 3).map((g: Group) => g.name) : []
    }
  }

  @Builder
  private proxyField(quick: boolean) {
    Row({ space: 6 }) {
      glyph($r('sys.symbol.magnifyingglass'), muted, 16)
      TextInput({ text: quick ? this.proxyQuickQuery : this.filter, placeholder: '搜索节点或协议' })
        .fontColor(ink).fontSize(15).padding({ left: 2, right: 2 }).height(44).layoutWeight(1)
        .backgroundColor(Color.Transparent).onChange((text: string) => this.proxyQuery(quick, text))
      if (quick ? !!this.proxyQuickQuery : !!this.filter) {
        Stack() { glyph($r('sys.symbol.xmark'), muted, 14) }
          .width(38).height(40).onClick(() => this.proxyQuery(quick, '')).accessibilityText('清空搜索')
      }
    }.width('100%').padding({ left: 13, right: 5 }).borderRadius(23).backgroundColor(card)
  }

  private proxyDirectory(quick: boolean): MenuElement[] {
    const selected = this.proxyCurrent(quick).name
    return this.proxyCatalog().map((g: Group): MenuElement => {
      return { value: (g.name === selected ? '✓  ' : '') + this.redact(g.name), action: () => this.browseProxy(g, quick) }
    })
  }

  @Builder
  private proxyRail() {
    Row({ space: 6 }) {
      Scroll() {
        Row({ space: 6 }) {
          ForEach(this.proxyCatalog(), (g: Group) => {
            Button(this.redact(g.name)).height(39).fontSize(14).padding({ left: 13, right: 13 })
              .constraintSize({ maxWidth: 215 })
              .backgroundColor(this.proxyCurrent().name === g.name ? $r('app.color.primary') : card)
              .fontColor(this.proxyCurrent().name === g.name ? Color.White : ink)
              .onClick(() => this.browseProxy(g, false))
              .accessibilityText(this.redact(g.name) + (this.proxyCurrent().name === g.name ? '，当前浏览' : ''))
          }, (g: Group, i: number) => this.shown().id + this.groupKey(g, i))
        }
      }.scrollable(ScrollDirection.Horizontal).layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Start)
      Stack() { glyph($r('sys.symbol.chevron_down'), ink, 17) }
        .width(40).height(40).borderRadius(20).backgroundColor(card)
        .bindMenu(this.proxyDirectory(false))
        .accessibilityText('展开组目录')
    }.width('100%')
  }

  private proxyExpanded(g: Group): boolean {
    if (this.filter.trim()) return this.proxySearchOpen.includes(g.name)
    if (this.proxyCatalog().length === 1) return this.collapsedSingleGroup !== g.name
    return this.proxyOpen.includes(g.name)
  }

  @Builder
  private proxySummary(g: Group, quick: boolean) {
    Row({ space: 8 }) {
      if (this.proxyIcons !== 2) {
        Text(Array.from(g.name)[0] || '组').fontColor(ink).fontSize(15).fontWeight(FontWeight.Medium)
          .width(32).height(32).borderRadius(11).textAlign(TextAlign.Center)
          .backgroundColor(this.proxyIcons === 0 ? surface : Color.Transparent).accessibilityLevel('no')
      }
      Column({ space: 1 }) {
        Text(this.redact(g.name)).fontSize(15).fontColor(ink).fontWeight(FontWeight.Medium)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.redact(this.chosen(g))).fontSize(12).fontColor(muted)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      if (!quick && !this.proxyExpanded(g)) {
        Text(this.nodes.algorithm(g.kind)).fontSize(11).fontColor(muted)
      }
    }.width('100%').constraintSize({ minHeight: 42 }).padding({ left: 3 })
      .accessibilityGroup(true).accessibilityText(this.redact(g.name) + '，' + this.nodes.algorithm(g.kind) +
        '，当前' + this.redact(this.chosen(g)) + '，' + g.nodes.length + ' 个选项')
  }

  @Builder
  private proxyHeader(g: Group, quick: boolean) {
    Row({ space: 3 }) {
      if (quick) {
        Stack() { this.proxySummary(g, true) }.layoutWeight(1)
          .bindMenu(this.proxyDirectory(true)).accessibilityText('切换策略组，' + this.redact(g.name))
      } else {
        Stack() { this.proxySummary(g, false) }.layoutWeight(1).onClick(() => this.browseProxy(g, false, true))
      }
      if (quick || this.proxyExpanded(g)) {
        Row() {
          Stack() {
            glyph($r('sys.symbol.scope'), this.proxyFocused(g, quick) ? accent : ink, 17)
          }.width(40).height(40).onClick(() => this.locateProxy(g, quick))
            .accessibilityText(this.proxyFocused(g, quick) ? '取消定位' : '定位已选节点')
          this.proxyTestButton(g)
        }.backgroundColor(surface).borderRadius(20)
      }
      if (quick) {
        Stack() { glyph($r('sys.symbol.chevron_down'), ink, 15) }.width(37).height(37).borderRadius(19)
          .backgroundColor(surface).bindMenu(this.proxyDirectory(true))
          .accessibilityText('展开组目录')
      } else {
        Stack() { glyph($r('sys.symbol.chevron_down'), ink, 15) }.width(37).height(37).borderRadius(19)
          .backgroundColor(surface).rotate({ angle: this.proxyExpanded(g) ? 0 : -90 })
          .onClick(() => this.browseProxy(g, false, true))
          .accessibilityText((this.proxyExpanded(g) ? '收起' : '展开') + this.redact(g.name))
      }
    }.width('100%')
  }

  @Builder
  private proxyTile(g: Group, name: string, anchor: string) {
    nodeTile({
      label: this.redact(name), kind: this.nodeKind(name), selected: this.chosen(g) === name, automatic: g.kind !== 'select',
      dense: this.layout.compact, size: this.proxySize, delay: this.delayText(name), delayColor: this.delayColor(name),
      canSelect: this.ready && !this.busy && (!this.locked() || this.phase === 'active'),
      canTest: this.ready && !this.progress && !this.busy && !this.lib.privacy,
      starred: this.nodes.favorite(this.draft().favorites, name), select: () => this.pickNode(g, name),
      test: () => this.probeProxy(g, [name]), favorite: () => this.favorite(g, name),
      menuVisible: this.proxyMember === anchor,
      showActions: () => {
        if (!this.lib.privacy && this.nodes.contains(this.shown(), this.mode(), g)) this.proxyMember = anchor
      },
      dismiss: () => { if (this.proxyMember === anchor) this.proxyMember = '' }
    })
  }

  private clearProxyFilters(quick: boolean): void {
    if (!quick) { this.onlyStars = false; this.hideFailed = false }
    this.proxyQuery(quick, '')
  }

  @Builder
  private proxyEmpty(quick: boolean) {
    Column({ space: 10 }) {
      glyph($r('sys.symbol.magnifyingglass'), accent, 28)
      Text('没有找到节点').fontSize(15).fontColor(ink)
      if (quick || (!this.onlyStars && !this.hideFailed)) {
        Button('清除筛选').fontColor(accent).backgroundColor(tint).fontSize(14).height(44)
          .onClick(() => this.clearProxyFilters(quick))
      }
    }.width('100%').padding({ top: 18, bottom: 18 })
  }

  @Builder
  private proxyGrid(g: Group, quick: boolean) {
    if (g.kind !== 'select') {
      Text(this.nodes.algorithm(g.kind) + ' · 由内核自动选择').fontSize(12).fontColor(muted)
    }
    if (this.proxyFocused(g, quick)) {
      Button('返回全部节点').height(36).fontSize(13).fontColor(accent).backgroundColor(tint)
        .onClick(() => { this.located = '' })
    } else if (quick ? !!this.proxyQuickQuery.trim() : !!this.filter.trim() || this.onlyStars || this.hideFailed) {
      if (this.proxyRows(g, quick).length > 0) {
        Button('测速 · ' + this.proxyRows(g, quick).length).height(36).fontSize(13).fontColor(accent).backgroundColor(tint)
          .enabled(!this.progress && !this.busy).onClick(() => this.probeProxy(g, this.proxyRows(g, quick)))
      }
    }
    if (this.proxyRows(g, quick).length) {
      GridRow({ columns: { xs: 1, sm: 2, md: 3, lg: 4, xl: 5, xxl: 6 }, gutter: 10 - this.proxySpacing * 3,
        breakpoints: { reference: BreakpointsReference.ComponentSize, value: this.proxySpacing === 0 ?
          ['252vp', '390vp', '554vp', '730vp', '910vp'] : this.proxySpacing === 1 ?
          ['215vp', '327vp', '476vp', '638vp', '812vp'] : ['194vp', '300vp', '424vp', '560vp', '720vp'] } }) {
        ForEach(this.proxyRows(g, quick).slice(0, this.limit), (name: string, i: number) => {
          GridCol() { this.proxyTile(g, name, JSON.stringify([quick, this.groupKey(g, i), name])) }
        }, (name: string, i: number) => JSON.stringify([this.shown().id, this.shown().info.revision, g.name, i, name]))
      }.width('100%')
      if (this.proxyRows(g, quick).length > this.limit) {
        this.action('显示更多 · 共 ' + this.proxyRows(g, quick).length + ' 项', () => { this.limit += 40 }, false)
      }
    } else if (!g.nodes.length) { this.note(() => '本组没有节点') }
    else { this.proxyEmpty(quick) }
  }

  @Builder
  private proxyStatus() {
    if (this.phase === 'active' && this.view.at) {
      Row({ space: 8 }) {
        Text('VPN 实时速率').fontSize(12).fontColor(muted)
        Text('↓ ' + bytes(this.view.down) + '/s').fontSize(12).fontWeight(FontWeight.Medium).fontColor(accent)
        Text('↑ ' + bytes(this.view.up) + '/s').fontSize(12).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.favorite'))
      }.width('100%').justifyContent(FlexAlign.SpaceBetween).padding({ left: 4, right: 4 })
    }
    Row({ space: 5 }) {
      Text((this.phase === 'active' ? '节点延迟' : '未连接 · 仅测延迟') + ' · ' + siteTitle(this.layout.url))
        .layoutWeight(1).fontSize(12).fontColor(muted).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.lastDelayAt > 0) { Text(stamp(this.lastDelayAt).split(' ').pop() + ' 测得').fontSize(12).fontColor(muted) }
    }.width('100%').padding({ left: 4, right: 4 })
  }

  @Builder
  private proxyGroupCard(g: Group) {
    Column({ space: 6 }) {
      this.proxyHeader(g, false)
      if (this.proxyExpanded(g)) { this.proxyGrid(g, false) }
    }.width('100%').backgroundColor(card).padding(6).borderRadius(20)
  }

  @Builder
  private policy() {
    if (!this.shown().id) {
      this.menu($r('app.media.ic_folder'), () => '先添加配置', () => '导入后可选择策略组和节点', () => this.open('添加配置'))
    } else if (this.mode() === 'direct') {
      this.note(() => '直连模式无需选节点。可在仪表盘切换模式。')
      this.action('返回仪表盘', () => this.go(0), false)
    } else if (this.lib.privacy) {
      this.note(() => '节点名称已隐藏。可在主题中关闭隐藏。')
    } else {
      Column({ space: 7 }) {
        if (this.proxySearch) { this.proxyField(false) }
        if (this.onlyStars || this.hideFailed) {
          Row({ space: 7 }) {
            Text(this.onlyStars && this.hideFailed ? '仅收藏 · 隐藏超时' :
              this.onlyStars ? '仅收藏' : '隐藏超时').fontSize(13).fontColor(muted).layoutWeight(1)
            Button('清除筛选').height(40).fontSize(13).fontColor(accent).backgroundColor(tint)
              .onClick(() => this.clearProxyFilters(false))
          }.width('100%')
        }
        if (this.proxyTabs) {
          this.proxyRail()
          ForEach([this.proxyCurrent()], (g: Group) => {
            Column({ space: 6 }) {
              this.proxyGrid(g, false)
            }.width('100%').padding(6).backgroundColor(card).borderRadius(20)
          }, (g: Group) => this.shown().id + this.groupKey(g, 0))
        } else {
          ForEach(this.proxyResults(), (g: Group) => {
            this.proxyGroupCard(g)
          }, (g: Group, i: number) => this.shown().id + this.groupKey(g, i))
          if (!this.proxyResults().length) { this.proxyEmpty(false) }
        }
        this.proxyStatus()
      }.width('100%').alignItems(HorizontalAlign.Start)
    }
  }

  @Builder
  private nodeList() {
    if (this.lib.privacy) { this.note(() => '节点名称已隐藏。可在主题中关闭隐藏。') }
    else if (this.mode() === 'direct') { this.note(() => '直连模式无需选节点。') }
    else {
      this.proxyField(false)
      this.proxyGroupCard(this.proxyCurrent())
      this.proxyStatus()
    }
  }

  @Builder
  private proxyQuick() {
    Column({ space: 8 }) {
      if (!this.shown().id || this.mode() === 'direct' || this.lib.privacy) {
        this.note(() => this.lib.privacy ? '隐私模式已隐藏节点' : this.mode() === 'direct' ?
          '直连模式下不使用策略组' : '请先添加配置')
      } else {
        // Rebind the header, scroll position and tap handlers together when the user browses a new group.
        ForEach([this.proxyCurrent(true)], (g: Group) => {
          Column({ space: 8 }) {
            Column() { this.proxyHeader(g, true) }
              .width('100%').padding(6).backgroundColor(card).borderRadius(20)
            if ((this.progress || this.feedback) && this.feedbackSource === 'delay') {
              Row({ space: 8 }) {
                Text(this.progress || this.feedback).fontSize(13).fontColor(accent).layoutWeight(1)
                if (this.progress && this.proxyProbe !== g.name) {
                  Button('取消检测').fontSize(13).height(36).fontColor(accent).backgroundColor(tint)
                    .onClick(() => this.cancelLatency())
                }
              }.width('100%').padding({ left: 6, right: 6 })
            }
            Scroll() {
              Column({ space: 7 }) {
                Column({ space: 6 }) {
                  this.proxyGrid(g, true)
                }.width('100%').padding(6).backgroundColor(card).borderRadius(20)
                this.proxyStatus()
              }.width('100%').alignItems(HorizontalAlign.Start)
            }.layoutWeight(1).width('100%').align(Alignment.Top).scrollBar(BarState.Auto)
          }.width('100%').layoutWeight(1)
        }, (g: Group) => this.shown().id + this.groupKey(g, 0))
        this.proxyField(true)
      }
    }.width('100%').height('100%').padding({ left: 12, right: 12, bottom: 12, top: 4 })
  }

  private selectDock(key: string, value: number): void {
    if (key === 'position') {
      if (this.layout.dockPosition === value) return
      this.layout.dockPosition = value
      this.updateDock()
    } else {
      if (this.layout.dockStrength === value) return
      this.layout.dockStrength = value
      this.updateMaterial()
    }
    this.persist()
  }

  @Builder
  private dockChoices(key: string, options: string[], selected: () => number) {
    Row() {
      ForEach(options, (label: string, i: number) => {
        Button(label).height(44).fontSize(14).maxFontScale(1.25).padding({ left: 3, right: 3 }).layoutWeight(1)
          .fontColor(selected() === i ? Color.White : ink)
          .backgroundColor(selected() === i ?
            $r('app.color.primary') : Color.Transparent)
          .accessibilitySelected(selected() === i)
          .onClick(() => this.selectDock(key, i))
      })
    }.width('100%').padding(4).backgroundColor(card).borderRadius(27)
  }

  @Builder
  private dockPreferences() {
    this.heading('鸿蒙系统沉浸光感强度')
    this.dockChoices('strength', ['关闭', '轻柔', '标准', '增强'], () => this.layout.dockStrength)
    this.note(() => !this.layout.dockStrength ? '底栏光感已关闭。' : this.glassAvailable ?
      '仅影响 FlClash 底栏，效果受系统设置影响。' : '当前系统未提供沉浸材质，使用本地光效。')
    this.heading('底栏位置')
    this.dockChoices('position', ['居中', '左手', '右手', '自动'], () => this.layout.dockPosition)
    Stack() {
      DockPreview({ ids: this.tabIds, selected: this.page, side: this.layout.dockPosition,
        strength: this.layout.dockStrength, viewport: this.previewWidth })
    }.width('100%').height(82).backgroundColor(card).borderRadius(22).clip(true)
      .onSizeChange((_old: SizeOptions, size: SizeOptions) => { this.previewWidth = Number(size.width) })
    this.note(() => this.layout.dockPosition === 3 ? '由系统识别操作手。未识别时可手动选择左手或右手。' :
      this.layout.dockPosition === 0 ? '单手操作时，可将底栏移向拇指一侧。' :
      this.layout.dockPosition === 1 ? '底栏靠左，入口顺序不变。' : '底栏靠右，入口顺序不变。')
  }

  @Builder
  private preferences() {
    if (this.panel === '外观与隐私') {
      this.dockPreferences()
      this.heading('隐私')
      Column() {
        this.switched('隐藏配置、节点与应用名单', () => this.lib.privacy, (v: boolean) => this.setPrivacy(v))
      }.width('100%').backgroundColor(card).borderRadius(22).enabled(!this.busy)
    }
    this.menu($r('app.media.ic_tune'), () => '连接通知', () => this.notices ? '已允许，连接时可从通知返回' : '未允许，轻触申请通知权限', () => {
      this.work(async () => {
        if (!this.notices) {
          try { await notificationManager.requestEnableNotification(this.getUIContext().getHostContext() as common.UIAbilityContext) } catch {}
        }
        this.notices = await notificationManager.isNotificationEnabled()
      })
    })
    this.menu($r('app.media.ic_flare'), () => ABOUT, () => 'V0.9.6.8', () => this.open(ABOUT))
  }

  @Builder
  private importPanel() {
    if (this.panel === '添加配置') {
      Column() {
        this.importOption($r('sys.symbol.qrcode'), '扫描二维码', () => this.work(() => this.profileScan()))
        this.importOption($r('sys.symbol.folder'), '选择文件', () => {
          this.title = ''; this.input = ''
          this.work(() => this.preview('文件'))
        })
        this.importOption($r('sys.symbol.link'), '输入链接', () => this.beginImport('订阅'))
        Divider().color($r('app.color.hair')).strokeWidth(0.7)
        this.importOption($r('sys.symbol.square_grid_2x2'), '输入 YAML', () => this.beginImport('文本'))
        Row({ space: 14 }) {
          Text('从剪贴板导入').fontSize(17).fontWeight(FontWeight.Medium).fontColor(ink).layoutWeight(1)
          PasteButton({ icon: PasteIconStyle.LINES, text: PasteDescription.PASTE, buttonType: ButtonType.Capsule })
            .height(44).enabled(!this.busy && this.ready)
            .onClick((_event: ClickEvent, result: PasteButtonOnClickResult) => {
              this.work(() => this.clipboardImport(result))
            })
        }.width('100%').constraintSize({ minHeight: 58 })
      }.width('100%').padding({ left: 18, right: 18, top: 4, bottom: 4 }).borderRadius(23).backgroundColor(card)
      this.note(() => '支持订阅、节点分享和 YAML。请核对来源，文件最大 2 MiB。')
      this.action('预览离线示例', () => this.work(() => this.preview('示例')), false)
    } else if (this.panel === '输入配置') {
      if (this.kind === '订阅') {
        Row() {
          Text('订阅地址或安装链接').fontSize(17).fontWeight(FontWeight.Medium).fontColor(ink).layoutWeight(1)
          Button('批量导入').height(44).fontSize(14).fontColor(accent).backgroundColor(card)
            .enabled(!this.busy).onClick(() => this.beginBatch(this.input))
        }.width('100%').padding({ left: 5 })
        this.profileInput('https://')
        this.note(() => '可粘贴订阅、安装或节点链接。地址只在本机加密保存。')
      } else if (this.kind === '节点分享') {
        this.heading('节点分享链接')
        TextArea({ placeholder: 'vmess://…\nvless://…\ntrojan://…', text: this.input }).height(238).padding(18).backgroundColor(card)
          .fontColor(ink).enabled(!this.busy).onChange((v: string) => { this.input = v; this.error = '' })
        this.note(() => '每行一个节点链接，预览后再保存。')
      } else {
        this.heading('YAML 内容')
        TextArea({ placeholder: 'proxies: …', text: this.input }).height(238).padding(18).backgroundColor(card)
          .fontColor(ink).enabled(!this.busy).onChange((v: string) => { this.input = v; this.error = '' })
      }
      this.action(this.busy ? '正在检查…' : '预览配置', () => this.work(() => this.previewInput()), true, () => !!this.input.trim())
    } else if (this.panel === '批量导入') {
      this.profileBatchPanel()
    } else if (this.panel === '配置排序') {
      ProfileSort({ lib: $lib, busy: this.busy, save: (keys: string[]) => this.work(() => this.saveProfileOrder(keys)),
        cancel: () => this.pop() })
    } else if (this.panel === '扩展') {
      this.profileOptions(this.detail())
    } else if (this.panel === '配置脚本') {
      RuleScript({ profile: this.detail(), vault: this.vault, privacy: this.lib.privacy,
        preview: (yaml: string, title: string, source: Profile) => this.previewCopy(yaml, title, source) })
    } else if (this.panel === '配置备份') {
      BackupCenter({ profile: this.detail(), vault: this.vault, privacy: this.lib.privacy,
        preview: (yaml: string, title: string, source: Profile) => this.previewCopy(yaml, title, source) })
    } else if (this.panel === '预览配置') {
      if (this.batch.running) { this.batchProgress() }
      if (this.lib.privacy && current(this.lib.profiles, this.pending.id)) {
        this.heading(this.nickname(this.pending))
      } else {
        this.nameEditor(this.pending)
      }
      this.profileStats(this.pending)
      if (this.pending.routing.rules.length || this.pending.routing.muted.length || this.pending.routing.fallback) {
        this.note(() => '保留本地分流设置 · 自定义 ' + this.pending.routing.rules.length + ' 条，停用原始规则 ' + this.pending.info.suppressed + ' 条。')
      }
      if (current(this.lib.profiles, this.pending.id)) {
        this.note(() => this.previewNotice)
        this.note(() => this.changes.summary, this.changes.lostPicks || this.changes.lostFavorites ? danger : accent)
        if (this.previewTarget === this.pending.id) {
          this.note(() => this.updateRisk.summary, this.updateRisk.high ? danger : accent)
          this.note(() => this.updateRisk.parameters)
          if (this.inspection) {
            this.note(() => this.inspection)
            if (this.moreNodes) {
              this.action('比较下一批', () => this.compareSubscription(), false)
            }
          } else {
            this.action('比较规则与节点', () => this.compareSubscription(), false)
          }
        }
        if (!this.lib.privacy && this.changes.names.length) {
          if (this.showChanges) {
            this.action('收起差异', () => { this.showChanges = false }, false)
            this.note(() => this.changes.names.join('\n'))
          } else {
            this.action('查看差异', () => { this.showChanges = true }, false)
          }
        }
      }
      if (this.pending.source === '示例') { this.note(() => '示例使用文档专用地址，只能离线体验。') }
      if (this.cleanedTransportTrust > 0) {
        this.note(() => '已清理 ' + this.cleanedTransportTrust + ' 处不安全设置。HTTPS 订阅、加密 DNS 和目标网站仍校验证书。', accent)
      }
      if (this.pending.info.nodeDnsCount) {
        this.note(() => '订阅 DNS 只解析指定节点。其他请求使用应用的 DNS 设置。')
      }
      if (this.pending.info.stripped) { this.note(() => '通用选项、系统 DNS、TUN 和 hosts 由客户端管理。') }
      this.action(current(this.lib.profiles, this.pending.id) ?
        (this.locked() && this.phase !== 'active' ? '另存为新配置' : '保存更新') :
        this.batch.running && this.batch.processed + 1 < this.batch.total ? '保存并预览下一份' : '保存配置', () => this.work(() => this.accept()))
      if (this.batch.running) {
        this.batchFooter()
      } else if (this.trail[this.trail.length - 1] === '输入配置') {
        this.action('返回修改', () => this.back(), false)
      }
    }
  }

  @Builder
  private importOption(icon: Resource, title: string, click: () => void) {
    Row({ space: 14 }) {
      glyph(icon, ink, 21)
      Text(title).fontSize(17).fontWeight(FontWeight.Medium).fontColor(ink).layoutWeight(1)
      glyph($r('sys.symbol.chevron_right'), muted, 14)
    }.width('100%').constraintSize({ minHeight: 58 }).enabled(!this.busy && this.ready)
      .onClick(click).accessibilityGroup(true).accessibilityText(title)
  }

  private beginImport(kind: string, address: string = ''): void {
    if (address) {
      const candidate = recognizeImport(address)
      if (candidate.batchText) {
        this.beginBatch(candidate.batchText)
        return
      }
    }
    this.kind = kind
    this.title = ''
    this.input = address
    this.open('输入配置')
  }

  private async profileScan(): Promise<void> {
    try {
      const address = await scanSubscription(this.getUIContext().getHostContext() as common.UIAbilityContext)
      if (address && this.mounted && this.panel === '添加配置') {
        // Keep QR imports on the same path as manual input, while opening the
        // appropriate editor for a subscription, node share link, or YAML.
        const candidate = recognizeImport(address, new ImportSource('qr', address))
        const kind = candidate.subscriptionUrl || candidate.subscriptionUrls.length ? '订阅' :
          candidate.nodeLinks.length ? '节点分享' : '文本'
        this.beginImport(kind, address)
      }
    } catch (e) {
      this.error = (e as Error).message === 'unrecognized' ? '二维码中没有可识别的订阅、安装链接、节点分享链接或 YAML。' : '无法打开扫码，请改用链接、剪贴板或文件导入。'
    }
  }

  private async clipboardImport(result: PasteButtonOnClickResult): Promise<void> {
    const denied = '系统未授权读取剪贴板。请再次点“粘贴”，或在自定义输入框中长按粘贴。'
    if (result !== PasteButtonOnClickResult.SUCCESS) { this.error = denied; return }
    const visit = this.visit
    let text = ''
    try {
      const data = await pasteboard.getSystemPasteboard().getData()
      if (!this.mounted || this.panel !== '添加配置' || this.visit !== visit) return
      if (data.getRecordCount() === 0) { this.error = '剪贴板为空，请先复制配置或链接。'; return }
      text = (data.getPrimaryText() || '').trim() || (data.getPrimaryUri() || '').trim()
    } catch (e) {
      if (!this.mounted || this.panel !== '添加配置' || this.visit !== visit) return
      const code = (e as BusinessError).code
      this.error = code === 201 ? denied : code === 27787277 ? '剪贴板正忙，请稍后重试。' :
        '读取剪贴板失败，请改用自定义文本或文件导入。'
      return
    }
    if (!text) { this.error = '剪贴板中没有文本或链接，请复制配置后重试。'; return }
    if (text.length > 2097152 || new util.TextEncoder().encodeInto(text).length > 2097152) throw new Error('size')
    const candidate = recognizeImport(text, new ImportSource('clipboard', text))
    if (candidate.warnings.includes('unrecognized')) {
      this.error = candidate.warnings.includes('unsafe-url') ? '订阅地址格式有误或不符合网络安全策略。' :
        candidate.warnings.includes('link-parse') ? '剪贴板中的安装链接或节点链接格式有误。' : '不支持剪贴板中的链接协议。'
      return
    }
    const kind = candidate.subscriptionUrl || candidate.subscriptionUrls.length ? '订阅' :
      candidate.nodeLinks.length ? '节点分享' : '文本'
    this.beginImport(kind, text)
  }

  @Builder
  private profileInput(placeholder: string) {
    TextInput({ placeholder: placeholder, text: this.input }).type(InputType.Password).height(56)
      .enableAutoFill(false).showPasswordIcon(false).enabled(!this.busy)
      .backgroundColor(card).fontColor(ink).maxLength(4096).onChange((v: string) => { this.input = v; this.error = '' })
      .onPaste((text: string, event: PasteEvent) => {
        if (this.panel === '批量导入' && !this.batch.running) {
          event.preventDefault?.()
          this.error = this.batch.add(text)
        } else if (this.panel === '输入配置' && /[\r\n]/.test(text.trim())) {
          const candidate = recognizeImport(text, new ImportSource('text', text))
          event.preventDefault?.()
          if (candidate.batchText) this.beginBatch(candidate.batchText)
          else {
            this.kind = candidate.configText ? '文本' : candidate.nodeLinks.length ? '节点分享' : '订阅'
            this.input = candidate.subscriptionUrl || text
            this.error = ''
          }
        } else if (text.length > 4096 || /[\r\n]/.test(text.trim())) {
          event.preventDefault?.()
          this.error = '请粘贴一条不超过 4096 个字符的链接。'
        }
      })
  }

  private async checkExisting(batch: ProfileBatch, except: string = ''): Promise<void> {
    // URLs live only in encrypted payloads. Check one payload at a time, once per batch.
    for (const p of this.lib.profiles) {
      if (p.source === '订阅' && p.id !== except) batch.markExisting((await this.vault.payload(p)).url)
    }
  }

  private async previewInput(replacing: boolean = false): Promise<void> {
    let url = this.input.trim()
    if (!replacing) {
      const candidate = recognizeImport(this.input, new ImportSource('text', this.input))
      if (candidate.batchText) {
        this.beginBatch(candidate.batchText)
        return
      }
      if (!candidate.subscriptionUrl) {
        if (candidate.nodeLinks.length) {
          const text = await core<string>({ op: 'share-links', text: candidate.nodeLinks.join('\n') })
          await this.preview('节点分享', false, text)
        } else if (candidate.configText) {
          await this.preview('文本', false, candidate.configText)
        } else {
          this.error = this.importProblem(candidate)
        }
        return
      }
      url = candidate.subscriptionUrl
    }
    const draft = new ProfileBatch()
    this.error = draft.add(url) || draft.problem()
    if (this.error) return
    await this.checkExisting(draft, replacing ? this.focusId : '')
    this.error = draft.problem()
    if (this.error) return
    if (!replacing) { await this.preview('订阅', false, url); return }
    const title = this.title
    const note = this.profileNote.trim()
    await this.preview('订阅', true, url)
    this.title = title
    this.pending.note = note
    this.input = ''
    if (this.trail[this.trail.length - 1] === '编辑订阅') { this.trail.pop(); this.offsets.pop() }
  }

  private importProblem(candidate: ImportCandidate): string {
    const warning = candidate.warnings.find((v: string) => v.startsWith('unsupported:'))
    if (warning?.includes('ftp')) return 'FTP 地址已识别，但当前系统网络组件不支持安全下载，请改用 HTTP(S) 地址。'
    if (candidate.warnings.includes('unsafe-url')) return '链接指向本机或内网地址，出于安全原因拒绝导入。'
    if (candidate.warnings.includes('link-parse')) return '安装链接或节点分享链接格式错误。'
    return '没有识别到有效配置，请检查链接、节点分享链接或 YAML 内容。'
  }

  @State private batch: ProfileBatch = new ProfileBatch()

  private batchActive(): boolean {
    return this.panel === '批量导入' || this.batch.running
  }

  private clearBatch(): void {
    if (this.batch.total || this.batch.running) this.batch = new ProfileBatch()
  }

  private beginBatch(text: string): void {
    this.clearBatch()
    this.input = ''
    this.open('批量导入')
    if (text.trim()) this.error = this.batch.add(text)
  }

  private cancelBatch(): void {
    if (!this.batch.total && !this.input) { this.pop(); return }
    AppDialog.warning(this.getUIContext(), {
      title: '结束批量导入？', message: this.batch.summary() + '。其余未保存的内容会丢弃。',
      primaryButton: { value: '继续导入', action: () => {} },
      secondaryButton: { value: '结束导入', action: () => {
        this.clearBatch()
        this.input = ''; this.title = ''; this.payload = new Payload(); this.pending = new Profile()
        if (this.panel === '预览配置') this.pop()
        this.pop()
      } }
    })
  }

  private async startBatch(): Promise<void> {
    if (this.input.trim()) {
      this.error = this.batch.add(this.input)
      if (this.error) return
      this.input = ''
    }
    if (!this.batch.total) return
    await this.checkExisting(this.batch)
    this.batch.running = true
    await this.previewBatch()
  }

  private async previewBatch(): Promise<void> {
    if (this.input.trim()) {
      this.error = this.batch.correct(this.input)
      if (this.error) return
      await this.checkExisting(this.batch)
      this.input = ''
    }
    this.error = this.batch.problem()
    if (this.error) return
    this.input = this.batch.current()
    try {
      await this.preview('订阅')
    } catch (e) {
      this.error = describe((e as Error).message || 'download')
    } finally { this.input = '' }
  }

  private async advanceBatch(saved: boolean): Promise<void> {
    this.batch.advance(saved)
    this.payload = new Payload()
    this.pending = new Profile()
    this.input = ''
    this.title = ''
    if (this.batch.processed === this.batch.total) {
      const summary = this.batch.summary()
      this.go(2)
      this.toast(summary)
      return
    }
    if (this.panel === '预览配置') this.pop()
    await this.previewBatch()
  }

  @Builder
  private batchProgress() {
    this.note(() => '第 ' + (this.batch.processed + 1) + ' / ' + this.batch.total + ' 份 · ' + this.batch.summary(), accent)
  }

  @Builder
  private batchFooter() {
    this.action('跳过这一份', () => this.work(() => this.advanceBatch(false)), false)
    this.action('结束导入', () => this.cancelBatch(), false)
  }

  @Builder
  private profileBatchPanel() {
    if (this.batch.running) {
      this.batchProgress()
      if (this.busy) { this.note(() => '正在校验订阅…') }
      else {
        this.profileInput('可替换本条地址，留空重试原链接')
        this.action('重试本条', () => this.work(() => this.previewBatch()))
        this.batchFooter()
      }
    } else {
      this.heading('批量配置链接')
      this.note(() => '一次可粘贴最多 50 条 HTTP(S) 订阅、安装链接或节点分享链接。自动去重，逐份预览并确认后保存。遇到错误可修改或跳过。')
      this.profileInput('粘贴多行链接，或输入单条地址')
      if (this.batch.total) {
        this.note(() => '共 ' + this.batch.total + ' 条 · 已合并重复 ' + this.batch.repeated + ' 条 · 格式有误 ' + this.batch.invalid + ' 条', accent)
      }
      this.action('开始逐条预览', () => this.work(() => this.startBatch()), true,
        () => !!this.batch.total || !!this.input.trim())
      if (this.input.trim()) {
        this.action('加入待导入列表', () => {
          this.error = this.batch.add(this.input)
          if (!this.error) this.input = ''
        }, false)
      }
      if (this.batch.total || this.input) {
        this.action('清空', () => { this.clearBatch(); this.input = ''; this.error = '' }, false)
      }
    }
  }

  @Builder
  private profileEditor() {
    if (this.lib.privacy || !this.detail().id) {
      this.note(() => '请先关闭隐私隐藏并重新打开配置。')
    } else {
      if (this.detail().source !== '订阅') { this.heading('配置名称') }
      this.nameEditor(this.detail())
      if (this.detail().source === '订阅') {
        this.heading('订阅链接')
        this.profileInput('已加密保存，留空保留原地址')
        this.note(() => '输入新地址后需校验并确认更新。原地址不会显示在此页面。')
      }
      this.heading('说明')
      TextArea({ text: this.profileNote, placeholder: '添加说明' }).height(94).fontColor(ink).backgroundColor(card)
        .maxLength(300).enabled(!this.busy).onChange((v: string) => { this.profileNote = v })
      this.action(this.input.trim() ? '校验并预览' : '保存', () => {
        if (this.input.trim()) this.work(() => this.previewInput(true))
        else this.editMetadata(false)
      }, true, () => this.detail().source === '订阅' || !!this.title.trim())
    }
  }

  @Builder
  private profileOptions(p: Profile) {
    this.heading(this.nickname(p))
    this.menu($r('app.media.ic_text'), () => '规则脚本', () => '手动运行，结果预览为独立副本', () => this.open('配置脚本'))
    this.heading('附加规则')
    if (p.id === this.shown().id) {
      this.menu($r('app.media.ic_rules'), () => '查看和编辑规则',
        () => '自定义 ' + p.routing.rules.length + ' 条 · 合并后 ' + p.info.effective + ' 条', () => {
          if (this.shown().id === p.id) this.rules()
        })
      this.menu($r('app.media.ic_add'), () => '添加附加规则', () => '在原始规则之前匹配', () => {
        if (this.shown().id === p.id) this.rules('添加规则')
      })
      this.menu($r('app.media.ic_apps'), () => '按应用分流', () => scopeLabel(p.routing.scope), () => {
        if (this.shown().id === p.id) this.rules('按应用分流', p.id)
      })
    } else {
      this.note(() => this.locked() ? '当前使用其他配置。请在详情中切换，或断开后再选用。' :
        '请先在详情中选用这份配置。')
      this.action('配置详情', () => this.open('配置详情'), false)
    }
  }

  @Builder
  private nameEditor(p: Profile) {
    if (p.source === '订阅') { this.heading('订阅名称') }
    TextInput({ text: this.title, placeholder: p.source === '订阅' ?
      (this.lib.privacy ? '自动命名' : p.autoName || '我的订阅') : '输入便于区分的配置名' })
      .height(54).maxLength(50).fontColor(ink).backgroundColor(card).enabled(!this.busy)
      .placeholderColor(p.source === '订阅' ? ink : muted).onChange((v: string) => { this.title = v })
    if (p.source === '订阅') {
      this.note(() => this.title.trim() ? '更新时保留自定义名称，清空即可恢复自动命名。' :
        '已自动命名，输入新名称即可替换。')
    }
  }

  @Builder
  private profileStats(p: Profile) {
    Column() {
      this.stat('来源', () => p.source)
      this.stat('节点与策略组', () => p.info.nodes.length + ' 个节点 · ' + p.info.groups.length + ' 个组')
      if (p.info.groups.length) {
        this.stat('组类型', () => Array.from(new Set<string>(p.info.groups.map((g: Group) => this.nodes.algorithm(g.kind)))).join(' · '))
      }
      this.stat('规则', () => p.info.rules === p.info.effective ? p.info.effective + ' 条' :
        p.info.rules + ' 条原始规则 · ' + p.info.effective + ' 条生效规则')
      this.stat('按应用分流', () => scopeLabel(p.routing.scope))
      if (this.panel === '配置详情') {
        this.note(() => '同一网络里的设备可能不经过 VPN。' +
          (this.lib.ipv6 ? '' : '部分网站也可能通过 IPv6 直接联网。') +
          '断网后可能自动重连，请回到应用确认。')
      }
      if (p.info.nodeDnsCount) {
        this.stat('节点专用 DNS', () => p.info.nodeDnsCount + ' 个域名 · HTTPS')
      }
      if (p.info.warnings) { this.stat('解析警告', () => p.info.warnings + ' 条') }
      if (this.panel === '预览配置') {
        this.stat('预览版本', () => p.info.revision.slice(0, 8))
        if (current(this.lib.profiles, p.id)) {
          this.stat('已保存', () => current(this.lib.profiles, p.id)?.info.revision.slice(0, 8) || '—')
        }
      } else if (this.panel === '运行时配置' || (this.panel === '待生效配置' && p === this.shown())) {
        this.stat('生效版本', () => p.info.revision.slice(0, 8))
      } else {
        this.stat('保存版本', () => p.info.revision.slice(0, 8))
        this.note(() => '版本号用来核对配置是否已生效，无需填写。')
        this.stat('连接状态', () => versionStatus(this.phase === 'failed' && (this.session.command.id !== p.id ||
          this.session.command.revision !== p.info.revision) ? 'idle' : this.phase, p.id, p.info.revision, this.receipt.id,
          this.receipt.revision, this.pendingSettings()))
        if (this.phase === 'failed' && this.receipt.id === p.id && this.receipt.revision === p.info.revision && this.receipt.stage) {
          this.stat('失败阶段', () => this.receipt.stage)
        }
      }
      if (p.source === '订阅' && !this.lib.privacy) {
        if (p.updated) { this.stat('更新时间', () => stamp(p.updated)) }
        this.stat('流量', () => p.usage || '未提供用量')
      }
    }.width('100%').padding(16).borderRadius(24).backgroundColor(card)
    if (p.info.nodeSkipCount) {
      FeedbackCard({ kind: 'warning', title: nodeTrustTitle(p.info.nodeSkipCount, p.info.nodes.length),
        message: '配置关闭了节点证书校验，连接时可能遇到冒充的服务器。', actionLabel: '查看原因',
        onAction: () => AppDialog.notice(this.getUIContext(), {
          title: '为什么跳过校验？', message: nodeTrustHelp, confirm: { value: '知道了', action: () => {} }
        }) })
    }
    if (!this.lib.privacy && p.info.nodes.length) { this.note(() => p.info.nodes.slice(0, 5).join('  ·  ') + (p.info.nodes.length > 5 ? '  …' : '')) }
  }

  private editMetadata(pin: boolean, p: Profile = this.detail()): void {
    this.work(async () => {
      const data = editLibrary(this.lib, p.id)
      const item = current(data.profiles, p.id, p.info.revision)
      if (!item) throw new Error('revision')
      if (pin) item.pinned = !item.pinned
      else {
        if (item.source === '订阅') setSubscriptionName(item, this.title)
        else item.name = this.title.trim()
        item.note = this.profileNote.trim()
      }
      data.profiles.sort((a: Profile, b: Profile) => Number(!!b.pinned) - Number(!!a.pinned))
      await this.commit(data)
      if (!pin) this.pop()
    })
  }

  private deleteMarked(): void {
    if (!this.marked.length) return
    AppDialog.warning(this.getUIContext(), {
      title: '删除所选配置？', message: '将从本机删除选中的 ' + this.marked.length + ' 份配置及其历史和订阅地址。' +
        (this.locked() ? '连接使用的配置会保留。' : '已保存的备份会保留。'),
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '删除', action: () => {
        this.work(async () => {
          const data = editLibrary(this.lib)
          const keep = (p: Profile): boolean => !this.marked.includes(p.id) || (this.locked() && this.session.command.id === p.id)
          data.profiles = data.profiles.filter(keep)
          data.previous = data.previous.filter(keep)
          if (!current(data.profiles, data.selected)) data.selected = data.profiles[0]?.id || ''
          await this.commit(data, '批量删除配置')
          this.focusId = ''
          await this.vault.prune(data)
          this.multi = false
          this.marked = []
          this.resetGroup()
        })
      } }
    })
  }

  @Builder
  private profilePanel(p: Profile) {
    this.heading(this.nickname(p))
    if (p.note && !this.lib.privacy) { this.note(() => p.note) }
    if (this.lib.selected !== p.id) {
      this.action(this.locked() ? '设为下次使用' : '选用这份配置', () => { this.work(() => this.select(p)) })
    } else { this.note(() => this.receipt.id === p.id && this.phase === 'active' && !this.pendingSettings().length ? '当前生效配置' : '下次连接使用', accent) }
    if (this.phase === 'active' && p.source !== '示例') {
      if (p.id === this.receipt.id) {
        this.action('查看运行版本', () => this.open('运行时配置'), false)
      }
      this.action(p.id === this.receipt.id ? this.pendingSettings().length ? '重连应用更改' : '重新连接' : '立即切换并重连', () => this.askRestart(p), false)
    }
    if (this.phase === 'active' && this.receipt.id === p.id && this.pendingSettings().length) {
      this.action('查看待生效更改', () => this.open('待生效配置'), false)
    }
    Row({ space: 8 }) {
      if (this.draft().id === p.id && !this.lib.privacy) {
        Button('分流规则').layoutWeight(1).fontColor(accent).backgroundColor(tint).constraintSize({ minHeight: 44 })
          .enabled(!this.busy).onClick(() => { if (this.draft().id === p.id) this.rules() })
      }
      Button('加密备份').layoutWeight(1).fontColor(accent).backgroundColor(tint).constraintSize({ minHeight: 44 })
        .enabled(!this.busy).onClick(() => this.open('配置备份'))
    }.width('100%')
    this.profileStats(p)
    this.heading('管理配置')
    if (p.source === '集合快照' && !this.lib.privacy) {
      this.action('刷新外部集合', () => this.open('代理集合与链式代理'), false)
    }
    if (p.source === '订阅') {
      this.action('预览订阅更新', () => this.profileOperation(p.id, '同步'), false)
      this.menu($r('app.media.ic_clock'), () => '前台自动更新', () => this.scheduleText(p), () => this.open('前台自动更新'))
    }
    if (!this.lib.privacy) {
      this.action(p.source === '订阅' ? '编辑订阅' : '编辑名称和备注', () => this.profileOperation(p.id, '编辑'), false)
    }
    this.action(p.pinned ? '取消置顶' : '置顶', () => this.editMetadata(true, p), false)
    if (!this.locked() && current(this.lib.previous, p.id)) {
      this.action('对比上一版', () => this.compareHistory(p), false)
      this.action('恢复上一版配置', () => this.restore(p), false)
    }
    if (!this.locked() || this.session.command.id !== p.id) {
      Button('删除配置').height(50).width('100%').fontColor(danger).backgroundColor($r('app.color.danger_bg'))
        .enabled(!this.busy).onClick(() => this.remove(p))
    }
  }

  @Builder
  private diagnostics() {
    Column() {
      this.stat('VPN 会话', () => this.sessionLabel())
      this.stat('虚拟网卡', () => this.phase === 'active' ? (this.receipt.ipv6 ? '已请求双栈' : '已启动 · IPv4') : '未确认')
      this.stat('生效配置', () => this.phase === 'active' ? this.nickname(this.shown()) + ' · ' + this.receipt.revision.slice(0, 8) : '未确认')
      this.stat('内核序号', () => this.phase === 'active' ? this.receipt.state.seq.toString() : '—')
      this.stat('最近环节', () => this.receipt.epoch === this.session.command.epoch && this.receipt.stage ?
        this.receipt.stage : this.reason === 'denied' || this.reason === 'dialog' ? '系统授权' : '—')
      this.stat('连接耗时', () => this.phase === 'active' && this.receipt.elapsed ? this.receipt.elapsed + ' ms' : '—')
      this.stat('最后回执', () => this.receipt.at && this.receipt.epoch === this.session.command.epoch ? stamp(this.receipt.at) : '—')
      this.stat('DNS', () => this.phase === 'active' ?
        (this.receipt.dnsServers?.length ? '自定义 · 解析检查通过' : '跟随物理网络') :
        (this.lib.dnsServers?.length ? '自定义 · 下次连接验证' : '跟随物理网络'))
      this.stat('节点检测', () => this.phase === 'active' ? this.result(this.mode() === 'direct' ? 'DIRECT' : this.group().name) || this.result(this.leaf()) || '未检测' : '未检测')
    }.width('100%').padding(16).borderRadius(24).backgroundColor(card)
    if (this.reason) { this.note(() => this.issueReason(), danger) }
    if (this.phase === 'unknown') {
      this.note(() => '先确认系统 VPN 状态。清理未确认前，新的连接会保持禁用。')
      if (this.session.command.action === 'stop') {
        this.action('重新核对', () => { this.refresh(true) }, false)
      } else {
        this.action('停止并核对', () => this.power(), false)
      }
    }
    if (this.phase === 'active') {
      if (this.shown().routing.scope.mode === 'only') {
        this.note(() => '仅接管指定应用时，FlClash 自身的请求无法代表它们。请在所选应用内验证。')
      } else {
        this.note(() => '通过指定地址族请求 www.cloudflare.com。站点会看到出口 IP，本机仅显示地区和地址族。确认是否使用代理，请在连接详情核对策略链。')
        if (this.lastExit) { this.note(() => this.redact(this.lastExit), accent) }
        this.action(this.checkingExit ? '正在检测' : '检测 IPv4 出口', () => { this.checkExit() }, false, () => !this.checkingExit && !this.lib.privacy)
        if (this.receipt.ipv6) {
          this.action('检测 IPv6 出口', () => { this.checkExit(true) }, false, () => !this.checkingExit && !this.lib.privacy)
        }
      }
    }
    this.note(() => (this.dualStack() ? '已申请双栈，请核对两种出口与策略链，IPv6 可能直连。' : '仅配置 IPv4，IPv6 可能直连。') +
      '局域网可能直连。节点测速不代表其他应用的实际出口。')
    if (!this.locked() && this.shown().source !== '示例' && this.shown().info.nodes.includes(this.leaf()) && !this.lib.privacy) {
      this.heading('节点直连对照')
      this.note(() => '通过当前网络连接 www.cloudflare.com 和所选节点的 TCP 端口。不发送订阅和认证内容。本次仅检测公网 IPv4 地址，域名须解析到公网。')
      this.note(() => this.leaf())
      if (this.pathResult) {
        this.note(() => this.pathResult, accent)
        if (this.pathResult.includes('公网对照  ·  TCP 已连接') && this.pathResult.includes('所选节点  ·  TCP 超时')) {
          this.note(() => '系统 DNS 解析出的地址未连通。节点可能使用订阅专用 DNS，请在代理页点闪电核对实际连接。')
        }
      }
      if (/^(anytls|trojan|vmess|vless|ss|socks5|http|snell|ssr|naive)( |$)/.test(this.shown().info.protocols?.[this.leaf()] || '')) {
        this.action('检查直连可达性', () => this.baseline(), false)
        this.note(() => '此项使用系统 DNS 测 TCP 端口。节点测速和 VPN 连接会使用匹配的节点专用 DNS。')
      } else {
        this.note(() => '该协议不支持 TCP 直连预检。请连接后使用网站测试。')
      }
    }
    if (this.shown().id && this.shown().source !== '示例') {
      NodeCheck({ profile: this.shown(), vault: this.vault, privacy: this.lib.privacy, locked: this.locked(),
        choose: () => this.go(1) })
    }
    this.heading('离线自检')
    this.note(() => this.check, accent)
    this.note(() => '核对配置清洗、分流规则顺序、模式和节点切换、模拟网卡启停和拒绝后的配置保留。此检查不证明系统 VPN 已授权或网络可用。')
    this.action('运行自检', () => this.selfTest(), true, () => !this.locked())
    if (this.locked()) { this.action('停止连接', () => this.power(), false) }
  }

  @Builder
  private panelContent() {
    if (this.panel === '前台自动更新') {
      this.heading('前台自动更新')
      this.note(() => this.scheduleText(this.detail()), accent)
      this.note(() => '到期后在前台访问订阅地址。连接中、查看详情、锁屏或隐藏名称时暂停。手动修改订阅后需重新开启。')
      this.note(() => '失败会保留原版并稍后重试。发现风险或已选节点失效时，需手动检查。')
      ForEach([6, 12, 24], (hours: number) => {
        this.action('每 ' + hours + ' 小时', () => this.setIntervalHours(this.detail(), hours), false)
      })
      this.action('关闭自动更新', () => this.setIntervalHours(this.detail(), 0), false)
    } else if (this.panel === '配置详情') {
      this.profilePanel(this.detail())
    }
    else if (this.panel === '切换配置') {
      this.note(() => this.locked() ? '选中其他配置后，可选择下次使用或立即重连。' : '点选后返回仪表盘，由你决定何时连接。')
      ForEach(this.lib.profiles, (p: Profile) => {
        this.menu(p.id === this.lib.selected ? $r('app.media.ic_check') : $r('app.media.ic_folder'), () => this.nickname(p, false),
          () => p.source + '  ·  ' + p.info.nodes.length + ' 个节点  ·  ' + stamp(p.updated) + (p.id === this.receipt.id && this.phase === 'active' ? '  ·  生效中' : ''),
          () => {
            if (this.phase === 'active' && p.id !== this.receipt.id) { this.focusId = p.id; this.open('配置详情') }
            else this.work(() => this.select(p))
          })
      }, (p: Profile) => JSON.stringify([p.id, p.info.revision, p.name, p.updated, this.lib.selected === p.id]))
      this.action('添加配置', () => this.open('添加配置'), false)
    } else if (this.panel === '连接诊断') { this.diagnostics() }
    else if (this.panel === '操作记录') {
      if (!this.lib.history.length) {
        FeedbackCard({ kind: 'empty', title: '还没有操作记录', message: '配置更新和恢复后会留下记录。' })
      }
      ForEach(this.lib.history, (line: string) => {
        Text(line).fontSize(15).fontColor(ink).width('100%').padding(18).backgroundColor(card).borderRadius(18)
      })
      if (this.lib.history.length) {
        this.action('清空记录', () => {
          AppDialog.confirmRemoval(this.getUIContext(), '清空操作记录？', '这台设备上的操作记录将被删除。', '清空', () => {
            this.work(async () => { const data = editLibrary(this.lib); data.history = []; await this.commit(data) })
          })
        }, false)
      }
    } else if (this.panel === ABOUT) {
      Row({ space: 14 }) {
        Image($r('app.media.flclash')).width(66).height(66).borderRadius(21).accessibilityLevel('no')
        Column({ space: 4 }) {
          Text('FlClash').fontSize(23).fontWeight(FontWeight.Bold).fontColor(ink)
          Text('V0.9.6.8 · HarmonyOS 7').fontSize(14).fontColor(muted)
        }.alignItems(HorizontalAlign.Start)
      }.padding(18).backgroundColor(card).borderRadius(24).width('100%')
      this.note(() => '由 se-planet 基于 FlClash 独立移植。使用 Concord 内核，按 GPL v3 提供，不提供担保。')
      this.menu($r('app.media.ic_policy'), () => '免责声明', () => '使用风险、隐私与责任', () => this.open('免责声明'))
      this.menu($r('app.media.ic_text'), () => '开源许可与致谢', () => '软件许可、组件和图标来源', () => this.open('开源许可'))
    } else if (this.panel === '开源许可') {
      ForEach(noticeDocuments(this.kernel >= 2), (doc: NoticeDocument) => {
        this.menu($r('app.media.ic_text'), () => doc.title, () => '', () => {
          const visit = this.visit
          this.work(async () => {
            let text = ''
            try {
              const bytes = await this.getUIContext().getHostContext()!.resourceManager.getRawFileContent(doc.file)
              text = util.TextDecoder.create().decodeToString(bytes)
            } catch {}
            if (!this.mounted || !this.visible || this.visit !== visit || this.panel !== '开源许可') return
            if (!text.trim()) { this.toast('暂时无法打开这份说明，请重试。'); return }
            this.legal = noticePages(text)
            this.legalTitle = doc.title
            this.legalPage = 0
            this.open('许可正文')
          })
        })
      }, (doc: NoticeDocument) => doc.file)
    } else if (this.panel === '许可正文') {
      if (this.legal.length > 1) { this.legalNav() }
      Text(this.legal[this.legalPage] || '').fontSize(14).fontColor(ink).copyOption(CopyOptions.InApp)
      if (this.legal.length > 1) { this.legalNav() }
    }
    else { this.additional() }
  }

  private turnNotice(step: number): void {
    this.legalPage = Math.min(this.legal.length - 1, Math.max(0, this.legalPage + step))
    this.scrollPanel.scrollTo({ xOffset: 0, yOffset: 0 })
  }

  @Builder
  private legalNav() {
    Row({ space: 6 }) {
      Button('上一页').fontSize(14).height(44).backgroundColor(tint).fontColor(accent)
        .enabled(this.legalPage > 0).onClick(() => this.turnNotice(-1))
      Text((this.legalPage + 1) + ' / ' + this.legal.length).fontSize(14).fontColor(muted)
        .layoutWeight(1).textAlign(TextAlign.Center)
      Button('下一页').fontSize(14).height(44).backgroundColor(tint).fontColor(accent)
        .enabled(this.legalPage + 1 < this.legal.length).onClick(() => this.turnNotice(1))
    }.width('100%')
  }

  private stopDetails(): void {
    if (!this.collecting && !this.flowEpoch) return
    this.collecting = false
    this.captureEpoch = ''
    this.captureOp = ''
    this.channelUnavailable = !DETAIL_TESTED
    this.flow = new Flow()
    this.flowEpoch = ''
    this.listing = new Listing()
    this.observe.stopDetails()
  }

  private collect(v: boolean): void {
    if (!v) { this.stopDetails(); return }
    if (!DETAIL_TESTED || !this.screenLease.allowed() || this.collecting || !this.visible || this.lib.privacy || (this.panel !== '连接管理' && this.panel !== '流量统计') ||
      this.phase !== 'active' || !accepting(this.view, this.receipt.epoch, this.receipt.op, Date.now())) {
      this.toast('请先核对连接状态')
      return
    }
    this.captureEpoch = this.receipt.epoch
    this.captureOp = this.receipt.op
    this.collecting = true
    this.channelUnavailable = false
    this.refresh()
  }

  private openFlow(f: Flow): void {
    if (f.limited || !this.collecting || !this.view.details || this.lib.privacy) return
    this.flow = copy(f)
    this.flowEpoch = this.view.epoch
    this.open('连接详情')
  }

  private fromFlow(ip: boolean): void {
    if (this.flowEpoch !== this.receipt.epoch || this.phase !== 'active') { this.toast('原会话已结束'); return }
    this.seedKind = ip ? 'IP-CIDR' : 'DOMAIN'
    this.seed = ip ? this.flow.ip + (this.flow.ip.includes(':') ? '/128' : '/32') : this.flow.host
    this.rules('添加规则')
  }

  @Builder
  private flowDetails() {
    if (this.lib.privacy || !this.collecting || !this.view.details || this.flowEpoch !== this.receipt.epoch || this.phase !== 'active') {
      this.note(() => '记录已隐藏或原会话已结束。')
    } else {
      FlowDetails({ flow: this.flow, canClose: !this.flow.end && this.view.flows.some((v: Flow) => v.id === this.flow.id),
        addRule: (ip: boolean) => this.fromFlow(ip), disconnect: () => this.confirmClose(this.flow.id) })
    }
  }

  private siteEdit(i: number): void {
    if (this.lib.privacy) { this.toast('请先关闭名称隐藏'); return }
    if (this.progress) { this.toast('请先结束当前检测'); return }
    if (i < 0 && this.layout.websites.length >= siteLimit) { this.toast('最多添加 ' + siteLimit + ' 个网站'); return }
    if (i >= this.layout.websites.length) return
    this.editSite = i
    this.newSite = i < 0 ? 'https://' : this.layout.websites[i]
    this.open('编辑网站')
  }

  private saveSite(remove: boolean): void {
    try {
      const list = this.layout.websites.slice()
      const old = list[this.editSite]
      if (this.lib.privacy || this.progress || ((remove || this.editSite >= 0) && !old)) return
      if (remove) list.splice(this.editSite, 1)
      else {
        const url = probeUrl(this.newSite)
        const key = siteKey(url)
        if (list.some((v: string, i: number) => i !== this.editSite && siteKey(v) === key)) {
          this.toast('该网址已存在')
          return
        }
        if (this.editSite < 0) {
          if (list.length >= siteLimit) { this.toast('最多添加 ' + siteLimit + ' 个网站'); return }
          list.push(url)
        } else list[this.editSite] = url
      }
      this.clearTests()
      if (old && siteKey(old) === siteKey(this.layout.url)) this.layout.url = remove ? defaultProbeUrl : list[this.editSite]
      this.layout.websites = list
      this.persist()
      this.pop()
    } catch (e) { this.error = describe((e as Error).message) }
  }

  private missingSites(): string[] {
    const current = this.layout.websites.map((url: string) => siteKey(url))
    return sites.filter((url: string) => !current.includes(siteKey(url)))
  }

  private restoreSites(): void {
    const missing = this.missingSites()
    if (!missing.length || this.progress || this.lib.privacy) return
    if (this.layout.websites.length + missing.length > siteLimit) {
      this.toast('网站数量上限为 ' + siteLimit + '，请先移除不再使用的网址')
      return
    }
    AppDialog.show(this.getUIContext(), {
      title: '补回内置网站？',
      message: '保留现有网址和测速设置，追加以下网站。\n' + missing.map((url: string) => siteTitle(url)).join('、'),
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '补回', action: () => {
        if (this.progress || this.lib.privacy) return
        this.layout.websites = this.layout.websites.concat(missing)
        this.persist()
      } }
    })
  }

  private testLabel(key: string): string {
    const item = (this.serviceTab ? this.serviceResults : this.websiteResults).find((p: ProbeItem) => p.name === key)
    if (item) return probeLabel(item, this.serviceTab)
    const status = this.progress ? this.observe.pending(this.serviceTab ? 'service' : 'site', key) : ''
    return status || '未检测'
  }

  @Builder
  private tests() {
    Row({ space: 4 }) {
      ForEach(['网站测速', '服务检测'], (label: string, i: number) => {
        Button(label).layoutWeight(1).fontSize(15).height(45).fontColor(this.serviceTab === (i === 1) ? Color.White : muted)
          .backgroundColor(this.serviceTab === (i === 1) ? $r('app.color.primary') : Color.Transparent)
          .onClick(() => { this.serviceTab = i === 1 })
      })
    }.padding(4).width('100%').backgroundColor(card).borderRadius(27)
    if (this.lib.privacy) { this.note(() => '已隐藏检测目标，请先在工具的主题设置中关闭名称隐藏。') }
    else {
      this.note(() => this.phase === 'active' ? '本次检测使用 ' + (this.mode() === 'direct' ? 'DIRECT' : this.group().name) +
        '，仅在点击后发起请求。' : '请连接 VPN 后再检测。')
      if (this.serviceTab) {
        this.note(() => '按平台判断服务可用性。超时或检测失败时，无法判断地区限制。')
      } else {
        this.note(() => '显示 HTTPS HEAD 请求的响应耗时。重定向或拒绝访问也可能返回耗时，登录和播放请另行验证。')
        Row({ space: 8 }) {
          Text('网站 · ' + this.layout.websites.length + ' / ' + siteLimit).fontSize(15).fontColor(muted).layoutWeight(1)
          Button('添加网站').height(44).fontSize(14).fontColor(accent).backgroundColor(tint)
            .enabled(!this.progress && this.layout.websites.length < siteLimit).onClick(() => this.siteEdit(-1))
        }.width('100%')
      }
      GridRow({ columns: this.split ? 2 : 1, gutter: 12 }) {
        ForEach(this.serviceTab ? services : this.layout.websites, (key: string, i: number) => {
          GridCol() {
            Row({ space: 8 }) {
              Column({ space: 5 }) {
                Text(this.serviceTab ? serviceTitles[i] : siteTitle(key)).fontSize(16).fontColor(ink).fontWeight(FontWeight.Medium)
                  .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                if (!this.serviceTab && sites.some((url: string) => siteKey(url) === siteKey(key))) {
                  Text(key.slice(8).replace(/\/$/, '')).fontSize(13).fontColor(muted)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                Text(this.testLabel(key)).fontSize(14).fontColor(accent)
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              if (!this.serviceTab) {
                Button('编辑').height(44).fontSize(14).fontColor(accent).backgroundColor(Color.Transparent)
                  .onClick(() => this.siteEdit(i)).enabled(!this.progress)
                  .accessibilityText('编辑' + siteTitle(key))
              }
              Button(this.serviceTab ? '检测' : '测速').height(44).fontSize(14).fontColor(accent).backgroundColor(tint)
                .onClick(() => this.request(this.serviceTab ? 'service' : 'site', [key])).enabled(!this.progress && this.phase === 'active')
                .accessibilityText(this.serviceTab ? '检测' + serviceTitles[i] : '测速' + siteTitle(key))
            }.width('100%').padding(15).backgroundColor(card).borderRadius(21)
          }
        }, (key: string, i: number) => i + ':' + key)
      }.width('100%')
      if (!this.serviceTab && this.missingSites().length) {
        this.action('补回内置网站 · ' + this.missingSites().length + ' 项', () => this.restoreSites(), false, () => !this.progress)
      }
    }
  }

  @Builder
  private pill(label: string, picked: () => boolean, onTap: () => void) {
    Button(label).fontSize(14).fontColor(picked() ? Color.White : ink).height(44).padding({ left: 7, right: 7 })
      .backgroundColor(picked() ? $r('app.color.primary') : Color.Transparent).layoutWeight(1).onClick(onTap)
  }

  @Builder
  private switched(name: string, on: () => boolean, change: (v: boolean) => void) {
    Row({ space: 10 }) {
      Text(name).fontSize(16).fontColor(ink).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: on() }).selectedColor($r('app.color.primary')).accessibilityText(name)
        .onChange((v: boolean) => { if (v !== on()) change(v) })
    }.padding({ left: 16, right: 14 }).width('100%').constraintSize({ minHeight: 56 })
  }

  @Builder
  private customize() {
    Column() {
      this.switched('轻量模式', () => this.layout.lite, (v: boolean) => { this.layout.lite = v; this.persist() })
    }.backgroundColor(card).borderRadius(21)
    this.note(() => '状态卡始终保留。轻量模式仅显示已启用的网络速度、出站、配置和策略组。')
    Column() {
      ForEach(modules, (name: string) => {
        this.switched(name, () => !this.layout.hidden.includes(name), (v: boolean) => {
          this.layout.hidden = v ? this.layout.hidden.filter((n: string) => n !== name) : this.layout.hidden.concat([name])
          this.persist()
        })
      })
    }.width('100%').backgroundColor(card).borderRadius(22)
    this.action('还原默认布局', () => { this.layout.hidden = modules.slice(4); this.layout.lite = false; this.persist() }, false)
    this.action('显示全部模块', () => { this.layout.hidden = []; this.layout.lite = false; this.persist() }, false)
  }

  private backupLayout(): void {
    this.work(async () => {
      await this.vault.save('layoutBackup', this.layout)
      await this.vault.save('layoutSaved', true)
      this.savedLayout = true
      this.toast('已在本机加密保存')
    })
  }

  private recoverLayout(): void {
    AppDialog.warning(this.getUIContext(), {
      title: '恢复备份的布局？', message: '将替换首页、外观、测速和列表设置。订阅会保留。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '恢复', action: () => {
        this.work(async () => {
          this.clearTests()
          this.layout = upgradeLayout(await this.vault.read<Layout>('layoutBackup', new Layout()),
            this.layout.dockStrength, this.layout.dockPosition)
          this.readViewPreferences()
          this.persist()
          this.appearance()
          this.toast('布局已恢复')
        })
      } }
    })
  }

  private probeChoices(): string[] {
    const choices: string[] = []
    const seen = new Set<string>()
    for (const url of [this.layout.url, defaultProbeUrl].concat(this.layout.websites)) {
      const key = siteKey(url)
      if (!seen.has(key)) choices.push(url)
      seen.add(key)
    }
    return choices
  }

  @Builder
  private settingPanel() {
    if (this.panel === '状态卡设置') {
      Column() {
        this.switched('显示出口检测入口', () => this.layout.showExit !== false,
          (v: boolean) => { this.layout.showExit = v; this.persist() })
      }.backgroundColor(card).borderRadius(20)
      this.note(() => '只在手动检测时请求 Cloudflare。结果仅显示地区和地址族，不保存完整 IP。')
      this.heading('启动按钮样式')
      Row() {
        this.pill('播放键', () => !!this.layout.playButton, () => { this.layout.playButton = true; this.persist() })
        this.pill('电源键', () => !this.layout.playButton, () => { this.layout.playButton = false; this.persist() })
      }.width('100%').padding(4).backgroundColor(card).borderRadius(27)
      this.note(() => '连接后，点绿色按钮可断开 VPN。')
      this.menu($r('app.media.ic_apps'), () => '应用访问控制', () => this.selected().id ?
        this.nickname(this.selected()) + ' · ' + scopeLabel(this.selected().routing.scope) : '请先添加配置', () => this.destination('按应用分流'))
    } else if (isToolCategory(this.panel)) {
      if (this.panel === '网络') {
        Column() {
          this.stat('本次接管', () => this.phase === 'active' ? this.nickname(this.shown()) + ' · ' + scopeLabel(this.shown().routing.scope) : '未连接')
          this.stat('下次连接', () => this.selected().id ? this.nickname(this.selected()) + ' · ' + scopeLabel(this.selected().routing.scope) : '未选择配置')
        }.width('100%').padding(16).backgroundColor(card).borderRadius(20)
      }
      ToolCategory({ page: this.panel, split: this.split, query: $settingsQuery, open: (key: string) => this.destination(key) })
    } else if (this.panel === '流量统计') {
      if (this.usageReady) {
        TrafficStats({ vault: this.vault, privacy: this.lib.privacy, sample: new TrafficSummary(this.view), history: this.usageDays,
          available: this.phase === 'active' && this.view.at > 0 && !this.lib.privacy && !this.channelUnavailable,
          collecting: this.collecting, collect: (enabled: boolean) => this.collect(enabled),
          rows: this.collecting && !this.lib.privacy && this.view.details ? this.view.flows.concat(this.view.history) : [] })
      } else {
        this.note(() => '未能读取历史用量，已暂停记账以保护原数据。请重新启动后重试。', danger)
      }
    } else if (this.panel === '首页布局') { this.customize() }
    else if (this.panel === '外观与隐私') {
      this.heading('显示模式')
      Row() {
        ForEach(['跟随系统', '深色', '浅色'], (name: string, i: number) => {
          this.pill(name, () => this.layout.theme === i - 1, () => this.prefer('theme', i - 1))
        })
      }.width('100%').padding(4).backgroundColor(card).borderRadius(27)
      this.preferences()
    } else if (this.panel === '启动页面') {
      ForEach(titles, (title: string, i: number) => {
        this.menu(this.layout.start === i ? $r('app.media.ic_check') : icons[i], () => title,
          () => this.layout.start === i ? '下次启动时打开' : '', () => this.prefer('start', i))
      })
    } else if (this.panel === '测速设置') {
      this.switched('离线测速使用加密 DNS', () => this.probeDoh, (v: boolean) => {
        if (this.progress) { this.toast('请等待检测结束'); return }
        this.probeDoh = v
        this.clearTests()
      })
      this.note(() => '仅在本次运行的离线测速中，向 Cloudflare（1.1.1.1）解析节点或专用 DNS 的域名。保留订阅的专用解析规则。')
      this.heading('延迟测试超时')
      Row() {
        ForEach(Layout.nodeTimeouts, (ms: number) => {
          this.pill((ms / 1000) + ' 秒', () => this.layout.nodeTimeoutMs === ms, () => {
            if (this.layout.nodeTimeoutMs === ms) return
            if (this.progress) { this.toast('请等待检测结束'); return }
            this.layout.nodeTimeoutMs = ms
            this.measurementNet = -1
            this.lastDelayAt = 0
            this.delays = []
            this.feedback = ''
            this.observe.clearNodeDelays()
            this.persist()
          })
        })
      }.width('100%').padding(4).backgroundColor(card).borderRadius(27)
      this.note(() => '只影响节点测速。')
      this.heading('节点测速地址')
      this.action('管理网站', () => { this.serviceTab = false; this.open('网络测试') }, false)
      if (this.layout.url !== defaultProbeUrl) {
        this.action('还原默认测速地址', () => {
          if (this.progress) { this.toast('请等待检测结束'); return }
          this.layout.url = defaultProbeUrl
          this.clearTests()
          this.persist()
        }, false)
      }
      ForEach(this.probeChoices(), (url: string) => {
        this.menu(this.layout.url === url ? $r('app.media.ic_check') : $r('app.media.ic_link'),
          () => this.redact(siteTitle(url)), () => (this.layout.url === url ? '正在使用 · ' : '') + this.redact(url), () => {
            if (this.progress) { this.toast('请等待检测结束'); return }
            this.layout.url = url
            this.clearTests()
            this.persist()
          })
      })
    } else if (this.panel === '异常记录中心') {
      this.heading('当前保护状态')
      this.note(() => kernelLabel(this.kernel), accent)
      if (this.protection) { FeedbackCard({ kind: 'warning', message: this.protection }) }
      if (this.kernel >= 2) {
        this.note(() => '候选版启动中断，或 10 分钟内两次独立故障，确认断开后会回退到稳定版，并保护 30 分钟。网络变化和正常断开不计入。')
        if (this.kernel === 2) {
          if (this.held) {
            this.note(() => '候选版已手动停用。解除停用不会提前结束保护期。')
            this.action('解除手动停用', () => this.healthAction('resume'), false, () => !this.busy && !this.locked())
          } else {
            this.action('手动停用候选版', () => this.healthAction('hold'), false, () => !this.busy && !this.locked())
          }
        }
      }
      this.action('刷新保护状态', () => this.healthAction('read'), false)
      this.heading('最近记录')
      this.note(() => '仅在本机加密保留最近 30 条内核故障与保护操作，不记录地址、节点名或配置正文。')
      if (!this.incidents.length) {
        FeedbackCard({ kind: 'empty', title: '暂无异常记录', message: '内核故障、自动回退和保护期变动会记录在这里。' })
      }
      ForEach(this.incidents, (row: KernelEvent) => {
        this.note(() => stamp(row.at) + ' · ' + eventTitle(row))
      }, (row: KernelEvent, i: number) => row.code + row.at + '-' + i)
      if (this.incidents.length) { this.action('清空记录', () => this.healthAction('clear'), false) }
    } else if (this.panel === '内核版本') {
      this.heading('当前内核')
      this.note(() => kernelLabel(this.kernel), accent)
      if (this.protection) { FeedbackCard({ kind: 'warning', message: this.protection }) }
      if (this.kernelHint && !this.protection) { this.note(() => this.kernelHint) }
      if (this.kernel >= 2) {
        this.note(() => '断开 VPN 后才能切换。候选版供兼容性测试。启动中断后，确认断开时会回退。')
        if (this.kernel === 2) {
          if (this.held) { this.note(() => '候选版已手动停用，请在异常记录中心管理。') }
          this.action('切换到候选版', () => this.askKernel(), true, () => !this.locked() && !this.busy && !this.cooling && !this.held)
        } else {
          this.action('回退到稳定版', () => this.askKernel(), true, () => !this.locked() && !this.busy)
        }
        this.action('异常记录中心', () => this.open('异常记录中心'), false)
        this.action('查看配置恢复中心', () => this.open('配置恢复中心'), false)
      } else {
        this.note(() => '此安装包只包含一个内核。版本切换需要双内核调试包。')
      }
      this.action('连接诊断', () => this.open('连接诊断'), false)
    } else if (this.panel === '布局备份与恢复') {
      this.note(() => '仅在这台设备上保存一份加密布局副本。包括仪表盘模块、主题、列表与测速设置，不包含订阅地址和节点凭据。')
      this.action(this.savedLayout ? '更新本机备份' : '备份当前布局', () => this.backupLayout())
      if (this.savedLayout) { this.action('恢复上次布局', () => this.recoverLayout(), false) }
      this.action('管理订阅版本', () => this.go(2), false)
    } else if (this.panel === '使用帮助') {
      this.heading('从订阅开始')
      this.note(() => '导入链接或 YAML，检查节点与规则后保存。订阅会自动命名，手动填写的名称在更新时保留。点仪表盘电源，按系统提示允许 VPN。示例只用于离线体验。')
      this.action('管理订阅', () => this.go(2), false)
      this.heading('为什么请求走了这个节点？')
      this.note(() => '规则入口决定你正在查看哪个组。只有规则管理中的“其他流量”会改变未匹配时使用的出口。应用范围决定哪些请求进入隧道。')
      this.action('查看连接', () => this.open('连接管理'), false)
      this.action('检查分流规则', () => this.rules(), false)
      this.heading('已连接，仍打不开网站')
      this.note(() => 'VPN 启动后，可在这里检查节点和出口。')
      this.action('连接诊断', () => this.open('连接诊断'), false)
      this.action('网络测试', () => this.open('网络测试'), false)
      this.action(ABOUT, () => this.open(ABOUT), false)
    } else if (this.panel === '诊断预览') {
      this.note(() => '仅展示脱敏状态，不包含访问记录、设备标识和订阅内容。')
      Column() {
        this.stat('版本', () => 'FlClash V0.9.6.8 · HarmonyOS 7')
        this.stat('会话', () => this.sessionLabel())
        this.stat('内核故障', () => this.phase === 'active' ? this.receipt.state.faults.toString() : '未确认')
        this.stat('接管范围', () => (this.dualStack() ? '双栈 · ' : 'IPv4 · ') + scopeLabel(this.shown().routing.scope))
        this.stat('诊断', () => this.reason ? this.issueReason() : this.check)
      }.width('100%').padding(16).backgroundColor(card).borderRadius(21)
      this.action('连接诊断', () => this.open('连接诊断'), false)
    } else if (this.panel === 'DNS 与 IPv6') {
      NetworkSettings({ ipv6: this.lib.ipv6 ?? false, servers: this.lib.dnsServers ?? [], busy: this.busy,
        save: (ipv6: boolean, servers: string[]) => {
          this.work(async () => {
            const data = editLibrary(this.lib)
            data.ipv6 = ipv6
            data.dnsServers = servers.slice()
            await this.commit(data, '更新 DNS 与 IPv6')
            this.toast(this.pendingSettings().length ? '已保存，下次连接生效' : '已保存')
          })
        } })
      if (this.pendingSettings().length) {
        this.action('查看待生效更改', () => this.open('待生效配置'), false)
      }
    } else if (this.panel === '代理集合与链式代理') {
      ProviderCenter({ profile: this.trail[this.trail.length - 1] === '配置详情' ? this.detail() : this.draft(),
        loadSaved: this.trail[this.trail.length - 1] === '配置详情', vault: this.vault, privacy: this.lib.privacy,
        preview: (yaml: string, title: string, source: Profile, template?: string) => {
          if (!template) { this.previewCopy(yaml, title, source); return }
          if (source.id) this.focusId = source.id
          this.work(() => this.preview('集合快照', !!source.id, yaml, template))
        } })
    } else if (this.panel === '提取单份配置') {
      this.note(() => this.extractSource.title + ' · ' + stamp(this.extractSource.at) +
        '。点击条目后确认提取，已保存的配置及网络偏好不变。')
      ForEach(this.extractItems.slice(0, this.extractCount), (item: ExtractRow) => {
        this.action(item.text, () => this.askExtract(item), false)
      }, (item: ExtractRow) => this.extractSource.token + item.index)
      if (this.extractCount < this.extractItems.length) {
        this.action('显示更多配置', () => { this.extractCount += 12 }, false)
      }
    } else if (this.panel === '配置恢复中心') {
      if (this.copyStatus) { this.note(() => this.copyStatus) }
      this.action('备份配置库', () => this.libraryAction('manual', true))
      this.action('导入与导出', () => this.open('加密备份与 WebDAV'), false)
      this.action('刷新副本', () => this.refreshCopies(), false)
      ForEach(this.copies, (row: RecoveryRow) => {
        this.heading(row.title)
        this.note(() => (row.at ? stamp(row.at) + ' · ' : '') + row.text)
        if (row.token) {
          this.action('恢复整库', () => this.libraryAction(row.slot, false, row.token), false)
          this.action('提取配置', () => this.listCopy(row), false)
        }
      }, (row: RecoveryRow) => row.slot + row.token + row.text)
      this.heading('单份配置历史')
      if (!this.lib.previous.length) {
        FeedbackCard({ kind: 'empty', title: '暂无上一版配置', message: '更新配置后，可以在这里查看差异或恢复上一版。' })
      }
      ForEach(this.lib.profiles, (p: Profile) => {
        if (current(this.lib.previous, p.id)) {
          this.action('对比上一版 · ' + this.nickname(p), () => this.compareHistory(p), false)
          this.action('恢复上一版 · ' + this.nickname(p), () => this.restore(p), false)
        }
      }, (p: Profile) => p.id + p.updated + String(this.lib.privacy))
    } else if (this.panel === '加密备份与 WebDAV') {
      this.heading('跨设备加密整库')
      LibraryTransfer({ privacy: this.lib.privacy, exportData: () => this.exportCatalog(),
        preview: (text: string, active: () => boolean) => this.previewCatalog(text, active) })
      this.heading('本机整库备份')
      this.note(() => '本机备份包含配置、历史版本和网络设置。布局、用量、更新计划和连接状态不随库恢复。')
      this.action('管理本机备份', () => this.open('配置恢复中心'), false)
      this.heading('单配置文件与 WebDAV')
      BackupCenter({ profile: this.shown(), vault: this.vault, privacy: this.lib.privacy,
        preview: (yaml: string, title: string, source: Profile) => this.previewCopy(yaml, title, source) })
    } else if (this.panel === '规则脚本') {
      RuleScript({ profile: this.shown(), vault: this.vault, privacy: this.lib.privacy,
        preview: (yaml: string, title: string, source: Profile) => this.previewCopy(yaml, title, source) })
    } else if (this.panel === '语言、字号与热键') {
      Column({ space: 12 }) {
        Text('简体中文').fontColor(ink).fontSize(22).fontWeight(FontWeight.Bold)
        Text('规则 · 全局 · 直连').fontColor(ink).fontSize(17)
        Text('FlClash   128 KB/s   32 ms').fontColor(muted).fontSize(14)
      }.width('100%').alignItems(HorizontalAlign.Start).padding(20).backgroundColor(card).borderRadius(22)
      this.note(() => '以上是标题、正文和读数的显示示例。请在系统设置中调整文字大小。')
      this.note(() => notes[this.panel])
    } else if (notes[this.panel]) {
      this.note(() => notes[this.panel])
      if (this.panel === '连接通知与卡片') { this.preferences() }
      else if (this.panel === 'VPN 与虚拟网卡') { this.diagnostics() }
      else if (this.panel === 'GeoData 与规则集') {
        GeoResource({ locked: this.locked() || this.busy, allowed: () => this.mounted && this.visible &&
          this.panel === 'GeoData 与规则集' && this.ready && !this.locked() && !this.busy && this.screenLease.allowed() })
        this.action('导入外部集合', () => this.open('代理集合与链式代理'))
        this.action('查看规则', () => this.rules(), false)
      }
    } else { this.importPanel() }
  }

  @Builder
  private additional() {
    if (this.panel === '连接管理') {
      Connections({ view: this.view, split: this.split, layout: this.layout, privacy: this.lib.privacy, listing: $listing,
        collecting: this.collecting, available: this.phase === 'active' && this.view.at > 0,
        unavailable: this.channelUnavailable, collect: (v: boolean) => this.collect(v),
        selectFlow: (v: Flow) => this.openFlow(v), disconnect: (name: string) => this.confirmClose(name) })
    } else if (this.panel === '连接详情') { this.flowDetails() }
    else if (this.panel === '显示设置') {
      Column() {
        this.switched('紧凑表格', () => this.layout.table, (v: boolean) => { this.layout.table = v; this.persist() })
        ForEach(['策略链', '传输', '规则'], (name: string) => {
          this.switched(name, () => this.layout.columns.includes(name), (v: boolean) => {
            this.layout.columns = v ? this.layout.columns.concat([name]) : this.layout.columns.filter((col: string) => col !== name)
            this.persist()
          })
        })
      }.width('100%').backgroundColor(card).borderRadius(21)
    } else if (this.panel === '运行日志') {
      Logs({ revision: this.logRevision, rows: this.logRows, dropped: this.observe.dropped, privacy: this.lib.privacy })
      this.action('诊断预览', () => this.open('诊断预览'), false)
    } else if (this.panel === '网络测试') { this.tests() }
    else if (this.panel === '编辑网站') {
      TextInput({ text: this.newSite, placeholder: 'https://example.org/' }).height(54).fontColor(ink)
        .backgroundColor(card).maxLength(512).onChange((s: string) => { this.newSite = s })
      this.note(() => '请输入公开的 HTTPS 网页，不要粘贴订阅地址。')
      this.action('保存网站', () => this.saveSite(false))
      if (this.editSite >= 0) {
        this.action('删除网站', () => {
          AppDialog.confirmRemoval(this.getUIContext(), '删除网站？', '此网站将从网络测试列表中移除。', '删除', () => this.saveSite(true))
        }, false)
      }
    } else if (this.panel === '选择节点') { this.nodeList() }
    else if (this.panel === '规则入口') {
      this.note(() => '在这里可查看规则指向的组。未匹配流量仍走 ' + this.redact(ruleExit(this.shown()) || '原配置策略') + '。')
      if (!this.lib.privacy) {
        TextInput({ text: this.groupQuery, placeholder: '筛选策略组' }).fontColor(ink).height(48).backgroundColor(card)
          .onChange((s: string) => { this.groupQuery = s })
        ForEach(this.groups(), (g: Group, i: number) => {
          if (g.name.toLowerCase().includes(this.groupQuery.trim().toLowerCase())) {
            this.menu(this.groupIndexNow() === i ? $r('app.media.ic_check') : $r('app.media.ic_policy'), () => g.name,
              () => groupRules(this.shown(), g.name) + ' 条规则 · ' + this.chosen(g), () => {
                this.resetGroup(i)
                this.pop()
              })
          }
        }, (g: Group, i: number) => this.groupKey(g, i))
      }
    } else if (this.panel === '运行时配置') {
      if (this.phase !== 'active') { this.note(() => '连接后可查看内核确认的配置。') }
      else {
        this.heading(this.nickname(this.shown()))
        this.profileStats(this.shown())
        this.note(() => 'Concord · 序号 ' + this.receipt.state.seq + ' · ' + this.mode())
        if (this.pendingSettings().length) { this.action('查看待生效版本', () => this.open('待生效配置'), false) }
      }
    } else if (this.panel === '待生效配置') {
      if (this.pendingSettings().length) {
        this.note(() => '待生效 · ' + this.pendingSettings().join('、'), accent)
        this.heading('当前生效')
        this.note(() => networkLabel(this.receipt.ipv6, this.receipt.dnsServers ?? []))
        this.profileStats(this.shown())
        this.heading('下次应用')
        this.note(() => networkLabel(this.lib.ipv6, this.lib.dnsServers ?? []))
        this.profileStats(this.draft())
        this.action('立即重连', () => { if (this.pendingSettings().length) this.askRestart(this.draft()) })
        this.action('下次连接再用', () => this.pop(), false)
      } else {
        this.note(() => '当前没有可确认的待生效更改。')
      }
    } else if (this.panel === '编辑订阅') {
      this.profileEditor()
    } else { this.settingPanel() }
  }

  @Builder
  private circle(icon: Resource, label: string, tap: () => void) {
    Stack() { glyph(icon, ink, 21) }.width(48).height(48).borderRadius(24).backgroundColor(card)
      .onClick(tap).accessibilityText(label).enabled(this.ready && !this.busy)
  }

  @Builder
  private headerAction(icon: Resource, title: string, tap: () => void) {
    Row({ space: 5 }) {
      glyph(icon, ink, 17)
      Text(title).fontColor(ink).fontWeight(FontWeight.Medium).fontSize(this.compact ? 13 : 14).maxLines(1)
    }.height(44).borderRadius(22).backgroundColor(card).padding({ left: 14, right: 14 }).onClick(tap)
      .enabled(this.ready && !this.busy).accessibilityGroup(true).accessibilityText(title)
  }

  private pageTitle(): string {
    if (this.panel === '许可正文') return this.legalTitle
    if (this.panel === '输入配置') return this.kind === '订阅' ? '输入链接' : this.kind === '节点分享' ? '输入节点链接' : '输入 YAML'
    const names: Record<string, string> = {
      '首页布局': '仪表盘卡片', '连接管理': '请求', '连接详情': '请求详情', '外观与隐私': '主题',
      '编辑订阅': '编辑配置', '运行日志': '日志', '网络测试': '测试'
    }
    return names[this.panel] || this.panel
  }

  @Builder
  private header(index: number) {
    Row({ space: this.narrow ? 10 : 12 }) {
      if (index < 0) {
        Stack() { this.symbol($r('app.media.ic_back'), ink) }.width(48).height(48).borderRadius(24).backgroundColor(card)
          .onClick(() => this.back()).accessibilityText('返回')
      }
      Text(index < 0 ? this.pageTitle() : index === 0 && this.editingHome ? '编辑仪表盘' : titles[index])
        .fontSize(this.narrow ? 22 : index < 0 ? 22 : 25).maxFontScale(1.4).fontColor(ink).fontWeight(FontWeight.Bold).layoutWeight(1)
        .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (index === 0) {
        if (this.editingHome) {
          this.circle($r('sys.symbol.plus'), '添加卡片', () => this.open('首页布局'))
          this.circle($r('sys.symbol.checkmark'), '完成', () => { this.editingHome = false })
        } else {
          this.circle($r('sys.symbol.pencil_line'), '编辑仪表盘', () => { this.editingHome = true })
        }
      } else if (index === 2) {
        this.profileHeader()
      } else if (index === 1) {
        this.proxyActions()
      } else if (index < 0 && this.panel === '选择节点') {
        this.batchButton()
      } else if (index < 0 && this.panel === '连接管理') {
        this.circle($r('sys.symbol.slider_horizontal_2'), '显示设置', () => this.open('显示设置'))
      } else if (index < 0 && this.panel === '运行日志') {
        this.circle($r('sys.symbol.trash'), '清空日志', () => {
          AppDialog.confirmRemoval(this.getUIContext(), '清空运行日志？', '仅清空当前保存的日志，后续日志仍会正常显示。', '清空', () => {
            this.observe.events = []; this.observe.dropped = 0; this.logRevision++; this.syncView()
          })
        })
      } else if (index < 0 && this.panel === '网络测试') {
        Button(this.testAction(this.serviceTab ? 'service' : 'site') === 'cancel' ? '取消检测' : '测试全部')
          .fontSize(14).height(46).fontColor(accent).backgroundColor(tint)
          .enabled(!!this.testAction(this.serviceTab ? 'service' : 'site'))
          .onClick(() => this.toggleTests(this.serviceTab ? 'service' : 'site'))
      }
    }.width('100%').constraintSize({ minHeight: 48 })
  }

  private feedbackVisible(index: number): boolean {
    if (this.panel === '连接管理') return this.feedbackSource === 'disconnect'
    if (this.panel === '网络测试') return this.feedbackSource === (this.serviceTab ? 'service' : 'site')
    if (this.panel === '选择节点' || index === 1) return this.feedbackSource === 'delay'
    if (index === 0) return !this.feedbackSource || !!this.progress
    return false
  }

  @Builder
  private feedbackArea(index: number) {
    if (this.error) {
      FeedbackCard({ kind: 'error', message: this.error })
    }
    if (this.busy && !this.progress) {
      FeedbackCard({ kind: 'progress', message: '正在处理…', reduceMotion: this.reduceMotion })
    }
    if ((this.progress || this.feedback) && this.feedbackVisible(index)) {
      if (this.progress) {
        FeedbackCard({ kind: 'progress', message: this.progress, reduceMotion: this.reduceMotion })
      } else if ((this.feedback.includes('超时') || this.feedback.includes('失败')) && this.panel !== '连接管理' &&
        this.panel !== '连接诊断') {
        FeedbackCard({ kind: 'warning', message: this.feedback, actionLabel: '连接诊断',
          onAction: () => this.open('连接诊断') })
      } else {
        FeedbackCard({ message: this.feedback })
      }
    }
  }

  @Builder
  private dockItem(title: string, index: number) {
    DockItem({ index: index, title: title, selected: this.highlightedTab === index, reduceMotion: this.reduceMotion })
  }

  private floatingStyle(): FloatingTabBarStyle {
    return {
      barBottomMargin: dockMargin(this.shortWindow),
      maskColor: Color.Transparent,
      adaptToHandedness: this.layout.dockPosition === 3, systemMaterial: this.glassAvailable ? this.material : undefined
    }
  }

  @Builder
  private screen(index: number) {
    Column({ space: 8 }) {
      if (!this.lowHeight) {
        this.header(index)
        this.feedbackArea(index)
      }
      Scroll(index < 0 ? this.scrollPanel : index === 0 ? this.homeScroll : undefined) {
        Column({ space: 12 }) {
          if (this.lowHeight) {
            this.header(index)
            this.feedbackArea(index)
          }
          if (index === -1) { this.panelContent() }
          else if (index === 0) { this.home() }
          else if (index === 1) { this.policy() }
          else if (index === 2) { this.profiles() }
          else { SettingsList({ split: this.split, lowHeight: this.lowHeight, query: $settingsQuery, open: (key: string) => this.destination(key) }) }
        }.width('100%').alignItems(HorizontalAlign.Start)
          .padding({ bottom: index < 0 ? 36 : 10 })
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off).clip(true)
        .fadingEdge(index >= 0, { fadingEdgeLength: LengthMetrics.vp(this.lowHeight ? 12 : 18) })
    }.width('100%').height('100%').constraintSize({ maxWidth: this.split && (index >= 0 || this.panel === '选择节点' ||
      this.panel === '连接管理' || this.panel === '网络测试') ? 1240 : 710 })
      .padding({ left: this.narrow ? 11 : this.split ? (this.compact ? 14 : 20) : index === -1 ? 18 : 14,
        right: this.narrow ? 11 : this.split ? (this.compact ? 14 : 20) : index === -1 ? 18 : 14, top: this.shortWindow ? 3 : 6,
        bottom: index >= 0 ? dockClearance(this.shortWindow) : 0 })
      .backgroundColor(Color.Transparent)
  }

  private quit(): void {
    const host = this.getUIContext().getHostContext() as common.UIAbilityContext
    host.terminateSelf().catch(() => this.toast('请返回桌面退出'))
  }

  @Builder
  private sheetTop(proxy: boolean) {
    Stack() {
      Text(proxy ? '代理' : '配置').fontColor(ink).fontSize(18).fontWeight(FontWeight.Bold)
      Row() {
        this.circle($r('sys.symbol.xmark'), '关闭', () => { this.profileSheet = false; this.proxySheet = false })
      }.width('100%')
    }.padding({ left: 12, right: 12 }).width('100%')
  }

  @Builder
  private quickNodes() {
    Column() {
      this.sheetTop(true)
      Column() { this.proxyQuick() }.width('100%').layoutWeight(1)
    }.width('100%').height('100%')
  }

  @Builder
  private summaryCell(title: string, value: () => string, tap: () => void) {
    Column({ space: 4 }) {
      Text(value()).fontSize(20).fontWeight(FontWeight.Bold).fontColor(ink).maxLines(1)
      Text(title).fontSize(13).fontColor(muted)
    }.alignItems(HorizontalAlign.Start).layoutWeight(1).padding(13).borderRadius(18).backgroundColor(card)
      .onClick(tap).accessibilityGroup(true)
  }

  @Builder
  private quickProfile() {
    Column({ space: 10 }) {
      this.sheetTop(false)
      Scroll() {
        Column({ space: 10 }) {
          Text(this.nickname(this.shown())).fontColor(ink).fontSize(20).fontWeight(FontWeight.Bold)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          this.note(() => (this.phase === 'active' ? '使用中' : '已选择') + ' · ' + this.shown().source +
            ' · ' + stamp(this.shown().updated) + ' 更新')
          if (!this.lib.privacy && this.shown().usage) { this.note(() => this.shown().usage) }
          if (this.pendingSettings().length) { this.note(() => this.pendingSettings().join('、') + '将在重连后生效。', accent) }
          if (this.phase === 'active' && this.lib.selected !== this.receipt.id) {
            this.note(() => '下次连接使用 ' + this.nickname(this.selected()), accent)
          }
          Row({ space: 8 }) {
            this.summaryCell('策略组', () => this.shown().info.groups.length.toString(), () => this.destination('快捷代理'))
            this.summaryCell('代理', () => this.shown().info.nodes.length.toString(),
              () => this.mode() === 'direct' ? this.toast('直连模式不使用代理') : this.go(1))
          }.width('100%')
          Row({ space: 8 }) {
            this.summaryCell('规则', () => this.shown().info.effective.toString(), () => this.rules())
            this.summaryCell('资源', () => '查看', () => this.open('资源'))
          }.width('100%')
          if (this.phase === 'active') {
            this.action('运行时配置', () => this.open('运行时配置'), false)
          }
          if (this.shown().source === '订阅') {
            this.action('更新订阅', () => { this.profileSheet = false; this.destination('单独更新') }, false)
          }
          this.action('管理配置', () => this.go(2))
        }.width('100%').padding({ left: 16, right: 16, bottom: 20 })
      }.layoutWeight(1).width('100%').align(Alignment.Top)
    }.width('100%').height('100%')
  }

  @Builder
  private body() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (!this.panel && this.layout.dockStrength > 0) {
        Stack() { dockLight(this.layout.dockStrength) }
          .width(this.dock.width).height(dockHeight + dockMargin(this.shortWindow) * 2)
          .translate({ x: this.dock.x }).hitTestBehavior(HitTestMode.None)
      }
      Tabs({ barPosition: BarPosition.End, controller: this.tabs, barModifier: this.dockStyle,
        index: Math.max(0, this.tabIds.indexOf(this.page)) }) {
        ForEach(this.tabIds, (id: number) => {
          TabContent() { this.screen(id) }
            .tabBar(this.dockItem(titles[id], id))
        }, (id: number) => id.toString())
      }.onChange((i: number) => {
        const page = this.tabIds[i]
        if (page === undefined) return
        if (this.page !== page) {
          if (this.latencyJob) this.cancelLatency()
          if (this.ready) this.error = ''
        }
        if (page !== 0) this.editingHome = false
        this.page = page
        this.highlightedTab = page
      })
        .onAnimationStart((_from: number, to: number) => { this.highlightedTab = this.tabIds[to] ?? this.page })
        .onAnimationEnd((index: number) => { this.highlightedTab = this.tabIds[index] ?? this.page })
        .scrollable(true).barOverlap(true).vertical(false)
        .animationDuration(this.reduceMotion ? 0 : 230)
        .barWidth(this.dock.width).barHeight(dockHeight, true)
        .barBackgroundColor(this.layout.dockStrength > 0 ? Color.Transparent : card)
        .barFloatingStyle(this.floatingStyle()).visibility(this.panel ? Visibility.Hidden : Visibility.Visible)
      if (this.panel === '规则' || this.trail.includes('规则')) {
        RuleCenter({ profile: this.ruleProfile(), standaloneScope: !!this.scopeOwner, liveScope: this.phase === 'active' ? scopeLabel(this.shown().routing.scope) : '', section: $ruleSection, privacy: this.lib.privacy,
          mode: this.mode(), active: this.phase === 'active', locked: this.locked() && this.phase !== 'active', vault: this.vault,
          narrow: this.narrow, shortWindow: this.shortWindow,
          picks: this.phase === 'active' && !this.changed() ? this.receipt.state.picks : this.draft().picks,
          draft: this.pendingSettings().length > 0, seed: this.seed, seedKind: this.seedKind,
          group: this.group().name, inspect: () => this.destination('规则入口'),
          dirty: (changed: boolean) => { this.appDraft = changed }, exitSection: () => this.exitSection(),
          save: (p: Profile, r: Routing) => this.saveRouting(p, r),
          addProfile: () => this.open('添加配置'), close: () => this.back() })
          .visibility(this.panel === '规则' ? Visibility.Visible : Visibility.Hidden)
      }
      if (this.panel && this.panel !== '规则') { this.screen(-1) }
      Column() {}.width(0).height(0)
        .bindSheet($$this.proxySheet, this.quickNodes(), {
          height: '63%', detents: ['63%', SheetSize.LARGE], showClose: false, dragBar: true, backgroundColor: surface,
          onDisappear: () => { this.proxyQuickQuery = '' }
        })
      Column() {}.width(0).height(0)
        .bindSheet($$this.profileSheet, this.quickProfile(), {
          height: '58%', detents: ['58%', SheetSize.LARGE], showClose: false, dragBar: true, backgroundColor: surface,
          onDisappear: () => {
            if (!this.openProxyAfterSummary) return
            this.openProxyAfterSummary = false
            if (!this.panel && this.mounted && this.visible && this.page === 0) this.proxySheet = true
          }
        })
    }.width('100%').height('100%')
  }

  // The summary is read-only and follows the same privacy switch as the main
  // view. No duplicate navigation stack, connection or observation timer.
  @Builder
  private foldSummary() {
    Column({ space: 10 }) {
      Image($r('app.media.flclash')).width(46).height(46).borderRadius(14).accessibilityLevel('no')
      Text(this.sessionLabel()).fontColor(ink).fontWeight(FontWeight.Bold).fontSize(25).maxFontScale(1.3)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.shown().id ? (this.phase === 'active' ? '当前配置 · ' : '预选配置 · ') +
        this.nickname(this.shown()) : '尚未选择配置')
        .fontColor(muted).fontSize(14).maxFontScale(1.3).maxLines(2)
        .textAlign(TextAlign.Center).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.shown().id) {
        Text((labels[modes.indexOf(this.mode())] || '默认') + '模式 · ' + this.shown().info.nodes.length + ' 个节点')
          .fontColor(accent).fontSize(14).maxFontScale(1.2).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }.justifyContent(FlexAlign.Center).padding({ left: 18, right: 18 }).clip(true)
      .width(this.panes.summary.width + 'px').height(this.panes.summary.height + 'px')
      .position({ x: this.panes.summary.left + 'px', y: this.panes.summary.top + 'px' })
      .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  private foldRoute() {
    Column({ space: 10 }) {
      Stack() { glyph($r('sys.symbol.link'), accent, 25) }
        .width(46).height(46).borderRadius(16).backgroundColor(tint)
      Text(this.phase === 'active' ? '当前节点' : '预选节点').fontSize(14).fontColor(muted)
      Text(this.shown().id ? this.redact(this.leaf()) : '还没选节点')
        .fontWeight(FontWeight.Bold).fontColor(ink).fontSize(21).textAlign(TextAlign.Center)
        .maxFontScale(1.3).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.shown().id && this.mode() === 'rule') {
        Text('策略组 · ' + this.redact(this.group().name)).fontColor(accent).fontSize(14)
          .maxFontScale(1.2).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }.justifyContent(FlexAlign.Center).padding({ left: 18, right: 18 }).clip(true)
      .width(this.panes.route.width + 'px').height(this.panes.route.height + 'px')
      .position({ x: this.panes.route.left + 'px', y: this.panes.route.top + 'px' })
      .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  private firstDisclaimer() {
    Text('免责声明').fontSize(18).fontWeight(FontWeight.Bold).fontColor(ink)
    ForEach(toolGroups('免责声明'), (part: ToolSection) => {
      Text(part.heading).fontWeight(FontWeight.Bold).fontColor(ink).width('100%')
      Text(part.hint).fontColor(ink).width('100%')
    }, (part: ToolSection) => part.heading)
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // Expand the backdrop before Navigation clips its own safe content.
      Column() {}.width('100%').height('100%').backgroundColor(surface)
        .expandSafeArea([SafeAreaType.SYSTEM, SafeAreaType.CUTOUT], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      if (this.panes.summary.width > 0) { this.foldSummary() }
      if (this.panes.route.width > 0) { this.foldRoute() }
      Navigation() {
        Column() { this.body() }.enabled(!this.disclosure).visibility(this.disclosure ? Visibility.Hidden : Visibility.Visible).width('100%').height('100%').onAreaChange((_old: Area, next: Area) => {
          const width = Number(next.width)
          const height = Number(next.height)
          if (width <= 0 || height <= 0) return
          const frame = frameFor(width, deviceInfo.deviceType)
          if (width !== this.viewport) {
            this.viewport = width
            this.updateDock()
          }
          this.narrow = width < 360
          this.compact = frame.compact
          this.split = frame.split
          this.shortWindow = height < 716
          this.lowHeight = height < 408
        })
      }.mode(NavigationMode.Stack).hideTitleBar(true).hideToolBar(true).width('100%').height('100%')
        .backgroundColor(Color.Transparent)
        .padding({ top: this.panes.top + 'px', left: this.panes.left + 'px', right: this.panes.right + 'px',
          bottom: this.panes.bottom + 'px' })
      if (this.disclosure) {
        FirstUse({ disclaimer: this.firstDisclaimer, retry: !this.ready && !this.busy && (!!this.error || this.canInspect),
          preview: (text: string, active: () => boolean) => this.previewCatalog(text, active),
          localCopy: (slot: string) => { this.previewLocal(slot) },
          inspect: () => this.inspectHistory(), canInspect: this.canInspect, historical: this.historical,
          inspected: this.historyInspected, restore: (row: HistoryEntry) => this.recoverHistory(row), reload: () => this.loadWorkspace(),
          available: this.ready && !this.busy, error: this.error, quit: () => this.quit(),
          accept: () => this.work(async () => {
            await this.vault.save('disclosure', true)
            this.disclosure = false
          }) })
      }
    }.width('100%').height('100%').backgroundColor(surface)
  }
}
