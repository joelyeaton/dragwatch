import AppKit
import ApplicationServices
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, AppActions {
  private var statusItem: NSStatusItem?
  private let watchdog = Watchdog()
  private let rescue = RescueDrag()
  private let state = AppState()
  private var updater: Updater?
  private lazy var welcome = WelcomeWindowController(state: state)
  private lazy var settings = SettingsWindowController(state: state)
  private var trustTimer: Timer?
  private var uiTimer: Timer?
  private var servicesStarted = false
  private var askedForAccessibility = false
  private var previewNotGranted = false
  private let defaults = UserDefaults.standard
  private var targetWindow: NSWindow?

  func applicationDidFinishLaunching(_ notification: Notification) {
    defaults.register(defaults: [
      "rescueEnabled": true,
      "watchdogEnabled": false,  // opt-in: the check briefly borrows the pointer
      "watchdogInterval": 3600,
      "rescueModifiers": Int(RescueDrag.presets[0].flags.rawValue),
      "welcomeShown": false,
    ])
    rescue.enabled = defaults.bool(forKey: "rescueEnabled")
    rescue.modifiers = CGEventFlags(rawValue: UInt64(defaults.integer(forKey: "rescueModifiers")))
    watchdog.enabled = defaults.bool(forKey: "watchdogEnabled")
    watchdog.interval = TimeInterval(max(60, defaults.integer(forKey: "watchdogInterval")))

    let args = CommandLine.arguments
    if args.contains("--selftest") { runWatchdogSelfTest(); return }
    if args.contains("--selftest-rescue") { runRescueSelfTest(); return }
    if args.contains("--show-target") { showTargetWindow(); return }
    // For checking the windows during development.
    previewNotGranted = args.contains("--preview-not-granted")

    Journal.shared.note(String(format: "DragWatch %@ started (macOS %@, uptime %.1f hours)", AppDelegate.version,
                               ProcessInfo.processInfo.operatingSystemVersionString, ProcessInfo.processInfo.systemUptime / 3600))
    // What happens on the Mac is only recorded while Drag check is on.
    if watchdog.enabled { Journal.shared.startObserving() }

    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    menu.delegate = self
    item.menu = menu
    statusItem = item
    updateIcon()

    state.actions = self
    state.version = AppDelegate.version
    let updater = Updater()
    updater.onChange = { [weak self] in self?.updateIcon() }
    self.updater = updater
    watchdog.onChange = { [weak self] old, new in self?.stateChanged(from: old, to: new) }

    if watchdog.enabled { Notifier.shared.requestAuthorization() } else { Notifier.shared.refreshStatus() }

    if AXIsProcessTrusted() {
      startServices()
    } else {
      Journal.shared.note("waiting for Accessibility permission")
      trustTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
        guard AXIsProcessTrusted() else { return }
        timer.invalidate()
        self?.trustTimer = nil
        self?.startServices()
      }
    }
    syncState()
    if args.contains("--show-settings") { showSettings() }
    if !AXIsProcessTrusted() || !defaults.bool(forKey: "welcomeShown") || previewNotGranted || args.contains("--show-welcome") {
      showWelcome()
    }
  }

  private static var version: String {
    (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "dev"
  }

  private func startServices() {
    guard !servicesStarted else { return }
    servicesStarted = true
    Journal.shared.note("Accessibility permission granted; starting")
    if !rescue.start() { Journal.shared.note("could not install the rescue-drag event taps") }
    watchdog.start()
    updateIcon()
    syncState()
  }

  // MARK: Windows

  /// Copies the app's state into the snapshot the windows draw from.
  private func syncState() {
    state.set(\.accessibilityGranted, previewNotGranted ? false : AXIsProcessTrusted())
    state.set(\.rescueEnabled, rescue.enabled)
    state.set(\.rescueKeys, RescueDrag.presets.firstIndex { $0.flags == rescue.modifiers } ?? 0)
    state.set(\.watchEnabled, watchdog.enabled)
    state.set(\.interval, Int(watchdog.interval))
    state.set(\.openAtLogin, SMAppService.mainApp.status == .enabled)
    state.set(\.notificationsOff, Notifier.shared.denied)
    state.set(\.dragState, watchdog.state)
    state.set(\.lastChecked, watchdog.lastTest)
    state.set(\.automaticUpdates, updater?.automaticChecks ?? true)
  }

  /// Keeps the snapshot fresh while a window is open, so permission changes made in
  /// System Settings show up straight away.
  private func startUIUpdates() {
    syncState()
    guard uiTimer == nil else { return }
    uiTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
      guard let self else { return }
      guard self.welcome.isVisible || self.settings.isVisible else {
        timer.invalidate()
        self.uiTimer = nil
        return
      }
      Notifier.shared.refreshStatus { [weak self] in self?.syncState() }
    }
  }

  @objc private func showWelcome() {
    defaults.set(true, forKey: "welcomeShown")
    welcome.show()
    startUIUpdates()
  }

  @objc private func showSettings() {
    settings.show()
    startUIUpdates()
  }

  // MARK: AppActions

  /// The first request shows the system prompt, which also adds DragWatch to the list in
  /// System Settings. After that, the button just opens the right settings pane.
  func requestAccessibility() {
    if !askedForAccessibility {
      askedForAccessibility = true
      let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
      _ = AXIsProcessTrustedWithOptions(options)
    } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
      NSWorkspace.shared.open(url)
    }
  }

  func setRescue(_ on: Bool) {
    rescue.enabled = on
    defaults.set(on, forKey: "rescueEnabled")
    syncState()
  }

  func setRescueKeys(_ index: Int) {
    guard RescueDrag.presets.indices.contains(index) else { return }
    let preset = RescueDrag.presets[index]
    rescue.modifiers = preset.flags
    defaults.set(Int(preset.flags.rawValue), forKey: "rescueModifiers")
    updateIcon()
    syncState()
  }

  func setWatchdog(_ on: Bool) {
    watchdog.enabled = on
    defaults.set(on, forKey: "watchdogEnabled")
    if on { Journal.shared.startObserving() } else { Journal.shared.stopObserving() }
    if on { Notifier.shared.requestAuthorization() }
    syncState()
  }

  func setInterval(_ seconds: Int) {
    watchdog.interval = TimeInterval(seconds)
    defaults.set(seconds, forKey: "watchdogInterval")
    syncState()
  }

  func setLoginItem(_ on: Bool) {
    do {
      if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    } catch {
      Journal.shared.note("could not change Open at Login: \(error.localizedDescription)")
      let alert = NSAlert()
      alert.messageText = "Could not change Open at Login"
      alert.informativeText = error.localizedDescription
      NSApp.activate(ignoringOtherApps: true)
      alert.runModal()
    }
    syncState()
  }

  /// `notify` posts the result as a notification; the Settings window shows it in place instead.
  func checkNow(notify: Bool) {
    guard !state.checking else { return }
    state.checking = true
    // Give the menu time to close and the mouse button time to come up.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
      if notify { Notifier.shared.requestAuthorization() }
      self?.watchdog.check { result in
        self?.state.checking = false
        self?.syncState()
        switch result {
        case .working:
          if notify { Notifier.shared.post(title: "Window dragging is working", body: "The drag check passed.") }
        case .broken: break  // the state change already notified
        case .inconclusive(let why): Notifier.shared.post(title: "The check was inconclusive", body: why)
        }
      }
    }
  }

  func showReports() { NSWorkspace.shared.open(Journal.shared.directory) }

  func openNotificationSettings() { Notifier.shared.openSettings() }

  func setAutomaticUpdates(_ on: Bool) {
    updater?.automaticChecks = on
    syncState()
  }

  @objc func checkForUpdates() { updater?.checkForUpdates() }

  // MARK: Status item

  private func updateIcon() {
    guard let button = statusItem?.button else { return }
    let broken = watchdog.state == .broken
    let symbol = broken ? "exclamationmark.triangle.fill" : (servicesStarted ? "macwindow" : "macwindow.badge.plus")
    let image = NSImage(systemSymbolName: symbol, accessibilityDescription: broken ? "Window dragging is broken" : "DragWatch")
    image?.isTemplate = true
    button.image = image
    button.title = image == nil ? "DW" : ""
    button.toolTip = broken
      ? "Window dragging is broken. Hold \(rescue.shortLabel) and drag to move windows."
      : "DragWatch"
  }

  private func stateChanged(from old: DragState, to new: DragState) {
    updateIcon()
    syncState()
    if new == .broken {
      Notifier.shared.post(title: "Window dragging just broke",
                           body: "Hold \(rescue.shortLabel) and drag to move windows. A report of what happened on your Mac beforehand has been saved.",
                           fileToOpen: watchdog.lastIncident)
    } else if new == .working && old == .broken {
      Notifier.shared.post(title: "Window dragging is working again", body: "The drag check passed.")
    }
  }

  // MARK: Menu

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()

    func add(_ title: String, _ action: Selector?, key: String = "") {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
      item.target = self
      item.isEnabled = action != nil
      menu.addItem(item)
    }

    if let version = updater?.pendingVersion {
      add("Update to DragWatch \(version)…", #selector(checkForUpdates))
      menu.addItem(.separator())
    }
    if !servicesStarted {
      add("Finish Setting Up…", #selector(showWelcome))
    } else {
      switch watchdog.state {
      case .working:
        add("Window Dragging: Working", nil)
        add("Checked \(agoText(watchdog.lastTest))", nil)
      case .broken:
        add("Window Dragging: Broken", nil)
        add("Hold \(rescue.shortLabel) to drag. Log out to reset.", nil)
      case .unknown:
        break
      }
      add("Check Now", #selector(menuCheckNow))
      if watchdog.lastIncident != nil { add("Open Latest Report", #selector(openLatestIncident)) }
      menu.addItem(.separator())
      add("Settings…", #selector(showSettings), key: ",")
    }
    add("Check for Updates…", #selector(checkForUpdates))
    add("About DragWatch", #selector(about))
    menu.addItem(.separator())
    add("Quit DragWatch", #selector(quit), key: "q")
  }

  @objc private func menuCheckNow() { checkNow(notify: true) }

  @objc private func openLatestIncident() {
    if let url = watchdog.lastIncident { NSWorkspace.shared.open(url) }
  }

  @objc private func about() {
    NSApp.activate(ignoringOtherApps: true)
    NSApp.orderFrontStandardAboutPanel(options: [
      .credits: NSAttributedString(string: "Move any window, even when macOS won’t.",
                                   attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]),
    ])
  }

  @objc private func quit() { NSApp.terminate(nil) }

  // MARK: Self-tests (run from a terminal)

  private func runWatchdogSelfTest() {
    guard AXIsProcessTrusted() else { print("FAIL: no Accessibility permission"); exit(2) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
      self.watchdog.check { result in
        switch result {
        case .working: print("RESULT: working — macOS honoured the app-initiated drag"); exit(0)
        case .broken: print("RESULT: broken — macOS refused the app-initiated drag (confirmed twice)"); exit(1)
        case .inconclusive(let why): print("RESULT: inconclusive — \(why)"); exit(3)
        }
      }
    }
  }

  /// Shows a plain window for a few seconds so another process can test moving it.
  private func showTargetWindow() {
    guard let screen = NSScreen.screens.first else { exit(2) }
    let frame = NSRect(x: screen.visibleFrame.midX - 160, y: screen.visibleFrame.midY - 100, width: 320, height: 200)
    let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.title = "DragWatch rescue self-test"
    window.level = .floating
    window.isReleasedWhenClosed = false
    window.orderFrontRegardless()
    targetWindow = window
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { exit(0) }
  }

  private static func windowBounds(ownedBy pid: pid_t) -> CGRect? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list where (w[kCGWindowOwnerPID as String] as? Int).map({ pid_t($0) }) == pid {
      if let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b as CFDictionary), r.width > 100 { return r }
    }
    return nil
  }

  private func runRescueSelfTest() {
    guard AXIsProcessTrusted() else { print("FAIL: no Accessibility permission"); exit(2) }
    rescue.enabled = true
    rescue.modifiers = [.maskControl, .maskAlternate]
    guard rescue.start() else { print("FAIL: could not install event taps"); exit(2) }

    // The window to move must belong to another process, as it would in real use.
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["--show-target"]
    do { try child.run() } catch { print("FAIL: could not start the target window: \(error.localizedDescription)"); exit(2) }
    let saved = CGEvent(source: nil)?.location

    DispatchQueue.global().async {
      var before: CGRect?
      for _ in 0..<30 {
        usleep(100_000)
        before = AppDelegate.windowBounds(ownedBy: child.processIdentifier)
        if before != nil { break }
      }
      guard let before else { print("FAIL: target window never appeared"); child.terminate(); exit(2) }
      // Press in the middle of the window's content, which is never a native drag region.
      let start = CGPoint(x: before.midX, y: before.midY)
      let source = CGEventSource(stateID: .hidSystemState)
      let mods: CGEventFlags = [.maskControl, .maskAlternate]
      func flags(_ f: CGEventFlags) {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: 59, keyDown: !f.isEmpty) else { return }
        e.type = .flagsChanged
        e.flags = f
        e.post(tap: .cghidEventTap)
      }
      func mouse(_ type: CGEventType, _ p: CGPoint, _ f: CGEventFlags) {
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left) else { return }
        e.flags = f
        e.post(tap: .cghidEventTap)
      }
      usleep(300_000)
      mouse(.mouseMoved, start, [])
      usleep(100_000)
      flags(mods)
      usleep(120_000)
      mouse(.leftMouseDown, start, mods)
      usleep(150_000)
      var p = start
      for _ in 0..<10 {
        p.x += 9
        p.y += 6
        mouse(.leftMouseDragged, p, mods)
        usleep(30_000)
      }
      usleep(250_000)
      mouse(.leftMouseUp, p, mods)
      usleep(100_000)
      flags([])
      usleep(400_000)
      let after = AppDelegate.windowBounds(ownedBy: child.processIdentifier) ?? before
      child.terminate()
      DispatchQueue.main.async {
        let dx = after.minX - before.minX, dy = after.minY - before.minY
        if let saved {
          CGWarpMouseCursorPosition(saved)
          CGAssociateMouseAndMouseCursorPosition(1)
        }
        let ok = abs(dx - 90) < 6 && abs(dy - 60) < 6
        print(String(format: "RESULT: %@ — dragged the pointer 90,60 with Control+Option held; window moved %.0f,%.0f (%d position updates)",
                     ok ? "rescue drag works" : "rescue drag FAILED", dx, dy, self.rescue.movesApplied))
        exit(ok ? 0 : 1)
      }
    }
  }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
