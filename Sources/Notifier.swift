import AppKit
import UserNotifications

/// Posts system notifications under DragWatch's own name. Clicking a notification that
/// carries a file path opens that file (used for incident reports).
///
/// If notifications are turned off for DragWatch, messages are shown in a small alert
/// window instead, so a detected break is never silent.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
  static let shared = Notifier()
  private var activated = false
  private var loggedFailure = false

  /// True when notifications are switched off for DragWatch in System Settings.
  /// Last known value; call `refreshStatus` to update it.
  private(set) var denied = false

  private var center: UNUserNotificationCenter {
    let c = UNUserNotificationCenter.current()
    if !activated {
      c.delegate = self
      activated = true
    }
    return c
  }

  /// Re-reads the notification setting, then calls `done` on the main thread.
  func refreshStatus(_ done: (() -> Void)? = nil) {
    center.getNotificationSettings { settings in
      DispatchQueue.main.async {
        self.denied = settings.authorizationStatus == .denied
        done?()
      }
    }
  }

  /// Asks for permission to show notifications. Safe to call repeatedly: macOS only asks once.
  func requestAuthorization() {
    center.requestAuthorization(options: [.alert, .sound]) { granted, error in
      DispatchQueue.main.async {
        if let error, !granted, !self.loggedFailure {
          self.loggedFailure = true
          Journal.shared.note("notifications are not available: \(error.localizedDescription)")
        }
        if granted { self.loggedFailure = false }
        self.refreshStatus()
      }
    }
  }

  func openSettings() {
    let id = Bundle.main.bundleIdentifier ?? ""
    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
      NSWorkspace.shared.open(url)
    }
  }

  /// `alertIfOff`: when notifications are off, show an alert window instead (for things
  /// the person must not miss). Pass false for news that can wait.
  func post(title: String, body: String, fileToOpen: URL? = nil, alertIfOff: Bool = true) {
    center.getNotificationSettings { settings in
      let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
      guard allowed else {
        DispatchQueue.main.async {
          self.denied = settings.authorizationStatus == .denied
          if alertIfOff { self.showAlert(title: title, body: body, fileToOpen: fileToOpen) }
        }
        return
      }
      let content = UNMutableNotificationContent()
      content.title = title
      content.body = body
      content.sound = .default
      if let fileToOpen { content.userInfo = ["path": fileToOpen.path] }
      self.center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { error in
        guard let error else { return }
        DispatchQueue.main.async {
          Journal.shared.note("could not post notification: \(error.localizedDescription)")
          if alertIfOff { self.showAlert(title: title, body: body, fileToOpen: fileToOpen) }
        }
      }
    }
  }

  /// The fallback when notifications are off.
  private func showAlert(title: String, body: String, fileToOpen: URL?) {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = body
    alert.addButton(withTitle: "OK")
    if fileToOpen != nil { alert.addButton(withTitle: "Open Report") }
    NSApp.activate(ignoringOtherApps: true)
    if alert.runModal() == .alertSecondButtonReturn, let fileToOpen { NSWorkspace.shared.open(fileToOpen) }
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                              withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler([.banner, .sound])
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                              withCompletionHandler completionHandler: @escaping () -> Void) {
    if let path = response.notification.request.content.userInfo["path"] as? String {
      NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }
    completionHandler()
  }
}
