import AppKit
import SwiftUI

private struct SettingsView: View {
  @ObservedObject var state: AppState

  var body: some View {
    Form {
      Section {
        Toggle("Rescue drag", isOn: state.rescueBinding)
        Picker("Hold", selection: state.rescueKeysBinding) {
          ForEach(Array(RescueDrag.presets.enumerated()), id: \.offset) { index, preset in
            Text("\(preset.short)  \(preset.label)").tag(index)
          }
        }
        .disabled(!state.rescueEnabled)
      } footer: {
        footer("Hold the keys and drag anywhere on a window to move it.")
      }

      Section {
        Toggle("Drag check", isOn: state.watchBinding)
        Picker("Check every", selection: state.intervalBinding) {
          ForEach(AppState.intervals, id: \.seconds) { item in
            Text(item.label).tag(item.seconds)
          }
        }
        .disabled(!state.watchEnabled)
        LabeledContent("Window dragging") {
          HStack(spacing: 10) {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
              Text(statusText).foregroundStyle(state.dragState == .broken ? Color.red : Color.secondary)
            }
            Button("Check Now") { state.actions?.checkNow(notify: false) }
              .disabled(state.checking || !state.accessibilityGranted)
          }
        }
        if state.watchEnabled && state.notificationsOff {
          LabeledContent {
            Button("Turn On…") { state.actions?.openNotificationSettings() }
          } label: {
            Label("Notifications are off", systemImage: "bell.slash")
          }
        }
      } footer: {
        footer("When you pause, a small square appears near the bottom-left corner of the screen and the pointer jumps to it and back. If dragging has broken, you get a notification and a report. While this is on, DragWatch logs app launches, sleep and wake for that report. The log stays on this Mac.")
      }

      Section {
        Toggle("Open at login", isOn: state.loginBinding)
        LabeledContent("Accessibility access") {
          if state.accessibilityGranted {
            Text("On").foregroundStyle(.secondary)
          } else {
            Button("Allow…") { state.actions?.requestAccessibility() }
          }
        }
        LabeledContent("Reports") {
          Button("Show in Finder") { state.actions?.showReports() }
        }
      }

      Section {
        Toggle("Check for updates automatically", isOn: state.updatesBinding)
        LabeledContent("Version \(state.version)") {
          Button("Check for Updates…") { state.actions?.checkForUpdates() }
        }
      }
    }
    .formStyle(.grouped)
    .frame(width: 460)
    .fixedSize(horizontal: false, vertical: true)
  }

  private var statusText: String {
    switch state.dragState {
    case .working: return "Working, checked \(agoText(state.lastChecked))"
    case .broken: return "Broken. Log out to reset."
    case .unknown: return state.checking ? "Checking…" : "Not checked yet"
    }
  }

  private func footer(_ text: String) -> some View {
    Text(text)
      .font(.system(size: 11))
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

final class SettingsWindowController: NSObject, NSWindowDelegate {
  private let state: AppState
  private var window: NSWindow?

  init(state: AppState) { self.state = state }

  var isVisible: Bool { window?.isVisible ?? false }

  func show() {
    if window == nil {
      let host = NSHostingController(rootView: SettingsView(state: state))
      let w = NSWindow(contentViewController: host)
      w.styleMask = [.titled, .closable]
      w.title = "DragWatch Settings"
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
