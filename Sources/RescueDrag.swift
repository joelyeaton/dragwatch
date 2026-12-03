import AppKit
import ApplicationServices

/// Hold a modifier combination and drag anywhere on a window to move it.
///
/// Windows are moved through the Accessibility API (setting AXPosition), which keeps
/// working when macOS refuses app-initiated window drags.
///
/// To stay out of the way, the tap that can swallow mouse events is only switched on
/// while the modifier combination is held. A second, listen-only tap watches modifiers.
final class RescueDrag {
  static let relevant: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift, .maskSecondaryFn]
  static let presets: [(label: String, short: String, flags: CGEventFlags)] = [
    ("Control + Option", "⌃⌥", [.maskControl, .maskAlternate]),
    ("Control + Command", "⌃⌘", [.maskControl, .maskCommand]),
    ("Option + Command", "⌥⌘", [.maskAlternate, .maskCommand]),
    ("Control + Option + Command", "⌃⌥⌘", [.maskControl, .maskAlternate, .maskCommand]),
  ]

  var modifiers: CGEventFlags = [.maskControl, .maskAlternate]
  var enabled = true { didSet { if !enabled { modifiersHeld = false; setMouseTap(false) } } }
  private(set) var running = false
  /// Number of windows moved since launch, for the self-test and the menu.
  private(set) var movesApplied = 0

  var shortLabel: String { RescueDrag.presets.first { $0.flags == modifiers }?.short ?? "modifier" }

  private var flagsTap: CFMachPort?
  private var mouseTap: CFMachPort?
  private var modifiersHeld = false
  private var dragging = false
  private var generation = 0
  private var mouseStart = CGPoint.zero
  private var windowStart: CGPoint?
  private var target: AXUIElement?
  private var pending: CGPoint?
  private var busy = false
  private let axQueue = DispatchQueue(label: "dragwatch.rescue.ax", qos: .userInteractive)

  /// Installs the taps. Returns false when macOS refuses (no Accessibility permission).
  func start() -> Bool {
    if running { return true }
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
    for tap in [ft, mt] {
      let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
      CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }
    flagsTap = ft
    mouseTap = mt
    running = true
    return true
  }

  private func setMouseTap(_ on: Bool) {
    if let mt = mouseTap { CGEvent.tapEnable(tap: mt, enable: on) }
  }

  fileprivate func handleFlags(_ type: CGEventType, _ event: CGEvent) {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      if let ft = flagsTap { CGEvent.tapEnable(tap: ft, enable: true) }
      return
    }
    modifiersHeld = enabled && event.flags.intersection(RescueDrag.relevant) == modifiers
    setMouseTap(modifiersHeld || dragging)
  }

  /// Returns true when the event should be swallowed.
  fileprivate func handleMouse(_ type: CGEventType, _ event: CGEvent) -> Bool {
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
      setMouseTap(modifiersHeld || dragging)
      return false
    case .leftMouseDown:
      guard enabled, event.flags.intersection(RescueDrag.relevant) == modifiers else { return false }
      begin(at: event.location)
      return true
    case .leftMouseDragged:
      guard dragging else { return false }
      pending = event.location
      kick()
      return true
    case .leftMouseUp:
      guard dragging else { return false }
      pending = event.location
      dragging = false
      kick()
      if !modifiersHeld { setMouseTap(false) }
      return true
    default:
      return false
    }
  }

  private func begin(at point: CGPoint) {
    dragging = true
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
