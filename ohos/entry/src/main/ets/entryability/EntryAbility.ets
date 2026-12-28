import { UIAbility, Want, Configuration, ConfigurationConstant } from '@kit.AbilityKit'
import { display, window } from '@kit.ArkUI'
import { bent, Panes, placeFold } from '../ui/FoldLayout'

export default class EntryAbility extends UIAbility {
  onCreate(want: Want): void { this.onNewWant(want) }
  onNewWant(want: Want): void {
    const uri = String((want as Want).uri || want.parameters?.['uri'] || '')
    if (/^(?:clash|clashmeta|flclash):\/\/install-config\?/i.test(uri)) {
      AppStorage.setOrCreate('importInput', uri)
      AppStorage.setOrCreate('jump', 'import-uri')
    }
    // Some system callers deliver the shared payload as a string parameter
    // instead of Want.uri. Accept the same bounded hand-off so QR/share and
    // external URI launches enter the unified importer consistently.
    const supplied = String(want.parameters?.['importInput'] || '')
    if (!uri && supplied.length > 0 && supplied.length <= 4096) {
      AppStorage.setOrCreate('importInput', supplied)
      AppStorage.setOrCreate('jump', 'import-uri')
    }
    const page = String(want.parameters?.['jump'] || '')
    const labdir = String(want.parameters?.['labdir'] || '')
    if (/^[a-f0-9]{32}$/.test(labdir)) AppStorage.setOrCreate('labdir', labdir)
    if (['add', 'profiles', 'home'].includes(page) || /^(apps|profile)-[a-f0-9]{32}$/.test(page)) {
      AppStorage.setOrCreate('jump', page)
    }
  }

  private mainWindow?: window.Window

  private updateBars(mode?: ConfigurationConstant.ColorMode): void {
    const dark = mode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK
    const color = dark ? '#FFF7F3FF' : '#FF211F30'
    this.mainWindow?.setWindowSystemBarProperties({
      statusBarColor: '#00000000', navigationBarColor: '#00000000',
      statusBarContentColor: color, navigationBarContentColor: color
    }).catch(() => { console.warn('Window bar colors unavailable') })
  }

  onConfigurationUpdate(config: Configuration): void {
    this.updateBars(config.colorMode)
  }

  private resizeTimer: number = -1
  private foldable: boolean = false

  private foldPanes(win: window.Window, safe: Panes): Panes {
    if (!this.foldable) return safe
    try {
      const posture = display.getFoldStatus()
      if (!bent(posture)) return safe
      const props = win.getWindowProperties()
      const screen = props.displayId === undefined ? display.getDefaultDisplaySync() :
        display.getDisplayByIdSync(props.displayId)
      const live = screen.getLiveCreaseRegion()
      if (live.displayId !== screen.id) return safe
      return placeFold(props.windowRect, safe, screen.densityPixels, posture, live.creaseRects, screen.width, screen.height)
    } catch { return safe }
  }

  // Read one coherent set of insets. The same Navigation tree survives rotation,
  // outer-screen changes and desktop postures, including an open subpage.
  private updateInsets(): void {
    const win = this.mainWindow
    if (!win) return
    const system = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM)
    const cutout = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT)
    const safe = new Panes()
    safe.top = Math.max(system.topRect.height, cutout.topRect.height)
    safe.left = Math.max(system.leftRect.width, cutout.leftRect.width)
    safe.right = Math.max(system.rightRect.width, cutout.rightRect.width)
    let indicator = 0
    try { indicator = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height } catch {}
    safe.bottom = Math.max(system.bottomRect.height, cutout.bottomRect.height, indicator)
    AppStorage.setOrCreate('windowWidthPx', win.getWindowProperties().windowRect.width)
    AppStorage.setOrCreate('windowPanes', this.foldPanes(win, safe))
  }

  // Fold and display events can arrive just before the new window rectangle.
  // Coalesce them without observing continuous hinge-angle changes.
  private readonly resized = (): void => {
    if (this.resizeTimer !== -1 || !this.mainWindow) return
    this.resizeTimer = setTimeout(() => {
      this.resizeTimer = -1
      try { this.updateInsets() } catch { console.warn('Window insets unavailable') }
    }, 32)
  }

  private readonly insetsChanged = (event: window.AvoidAreaOptions): void => {
    if (event.type === window.AvoidAreaType.TYPE_SYSTEM || event.type === window.AvoidAreaType.TYPE_CUTOUT ||
      event.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) this.resized()
  }

  private observeWindow(win: window.Window): void {
    try { win.on('avoidAreaChange', this.insetsChanged) } catch {}
    try { win.on('windowRectChange', this.resized) } catch {}
    if (!this.foldable) return
    try { display.on('foldStatusChange', this.resized) } catch {}
    try { display.on('foldDisplayModeChange', this.resized) } catch {}
    try { display.on('change', this.resized) } catch {}
  }

  onWindowStageDestroy(): void {
    try { this.mainWindow?.off('avoidAreaChange', this.insetsChanged) } catch {}
    try { this.mainWindow?.off('windowRectChange', this.resized) } catch {}
    if (this.foldable) {
      try { display.off('foldStatusChange', this.resized) } catch {}
      try { display.off('foldDisplayModeChange', this.resized) } catch {}
      try { display.off('change', this.resized) } catch {}
    }
    if (this.resizeTimer !== -1) clearTimeout(this.resizeTimer)
    this.resizeTimer = -1
    this.foldable = false
    this.mainWindow = undefined
    AppStorage.setOrCreate('windowWidthPx', 0)
    AppStorage.setOrCreate('windowPanes', new Panes())
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    try {
      this.mainWindow = stage.getMainWindowSync()
      const win = this.mainWindow
      win.setWindowLayoutFullScreen(true).then(() => {
        if (this.mainWindow !== win) return
        this.updateBars(this.context.config.colorMode)
        // A cold launch while already half-open may not emit another posture change.
        try { this.foldable = display.isFoldable() } catch { this.foldable = false }
        this.updateInsets()
        this.observeWindow(win)
      }).catch(() => {
        // Revert to system-managed insets if the host does not support immersive layout.
        win.setWindowLayoutFullScreen(false).catch(() => {})
        this.updateBars(this.context.config.colorMode)
      })
    } catch { console.warn('Main window unavailable') }
    try {
      stage.loadContent('pages/Index', (error) => {
        if (error.code) {
          console.error('Unable to load FlClash ' + error.code.toString())
        }
      })
    } catch {
      console.error('Could not initialize the main window')
    }
  }
}
