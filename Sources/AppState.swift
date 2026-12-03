import SwiftUI

/// What the windows can ask the app to do.
protocol AppActions: AnyObject {
  func requestAccessibility()
  func setRescue(_ on: Bool)
  func setRescueKeys(_ index: Int)
  func setWatchdog(_ on: Bool)
  func setInterval(_ seconds: Int)
  func setLoginItem(_ on: Bool)
  func checkNow(notify: Bool)
  func showReports()
  func openNotificationSettings()
  func setAutomaticUpdates(_ on: Bool)
  func checkForUpdates()
}

/// A snapshot of the app for the welcome and settings windows. The app delegate owns the
/// real state and copies it here; the windows change things through `actions`.
final class AppState: ObservableObject {
  static let intervals: [(label: String, seconds: Int)] = [
    ("5 minutes", 300), ("15 minutes", 900), ("1 hour", 3600), ("4 hours", 14400),
  ]

  @Published var accessibilityGranted = false
  @Published var rescueEnabled = true
  @Published var rescueKeys = 0  // index into RescueDrag.presets
  @Published var watchEnabled = false
  @Published var interval = 3600
  @Published var openAtLogin = false
  @Published var notificationsOff = false
  @Published var dragState: DragState = .unknown
  @Published var lastChecked: Date?
  @Published var checking = false
  @Published var automaticUpdates = true
  @Published var version = ""

  weak var actions: AppActions?

  var rescueShort: String { RescueDrag.presets[min(rescueKeys, RescueDrag.presets.count - 1)].short }

  /// Assigns only when the value differs, so an unchanged snapshot does not redraw the windows.
  func set<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<AppState, T>, _ value: T) {
    if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
  }

  var rescueBinding: Binding<Bool> { Binding(get: { self.rescueEnabled }, set: { self.actions?.setRescue($0) }) }
  var rescueKeysBinding: Binding<Int> { Binding(get: { self.rescueKeys }, set: { self.actions?.setRescueKeys($0) }) }
  var watchBinding: Binding<Bool> { Binding(get: { self.watchEnabled }, set: { self.actions?.setWatchdog($0) }) }
  var intervalBinding: Binding<Int> { Binding(get: { self.interval }, set: { self.actions?.setInterval($0) }) }
  var updatesBinding: Binding<Bool> { Binding(get: { self.automaticUpdates }, set: { self.actions?.setAutomaticUpdates($0) }) }
  var loginBinding: Binding<Bool> { Binding(get: { self.openAtLogin }, set: { self.actions?.setLoginItem($0) }) }
}

/// "just now", "12 min ago", "3 hr ago".
func agoText(_ date: Date?) -> String {
  guard let date else { return "not yet" }
  let s = Int(Date().timeIntervalSince(date))
  if s < 90 { return "just now" }
  if s < 5400 { return "\(s / 60) min ago" }
  return "\(s / 3600) hr ago"
}

/// The standard round "?" button.
struct HelpButton: NSViewRepresentable {
  let action: () -> Void

  func makeNSView(context: Context) -> NSButton {
    let button = NSButton(title: "", target: context.coordinator, action: #selector(Coordinator.clicked))
    button.bezelStyle = .helpButton
    button.setAccessibilityLabel("Help")
    return button
  }

  func updateNSView(_ nsView: NSButton, context: Context) { context.coordinator.action = action }
  func makeCoordinator() -> Coordinator { Coordinator(action: action) }

  final class Coordinator: NSObject {
    var action: () -> Void
    init(action: @escaping () -> Void) { self.action = action }
    @objc func clicked() { action() }
  }
}
