import AppKit
import ApplicationServices

enum DragState: String {
  case unknown, working, broken
}

enum TestResult {
  case working
  case broken
  case inconclusive(String)
}

/// A small view that starts a window drag the way custom-title-bar apps do.
private final class TestView: NSView {
  var gotMouseDown = false
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {
    gotMouseDown = true
    window?.performDrag(with: event)
  }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.systemTeal.setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
  }
}

/// Periodically checks whether macOS still honours app-initiated window drags.
///
/// The check shows a small square for a little under a second, presses on it with a simulated
/// click, drags, and sees whether the square followed. Because that borrows the pointer, it
/// only runs when the mouse and keyboard have been still for a few seconds, and never when
/// you have been away for a while (so it cannot keep the display awake).
final class Watchdog {
  private(set) var state: DragState = .unknown
  private(set) var lastTest: Date?
  private(set) var lastPassed: Date?
  private(set) var brokenSince: Date?
  private(set) var lastIncident: URL?
  var enabled = true
  var interval: TimeInterval = 3600
  /// Called on the main thread with (old, new) whenever the state changes.
  var onChange: ((DragState, DragState) -> Void)?

  private let panel: NSPanel
  private let view: TestView
  private var testing = false
  private var failStreak = 0
  private var timer: Timer?

  init() {
    let frame = NSRect(x: 0, y: 0, width: 56, height: 56)
    view = TestView(frame: frame)
    panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.contentView = view
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.alphaValue = 0.55
    panel.level = .statusBar
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    panel.isReleasedWhenClosed = false
  }

  func start() {
    guard timer == nil else { return }
    timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.tick() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.tick() }
  }

  private func tick() {
    Journal.shared.pruneIfDue()
    guard enabled, !testing, AXIsProcessTrusted() else { return }
    Journal.shared.noteTapChanges()
    let due = lastTest.map { Date().timeIntervalSince($0) >= interval } ?? true
    guard due, Watchdog.quietEnoughToTest() else { return }
    check()
  }

  /// Seconds since the most recent mouse or keyboard input.
  private static func idleSeconds() -> Double {
    let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .scrollWheel, .keyDown, .flagsChanged]
    return types.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
  }

  private static func anyButtonDown() -> Bool {
    [CGMouseButton.left, .right, .center].contains { CGEventSource.buttonState(.combinedSessionState, button: $0) }
  }

  private static func screenIsLocked() -> Bool {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return (session["CGSSessionScreenIsLocked"] as? Bool) == true
  }

  private static func quietEnoughToTest() -> Bool {
    let idle = idleSeconds()
    return idle >= 6 && idle <= 240 && !anyButtonDown()
  }

  /// Runs a check now and updates the state. A single failure is re-checked before it counts.
  func check(completion: ((TestResult) -> Void)? = nil) {
    runTest { [weak self] result in
      guard let self else { return }
      let now = Date()
      self.lastTest = now
      switch result {
      case .working:
        self.failStreak = 0
        self.lastPassed = now
        self.setState(.working, at: now)
        completion?(result)
      case .broken:
        self.failStreak += 1
        if self.failStreak >= 2 {
          self.setState(.broken, at: now)
          completion?(result)
        } else {
          DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.check(completion: completion) }
        }
      case .inconclusive(let why):
        Journal.shared.note("check inconclusive: \(why)")
        // Usually the pointer was in use at that instant. Try again in a couple of minutes
        // rather than waiting a whole interval.
        if self.interval > 120 { self.lastTest = now.addingTimeInterval(-(self.interval - 120)) }
        completion?(result)
      }
    }
  }

  private func setState(_ new: DragState, at time: Date) {
    let old = state
    guard old != new else { return }
    state = new
    if new == .broken {
      brokenSince = time
      Journal.shared.note("WINDOW DRAGGING BROKE (app-initiated drag refused)")
      lastIncident = Journal.shared.writeIncident(lastPassed: lastPassed, firstFailed: time)
    } else if new == .working {
      if old == .broken { Journal.shared.note("window dragging is working again") }
      brokenSince = nil
    }
    onChange?(old, new)
  }

  // MARK: The check itself

  private func runTest(completion: @escaping (TestResult) -> Void) {
    guard !testing else { return }
    guard AXIsProcessTrusted() else { completion(.inconclusive("no Accessibility permission")); return }
    guard !Watchdog.anyButtonDown() else { completion(.inconclusive("a mouse button was held")); return }
    guard let primary = NSScreen.screens.first else { completion(.inconclusive("no display")); return }
    guard !Watchdog.screenIsLocked() else { completion(.inconclusive("the screen was locked")); return }
    testing = true

    let visible = primary.visibleFrame
    let home = NSPoint(x: visible.minX + 160, y: visible.minY + 160)
    let size = panel.frame.size
    view.gotMouseDown = false
    panel.setFrameOrigin(home)
    panel.orderFrontRegardless()

    // Quartz event coordinates have their origin at the top-left of the primary display.
    let start = CGPoint(x: home.x + size.width / 2, y: primary.frame.height - (home.y + size.height / 2))
    let savedCursor = CGEvent(source: nil)?.location

    // The press goes to whatever is under the pointer, so it is only sent once the test
    // square is confirmed to be the frontmost thing at that spot. An open menu, a
    // full-screen window or the lock screen on top of it means no click at all.
    let centre = NSPoint(x: home.x + size.width / 2, y: home.y + size.height / 2)
    let squareIsOnTop = { [panel] in
      NSWindow.windowNumber(at: centre, belowWindowWithWindowNumber: 0) == panel.windowNumber
    }
    let finish: (TestResult) -> Void = { result in
      self.panel.orderOut(nil)
      self.panel.setFrameOrigin(home)
      if let savedCursor {
        CGWarpMouseCursorPosition(savedCursor)
        CGAssociateMouseAndMouseCursorPosition(1)
      }
      self.testing = false
      completion(result)
    }
    let covered = TestResult.inconclusive("something was covering the test square, so nothing was clicked")

    // Events are posted from a background thread so the check still completes if AppKit
    // runs a nested tracking loop on the main thread while the drag is in progress.
    DispatchQueue.global(qos: .userInteractive).async {
      let source = CGEventSource(stateID: .hidSystemState)
      func post(_ type: CGEventType, _ point: CGPoint) {
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return }
        e.flags = []
        e.setIntegerValueField(.mouseEventClickState, value: 1)
        e.post(tap: .cghidEventTap)
      }
      usleep(120_000)
      guard DispatchQueue.main.sync(execute: squareIsOnTop) else {
        DispatchQueue.main.async { finish(covered) }
        return
      }
      post(.mouseMoved, start)
      usleep(90_000)
      guard DispatchQueue.main.sync(execute: squareIsOnTop) else {
        DispatchQueue.main.async { finish(covered) }
        return
      }
      post(.leftMouseDown, start)
      usleep(70_000)
      var p = start
      for _ in 0..<8 {
        p.x += 7
        p.y -= 5
        post(.leftMouseDragged, p)
        usleep(20_000)
      }
      usleep(120_000)
      post(.leftMouseUp, p)
      usleep(160_000)

      DispatchQueue.main.async {
        let origin = self.panel.frame.origin
        let moved = hypot(origin.x - home.x, origin.y - home.y)
        if !self.view.gotMouseDown {
          finish(.inconclusive("the test click did not reach the test square"))
        } else {
          finish(moved > 12 ? .working : .broken)
        }
      }
    }
  }
}
