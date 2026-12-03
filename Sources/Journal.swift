import AppKit

/// A running record of things that might knock window dragging over: apps launching and
/// quitting, sleep and wake, screen lock, display changes, Space changes, and new event taps.
/// When the watchdog sees dragging break, the entries since the last passing check go into
/// an incident report.
///
/// The record is only kept while Drag check is on (`startObserving` / `stopObserving`). With
/// it off, the log holds nothing but DragWatch's own start-up and error notes.
/// Log lines older than two weeks are removed. Incident reports are kept until deleted.
final class Journal {
  static let shared = Journal()

  let directory: URL
  private let logURL: URL
  private var entries: [(date: Date, text: String)] = []
  private var knownTaps: Set<String> = []
  private var tapsSeeded = false
  private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
  /// How long a line stays in the log.
  static let retention: TimeInterval = 14 * 24 * 3600
  private var lastPrune: Date?
  private var lastDisplays = ""
  var isObserving: Bool { !observers.isEmpty }
  private let stamp: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f
  }()

  private init() {
    directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DragWatch", isDirectory: true)
    logURL = directory.appendingPathComponent("journal.log")
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    // An earlier version rotated the log into this file; it is no longer written.
    try? FileManager.default.removeItem(at: directory.appendingPathComponent("journal.old.log"))
    pruneIfDue()
  }

  /// Once a day, drops log lines older than the retention period.
  func pruneIfDue(now: Date = Date()) {
    if let last = lastPrune, now.timeIntervalSince(last) < 24 * 3600 { return }
    lastPrune = now
    let cutoff = now.addingTimeInterval(-Journal.retention)
    entries.removeAll { $0.date < cutoff }
    guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return }
    // Every line starts with a "yyyy-MM-dd HH:mm:ss" stamp, which sorts as text.
    let cutoffStamp = stamp.string(from: cutoff)
    let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
    let kept = lines.filter { $0.prefix(cutoffStamp.count) >= cutoffStamp }
    guard kept.count != lines.count else { return }
    let out = kept.isEmpty ? "" : kept.joined(separator: "\n") + "\n"
    try? out.write(to: logURL, atomically: true, encoding: .utf8)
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
    guard observers.isEmpty else { return }
    func appName(_ n: Notification) -> String {
      let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      return "\(app?.localizedName ?? "?") (\(app?.bundleIdentifier ?? "no bundle id"))"
    }
    func watch(_ center: NotificationCenter, _ name: Notification.Name, _ text: @escaping (Notification) -> String) {
      let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in self?.note(text(n)) }
      observers.append((center, token))
    }

    let ws = NSWorkspace.shared.notificationCenter
    watch(ws, NSWorkspace.didLaunchApplicationNotification) { "app launched: \(appName($0))" }
    watch(ws, NSWorkspace.didTerminateApplicationNotification) { "app quit: \(appName($0))" }
    watch(ws, NSWorkspace.willSleepNotification) { _ in "system going to sleep" }
    watch(ws, NSWorkspace.didWakeNotification) { _ in "system woke" }
    watch(ws, NSWorkspace.screensDidSleepNotification) { _ in "displays went to sleep" }
    watch(ws, NSWorkspace.screensDidWakeNotification) { _ in "displays woke" }
    watch(ws, NSWorkspace.sessionDidResignActiveNotification) { _ in "login session switched out" }
    watch(ws, NSWorkspace.sessionDidBecomeActiveNotification) { _ in "login session switched in" }
    watch(ws, NSWorkspace.activeSpaceDidChangeNotification) { _ in "active Space changed" }

    let dist = DistributedNotificationCenter.default()
    watch(dist, Notification.Name("com.apple.screenIsLocked")) { _ in "screen locked" }
    watch(dist, Notification.Name("com.apple.screenIsUnlocked")) { _ in "screen unlocked" }
    watch(dist, Notification.Name("com.apple.screensaver.didstart")) { _ in "screen saver started" }
    watch(dist, Notification.Name("com.apple.screensaver.didstop")) { _ in "screen saver stopped" }

    // macOS posts this for more than real changes (it arrives when some apps launch), so
    // it is only written down when the displays are actually different.
    lastDisplays = Journal.describeDisplays()
    let token = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
      guard let self else { return }
      let now = Journal.describeDisplays()
      guard now != self.lastDisplays else { return }
      self.lastDisplays = now
      self.note("display configuration changed: \(now)")
    }
    observers.append((NotificationCenter.default, token))
    note("Drag check on: recording app launches, sleep and wake, and display changes")
  }

  /// Stops recording. What is already in the log stays there.
  func stopObserving() {
    guard !observers.isEmpty else { return }
    for o in observers { o.center.removeObserver(o.token) }
    observers.removeAll()
    knownTaps = []
    tapsSeeded = false
    note("Drag check off: recording stopped")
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

  /// Taps as tracked for the running log: other apps only, and without the on/off state,
  /// which many apps flip all day (DragWatch flips its own on every rescue drag).
  private static func tapIdentities() -> Set<String> {
    var count: UInt32 = 0
    CGGetEventTapList(0, nil, &count)
    guard count > 0 else { return [] }
    var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
    CGGetEventTapList(count, &taps, &count)
    let me = getpid()
    return Set(taps.prefix(Int(count)).filter { $0.tappingProcess != me }.map { t in
      let name = NSRunningApplication(processIdentifier: t.tappingProcess)?.localizedName ?? "pid \(t.tappingProcess)"
      let kind = t.options == .defaultTap ? "can modify events" : "listen-only"
      return "\(name): \(kind), mask 0x\(String(t.eventsOfInterest, radix: 16))"
    })
  }

  /// Logs event taps that appeared or disappeared since the last call.
  func noteTapChanges() {
    let now = Journal.tapIdentities()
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
    out.append("Before you share this file: it lists the apps that were running on this Mac and when")
    out.append("each one was opened or quit. Read it through, and remove anything you would rather")
    out.append("keep to yourself.")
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
