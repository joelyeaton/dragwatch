import AppKit
import SwiftUI

/// First-run sheet: what DragWatch does in three lines, the two optional switches, and the
/// Accessibility grant. The longer explanations sit behind the info and help buttons.
private struct WelcomeView: View {
  @ObservedObject var state: AppState
  let close: () -> Void
  @State private var showWhy = false

  var body: some View {
    VStack(spacing: 0) {
      Image(nsImage: NSApp.applicationIconImage)
        .resizable()
        .frame(width: 88, height: 88)
      Text("Welcome to DragWatch")
        .font(.system(size: 26, weight: .bold))
        .padding(.top, 10)
      Text("Move any window, even when macOS won’t.")
        .font(.system(size: 14))
        .foregroundStyle(.secondary)
        .padding(.top, 4)

      VStack(alignment: .leading, spacing: 22) {
        FeatureRow(symbol: "arrow.up.and.down.and.arrow.left.and.right", title: "Rescue drag",
                   text: "Hold \(state.rescueShort) and drag anywhere on a window.") { EmptyView() }
        FeatureRow(symbol: "bell.badge", title: "Drag check",
                   text: "Tells you when dragging breaks.",
                   info: "About once an hour, when you pause, a small square appears near the bottom-left corner of the screen and the pointer jumps to it and back. It takes under a second.\n\nIf dragging has broken, you get a notification and a report of what happened on your Mac beforehand. To write that report, DragWatch keeps a log of app launches, sleep and wake while Drag check is on. The log stays on your Mac and lines older than two weeks are removed. A report lists the apps that were running, so read it before you share it.") {
          Toggle("Drag check", isOn: state.watchBinding).labelsHidden().toggleStyle(.switch)
        }
        FeatureRow(symbol: "menubar.rectangle", title: "Open at login",
                   text: "DragWatch waits in the menu bar.") {
          Toggle("Open at login", isOn: state.loginBinding).labelsHidden().toggleStyle(.switch)
        }
      }
      .padding(.top, 32)
      .padding(.horizontal, 8)

      Button(action: primaryAction) {
        Text(state.accessibilityGranted ? "Get Started" : "Continue")
          .frame(width: 180)
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.large)
      .keyboardShortcut(.defaultAction)
      .padding(.top, 34)

      Group {
        if state.accessibilityGranted {
          Label("Accessibility access is on", systemImage: "checkmark.circle.fill")
        } else {
          Text("Next, allow Accessibility access so DragWatch can move windows. It never sees what you type.")
        }
      }
      .font(.system(size: 11))
      .foregroundStyle(.secondary)
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
      .frame(width: 300, height: 30, alignment: .top)
      .padding(.top, 12)
    }
    .padding(.horizontal, 44)
    .padding(.top, 14)
    .padding(.bottom, 18)
    .frame(width: 460)
    .overlay(alignment: .bottomLeading) {
      HelpButton { showWhy = true }
        .popover(isPresented: $showWhy, arrowEdge: .bottom) {
          VStack(alignment: .leading, spacing: 8) {
            Text("Why windows get stuck").font(.headline)
            Text("Chrome, Slack and most Electron apps draw their own title bars and ask macOS to move the window. Now and then macOS stops honouring those requests, and the windows stay put until you log out.\n\nDragWatch moves them a different way, so you can keep working.")
              .fixedSize(horizontal: false, vertical: true)
          }
          .font(.system(size: 12))
          .padding(16)
          .frame(width: 300)
        }
        .padding(16)
    }
  }

  private func primaryAction() {
    if state.accessibilityGranted { close() } else { state.actions?.requestAccessibility() }
  }
}

private struct FeatureRow<Accessory: View>: View {
  let symbol: String
  let title: String
  let text: String
  var info: String?
  @ViewBuilder let accessory: () -> Accessory
  @State private var showInfo = false

  var body: some View {
    HStack(alignment: .center, spacing: 14) {
      Image(systemName: symbol)
        .font(.system(size: 25))
        .foregroundStyle(Color.accentColor)
        .frame(width: 40)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 5) {
          Text(title).font(.system(size: 13, weight: .semibold))
          if let info {
            Button { showInfo = true } label: { Image(systemName: "info.circle") }
              .buttonStyle(.plain)
              .foregroundStyle(.secondary)
              .help("How the check works")
              .popover(isPresented: $showInfo, arrowEdge: .trailing) {
                Text(info)
                  .font(.system(size: 12))
                  .fixedSize(horizontal: false, vertical: true)
                  .padding(16)
                  .frame(width: 290)
              }
          }
        }
        Text(text)
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 12)
      accessory()
    }
  }
}

final class WelcomeWindowController: NSObject, NSWindowDelegate {
  private let state: AppState
  private var window: NSWindow?

  init(state: AppState) { self.state = state }

  var isVisible: Bool { window?.isVisible ?? false }

  func show() {
    if window == nil {
      let host = NSHostingController(rootView: WelcomeView(state: state) { [weak self] in self?.window?.close() })
      let w = NSWindow(contentViewController: host)
      w.styleMask = [.titled, .closable, .fullSizeContentView]
      w.title = "Welcome to DragWatch"
      w.titleVisibility = .hidden
      w.titlebarAppearsTransparent = true
      w.isMovableByWindowBackground = true
      w.standardWindowButton(.miniaturizeButton)?.isHidden = true
      w.standardWindowButton(.zoomButton)?.isHidden = true
      w.isReleasedWhenClosed = false
      w.delegate = self
      w.setContentSize(host.view.fittingSize)
      w.center()
      window = w
    }
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }

  func windowWillClose(_ notification: Notification) { window = nil }
}
