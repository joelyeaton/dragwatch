import AppKit
import Sparkle

/// Software updates, through Sparkle.
///
/// DragWatch has no Dock icon and is usually in the background, so an update found by a
/// scheduled check is announced quietly (a menu item and a notification) rather than by a
/// window appearing over whatever the person is doing. Sparkle calls these "gentle reminders".
final class Updater: NSObject, SPUStandardUserDriverDelegate {
  private var controller: SPUStandardUpdaterController!
  /// The version of an update that is waiting for the person's attention, if any.
  private(set) var pendingVersion: String?
  /// Called on the main thread when `pendingVersion` changes.
  var onChange: (() -> Void)?

  override init() {
    super.init()
    controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
  }

  var automaticChecks: Bool {
    get { controller.updater.automaticallyChecksForUpdates }
    set { controller.updater.automaticallyChecksForUpdates = newValue }
  }

  /// Shows Sparkle's update window: a fresh check, or the update that is already waiting.
  func checkForUpdates() {
    NSApp.activate(ignoringOtherApps: true)
    controller.checkForUpdates(nil)
  }

  // MARK: SPUStandardUserDriverDelegate

  var supportsGentleScheduledUpdateReminders: Bool { true }

  func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
    // Just after launch, let Sparkle show its window. Any other time, we announce it quietly.
    immediateFocus
  }

  func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
    guard !handleShowingUpdate else { return }
    pendingVersion = update.displayVersionString
    onChange?()
    Notifier.shared.post(title: "DragWatch \(update.displayVersionString) is available",
                         body: "Choose Update from the DragWatch menu to install it.", alertIfOff: false)
  }

  func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { clearPending() }

  func standardUserDriverWillFinishUpdateSession() { clearPending() }

  private func clearPending() {
    guard pendingVersion != nil else { return }
    pendingVersion = nil
    onChange?()
  }
}
