import AppKit

/// A running record of things that might knock window dragging over: apps launching and
/// quitting, sleep and wake, screen lock, display changes, Space changes, and new event taps.
/// When the watchdog sees dragging break, the entries since the last passing check go into
/// an incident report.
final class Journal {
  static let shared = Journal()

  let directory: URL
  private let logURL: URL
  private var entries: [(date: Date, text: String)] = []
  private var knownTaps: Set<String> = []
  private var tapsSeeded = false
  private let stamp: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f
  }()

  private init() {
    directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DragWatch", isDirectory: true)
    logURL = directory.appendingPathComponent("journal.log")
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    if let size = (try? FileManager.default.attributesOfItem(atPath: logURL.path))?[.size] as? Int, size > 2_000_000 {
      let old = directory.appendingPathComponent("journal.old.log")
      try? FileManager.default.removeItem(at: old)
      try? FileManager.default.moveItem(at: logURL, to: old)
    }
  }

  func note(_ text: String) {
    let now = Date()
    entries.append((now, text))
    if entries.count > 4000 { entries.removeFirst(entries.count - 4000) }
    let line = "\(stamp.string(from: now))  \(text)\n"
    guard let data = line.data(using: .utf8) else { return }
    if let handle = try? FileHandle(forWritingTo: logURL) {
      defer { try? handle.close() }
      _ = try? handle.seekToEnd()
      try? handle.write(contentsOf: data)
    } else {
      try? data.write(to: logURL)
    }
  }

  func startObserving() {
    let ws = NSWorkspace.shared.notificationCenter
    func appName(_ n: Notification) -> String {
      let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      return "\(app?.localizedName ?? "?") (\(app?.bundleIdentifier ?? "no bundle id"))"
    }
    ws.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in self?.note("app launched: \(appName(n))") }
    ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in self?.note("app quit: \(appName(n))") }
    ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.note("system going to sleep") }
    ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.note("system woke") }
    ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.note("displays went to sleep") }
    ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.note("displays woke") }
    ws.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.note("login session switched out") }
    ws.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.note("login session switched in") }
    ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.note("active Space changed") }

    let dist = DistributedNotificationCenter.default()
    dist.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in self?.note("screen locked") }
    dist.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in self?.note("screen unlocked") }
    dist.addObserver(forName: Notification.Name("com.apple.screensaver.didstart"), object: nil, queue: .main) { [weak self] _ in self?.note("screen saver started") }
    dist.addObserver(forName: Notification.Name("com.apple.screensaver.didstop"), object: nil, queue: .main) { [weak self] _ in self?.note("screen saver stopped") }

    NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
      self?.note("display configuration changed: \(Journal.describeDisplays())")
    }
  }

  // MARK: Event taps

  private static func tapDescriptions() -> [String] {
    var count: UInt32 = 0
    CGGetEventTapList(0, nil, &count)
    guard count > 0 else { return [] }
    var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
    CGGetEventTapList(count, &taps, &count)
    return taps.prefix(Int(count)).map { t in
      let name = NSRunningApplication(processIdentifier: t.tappingProcess)?.localizedName ?? "pid \(t.tappingProcess)"
      let kind = t.options == .defaultTap ? "can modify events" : "listen-only"
      return "\(name): \(kind), \(t.enabled ? "enabled" : "disabled"), mask 0x\(String(t.eventsOfInterest, radix: 16))"
    }
  }

  /// Logs event taps that appeared or disappeared since the last call.
  func noteTapChanges() {
    let now = Set(Journal.tapDescriptions())
    if tapsSeeded {
      for added in now.subtracting(knownTaps).sorted() { note("event tap appeared: \(added)") }
      for removed in knownTaps.subtracting(now).sorted() { note("event tap went away: \(removed)") }
    }
    knownTaps = now
    tapsSeeded = true
  }

  // MARK: Incident reports

  private static func describeDisplays() -> String {
    NSScreen.screens.map { "\($0.localizedName) \(Int($0.frame.width))x\(Int($0.frame.height))" }.joined(separator: ", ")
  }

  /// Writes a report covering the window in which dragging broke. Returns the file's URL.
  @discardableResult
  func writeIncident(lastPassed: Date?, firstFailed: Date) -> URL? {
    let nameStamp = DateFormatter()
    nameStamp.dateFormat = "yyyyMMdd-HHmmss"
    let url = directory.appendingPathComponent("incident-\(nameStamp.string(from: firstFailed)).txt")

    var out: [String] = []
    out.append("DragWatch incident report")
    out.append("=========================")
    out.append("")
    out.append("macOS refused an app-initiated window drag (the call Chrome, Electron apps and other")
    out.append("custom-title-bar apps use). Windows with standard title bars are usually unaffected.")
    out.append("")
    out.append("Last check that passed : \(lastPassed.map { stamp.string(from: $0) } ?? "none since DragWatch started")")
    out.append("First check that failed: \(stamp.string(from: firstFailed))")
    out.append("")
    out.append("Whatever broke it happened between those two times.")
    out.append("")

    let contextStart = (lastPassed ?? firstFailed).addingTimeInterval(-600)
    out.append("What happened in that window (plus the 10 minutes before it)")
    out.append("-------------------------------------------------------------")
    let relevant = entries.filter { $0.date >= contextStart && $0.date <= firstFailed }
    if relevant.isEmpty { out.append("(nothing recorded)") }
    for e in relevant {
      let marker = (lastPassed != nil && e.date >= lastPassed!) ? ">>" : "  "
      out.append("\(marker) \(stamp.string(from: e.date))  \(e.text)")
    }
    out.append("")
    out.append("Lines marked >> fall inside the window.")
    out.append("")

    out.append("Snapshot at the time of failure")
    out.append("-------------------------------")
    out.append("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
    out.append(String(format: "Uptime: %.1f hours", ProcessInfo.processInfo.systemUptime / 3600))
    out.append("Displays: \(Journal.describeDisplays())")
    out.append("Frontmost app: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
    out.append("")
    out.append("Event taps:")
    let taps = Journal.tapDescriptions()
    out.append(contentsOf: taps.isEmpty ? ["  (none)"] : taps.map { "  \($0)" })
    out.append("")
    out.append("Running apps (most recently launched first):")
    let apps = NSWorkspace.shared.runningApplications
      .filter { $0.activationPolicy != .prohibited }
      .sorted { ($0.launchDate ?? .distantPast) > ($1.launchDate ?? .distantPast) }
    for app in apps {
      let launched = app.launchDate.map { stamp.string(from: $0) } ?? "launch time unknown"
      out.append("  \(launched)  \(app.localizedName ?? "?") (\(app.bundleIdentifier ?? "no bundle id"))")
    }
    out.append("")

    do {
      try out.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
      return url
    } catch {
      note("could not write incident report: \(error.localizedDescription)")
      return nil
    }
  }
}
