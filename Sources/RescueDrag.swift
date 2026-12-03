import AppKit
import ApplicationServices

/// Hold a modifier combination and drag anywhere on a window to move it.
///
/// Windows are moved through the Accessibility API (setting AXPosition), which keeps
/// working when macOS refuses app-initiated window drags.
///
/// To stay out of the way, the tap that can swallow mouse events is only switched on
/// while the modifier combination is held. A second, listen-only tap watches modifiers.
/// A press with the keys held that is released without moving is a click, not a drag, and
/// is handed back to the app under the pointer.
final class RescueDrag {
  static let relevant: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift, .maskSecondaryFn]
  static let presets: [(label: String, short: String, flags: CGEventFlags)] = [
    ("Control + Option", "⌃⌥", [.maskControl, .maskAlternate]),
    ("Control + Command", "⌃⌘", [.maskControl, .maskCommand]),
    ("Option + Command", "⌥⌘", [.maskAlternate, .maskCommand]),
    ("Control + Option + Command", "⌃⌥⌘", [.maskControl, .maskAlternate, .maskCommand]),
  ]

  var modifiers: CGEventFlags = [.maskControl, .maskAlternate]
  var enabled = true { didSet { if !enabled { modifiersHeld = false; dragging = false; setMouseTap(false) } } }
  private(set) var running = false
  /// Number of windows moved since launch, for the self-test and the menu.
  private(set) var movesApplied = 0

  var shortLabel: String { RescueDrag.presets.first { $0.flags == modifiers }?.short ?? "modifier" }

  private var flagsTap: CFMachPort?
  private var mouseTap: CFMachPort?
  /// Whether the mouse tap is meant to be on. Every change goes through `setMouseTap`, which
  /// only talks to macOS when this actually changes.
  private var mouseTapOn = false
  private var healthTimer: Timer?
  private var flagsTapStuck = false
  private var sources: [CFRunLoopSource] = []
  /// Times macOS switched a tap off and it was switched back on, to stop a runaway.
  private var recoveries: [Date] = []
  private var modifiersHeld = false
  private var dragging = false
  /// Whether the pointer has travelled far enough in this press to count as a drag.
  private var moved = false
  /// The press that started this drag, kept so it can be handed back if it turns out to be a click.
  private var downEvent: CGEvent?
  /// How far the pointer must travel before a press becomes a drag, in points.
  private static let slop: CGFloat = 4
  /// Marks the clicks DragWatch posts itself, so its own tap lets them through. "DWRC".
  private static let replayMark: Int64 = 0x4457_5243
  private var generation = 0
  private var mouseStart = CGPoint.zero
  private var windowStart: CGPoint?
  private var target: AXUIElement?
  private var pending: CGPoint?
  private var busy = false
  private let axQueue = DispatchQueue(label: "dragwatch.rescue.ax", qos: .userInteractive)

  /// Installs the taps and starts the health check. Returns false when macOS refuses
  /// (no Accessibility permission); the health check then keeps trying.
  @discardableResult
  func start() -> Bool {
    if healthTimer == nil {
      let timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.healthCheck() }
      timer.tolerance = 2
      healthTimer = timer
    }
    return running || installTaps()
  }

  private func installTaps() -> Bool {
    let me = Unmanaged.passUnretained(self).toOpaque()
    let flagsMask = CGEventMask(1) << CGEventMask(CGEventType.flagsChanged.rawValue)
    let mouseMask = (CGEventMask(1) << CGEventMask(CGEventType.leftMouseDown.rawValue))
      | (CGEventMask(1) << CGEventMask(CGEventType.leftMouseDragged.rawValue))
      | (CGEventMask(1) << CGEventMask(CGEventType.leftMouseUp.rawValue))
    guard let ft = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                     eventsOfInterest: flagsMask, callback: rescueFlagsCallback, userInfo: me),
          let mt = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                     eventsOfInterest: mouseMask, callback: rescueMouseCallback, userInfo: me)
    else { return false }
    CGEvent.tapEnable(tap: mt, enable: false)
    mouseTapOn = false
    for tap in [ft, mt] {
      if let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) {
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        sources.append(source)
      }
    }
    flagsTap = ft
    mouseTap = mt
    running = true
    return true
  }

  /// Throws the taps away, so new ones can be made. Used when macOS has disabled them for
  /// good, which happens if Accessibility permission is taken away and given back.
  private func removeTaps() {
    for source in sources { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    sources = []
    let old = [flagsTap, mouseTap].compactMap { $0 }
    flagsTap = nil
    mouseTap = nil
    for tap in old { CFMachPortInvalidate(tap) }
    mouseTapOn = false
    modifiersHeld = false
    dragging = false
    downEvent = nil
    running = false
  }

  /// For the self-test: kills the taps the way macOS can, without telling the rest of the class.
  func breakTapsForTesting() {
    for tap in [flagsTap, mouseTap].compactMap({ $0 }) { CFMachPortInvalidate(tap) }
  }

  /// True when these modifier flags are the rescue combination. An empty combination never
  /// matches: it would turn every plain click into a rescue drag.
  private func matches(_ flags: CGEventFlags) -> Bool {
    enabled && !modifiers.isEmpty && flags.intersection(RescueDrag.relevant) == modifiers
  }

  /// Switches the mouse tap on or off. Does nothing unless the wanted state changes: macOS
  /// answers every switch-off with a "tap disabled" event, so a call that is not needed is
  /// not free.
  private func setMouseTap(_ on: Bool) {
    guard on != mouseTapOn, let mt = mouseTap else { return }
    mouseTapOn = on
    CGEvent.tapEnable(tap: mt, enable: on)
  }

  /// True if a tap macOS switched off may be switched back on now. Refuses after several
  /// in a short time, so a tap macOS keeps disabling is left alone until the next health check.
  private func mayRecover() -> Bool {
    let now = Date()
    recoveries.removeAll { now.timeIntervalSince($0) > 10 }
    guard recoveries.count < 5 else { return false }
    recoveries.append(now)
    return true
  }

  /// macOS says the mouse tap is off. That is expected whenever DragWatch switched it off
  /// itself, and then there is nothing to do. It must never be answered by switching the tap
  /// off again: that produces another such event, without end.
  private func mouseTapWasDisabled() {
    guard mouseTapOn, let mt = mouseTap else { return }
    if mayRecover() {
      CGEvent.tapEnable(tap: mt, enable: true)
    } else {
      mouseTapOn = false
      dragging = false
      Journal.shared.note("rescue drag: macOS keeps switching off the mouse tap; leaving it off for now")
    }
  }

  private func flagsTapWasDisabled() {
    guard let ft = flagsTap, mayRecover() else { return }
    CGEvent.tapEnable(tap: ft, enable: true)
  }

  /// Every few seconds: puts back taps macOS has switched off (making new ones if it will
  /// not switch the old ones back on), and corrects the remembered key and button state in
  /// case an event was missed.
  func healthCheck() {
    if !running {
      // Taps could not be made yet, or were thrown away. Try again once permission is there.
      if AXIsProcessTrusted(), installTaps() {
        Journal.shared.note("rescue drag: taps installed")
        flagsTapStuck = false
      }
      return
    }
    if let ft = flagsTap, !CGEvent.tapIsEnabled(tap: ft) {
      CGEvent.tapEnable(tap: ft, enable: true)
      var back = CGEvent.tapIsEnabled(tap: ft)
      if !back && AXIsProcessTrusted() {
        removeTaps()
        back = installTaps()
      }
      // One line per outage, not one every few seconds.
      if back || !flagsTapStuck {
        Journal.shared.note(back
          ? "rescue drag: macOS had switched off the modifier-key tap; it is back on"
          : "rescue drag: the modifier-key tap is off and macOS will not switch it back on")
      }
      flagsTapStuck = !back
      guard running else { return }
    }
    modifiersHeld = matches(CGEventSource.flagsState(.combinedSessionState))
    if dragging && !CGEventSource.buttonState(.combinedSessionState, button: .left) { dragging = false }
    setMouseTap(modifiersHeld || dragging)
    if mouseTapOn, let mt = mouseTap, !CGEvent.tapIsEnabled(tap: mt) { CGEvent.tapEnable(tap: mt, enable: true) }
  }

  fileprivate func handleFlags(_ type: CGEventType, _ event: CGEvent) {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      flagsTapWasDisabled()
      return
    }
    modifiersHeld = matches(event.flags)
    setMouseTap(modifiersHeld || dragging)
  }

  /// Returns true when the event should be swallowed.
  fileprivate func handleMouse(_ type: CGEventType, _ event: CGEvent) -> Bool {
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
      mouseTapWasDisabled()
      return false
    case .leftMouseDown:
      // A click DragWatch is handing back (see `replayClick`) goes straight through.
      if event.getIntegerValueField(.eventSourceUserData) == RescueDrag.replayMark { return false }
      // A new press without the keys means any earlier rescue drag is over, even if its
      // mouse-up was never seen. Without this, later plain drags would be swallowed.
      guard matches(event.flags) else { dragging = false; return false }
      downEvent = event.copy()
      begin(at: event.location)
      return true
    case .leftMouseDragged:
      guard dragging else { return false }
      if !moved {
        // Hold the window still until the pointer has clearly moved, so a click with a
        // slightly unsteady hand stays a click.
        let p = event.location
        guard hypot(p.x - mouseStart.x, p.y - mouseStart.y) >= RescueDrag.slop else { return true }
        moved = true
      }
      pending = event.location
      kick()
      return true
    case .leftMouseUp:
      if event.getIntegerValueField(.eventSourceUserData) == RescueDrag.replayMark { return false }
      guard dragging else { return false }
      dragging = false
      if moved {
        pending = event.location
        kick()
      } else {
        // The keys were held but nothing was dragged: it was a click. Give it back to the
        // app under the pointer, so shortcuts that use these keys with a click still work.
        generation += 1
        replayClick(up: event)
      }
      downEvent = nil
      if !modifiersHeld { setMouseTap(false) }
      return true
    default:
      return false
    }
  }

  /// Posts the swallowed press and this release again, marked so the tap ignores them.
  private func replayClick(up: CGEvent) {
    guard let down = downEvent, let release = up.copy() else { return }
    for event in [down, release] { event.setIntegerValueField(.eventSourceUserData, value: RescueDrag.replayMark) }
    DispatchQueue.main.async {
      down.post(tap: .cgSessionEventTap)
      release.post(tap: .cgSessionEventTap)
    }
  }

  private func begin(at point: CGPoint) {
    dragging = true
    moved = false
    generation += 1
    let gen = generation
    mouseStart = point
    target = nil
    windowStart = nil
    pending = nil
    axQueue.async { [weak self] in
      let found = RescueDrag.window(at: point)
      DispatchQueue.main.async {
        guard let self, self.generation == gen, let found else { return }
        self.target = found.window
        self.windowStart = found.origin
        self.kick()
      }
    }
  }

  /// Applies the most recent requested position; coalesces so a slow app never backs up a queue.
  private func kick() {
    guard !busy, let p = pending, let t = target, let ws = windowStart else { return }
    pending = nil
    busy = true
    var np = CGPoint(x: ws.x + p.x - mouseStart.x, y: ws.y + p.y - mouseStart.y)
    axQueue.async { [weak self] in
      if let value = AXValueCreate(.cgPoint, &np) {
        AXUIElementSetAttributeValue(t, kAXPositionAttribute as CFString, value)
      }
      DispatchQueue.main.async {
        guard let self else { return }
        self.movesApplied += 1
        self.busy = false
        self.kick()
      }
    }
  }

  // MARK: Accessibility lookup

  private static func copy(_ e: AXUIElement, _ attr: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success ? v : nil
  }

  private static func asElement(_ v: CFTypeRef?) -> AXUIElement? {
    guard let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
  }

  /// The window under a screen point and its current top-left origin.
  static func window(at point: CGPoint) -> (window: AXUIElement, origin: CGPoint)? {
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.4)
    var hit: AXUIElement?
    guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, let element = hit else { return nil }
    AXUIElementSetMessagingTimeout(element, 0.4)
    var owner: pid_t = 0
    AXUIElementGetPid(element, &owner)
    if owner == getpid() { return nil }

    var window: AXUIElement?
    if (copy(element, kAXRoleAttribute) as? String) == (kAXWindowRole as String) {
      window = element
    } else if let w = asElement(copy(element, kAXWindowAttribute)) {
      window = w
    } else {
      var current = element
      for _ in 0..<40 {
        guard let parent = asElement(copy(current, kAXParentAttribute)) else { break }
        if (copy(parent, kAXRoleAttribute) as? String) == (kAXWindowRole as String) { window = parent; break }
        current = parent
      }
    }
    guard let w = window else { return nil }
    if (copy(w, "AXFullScreen") as? Bool) == true { return nil }
    guard let pv = copy(w, kAXPositionAttribute), CFGetTypeID(pv) == AXValueGetTypeID() else { return nil }
    var origin = CGPoint.zero
    guard AXValueGetValue(pv as! AXValue, .cgPoint, &origin) else { return nil }
    AXUIElementSetMessagingTimeout(w, 0.4)
    return (w, origin)
  }
}

private func rescueFlagsCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
  if let refcon { Unmanaged<RescueDrag>.fromOpaque(refcon).takeUnretainedValue().handleFlags(type, event) }
  return Unmanaged.passUnretained(event)
}

private func rescueMouseCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
  guard let refcon else { return Unmanaged.passUnretained(event) }
  let swallow = Unmanaged<RescueDrag>.fromOpaque(refcon).takeUnretainedValue().handleMouse(type, event)
  return swallow ? nil : Unmanaged.passUnretained(event)
}
