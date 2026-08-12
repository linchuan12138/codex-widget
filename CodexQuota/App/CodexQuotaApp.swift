import AppKit
import SwiftUI

@main
struct CodexQuotaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
                .environmentObject(appDelegate.refreshController)
                .environmentObject(appDelegate.workStatusController)
                .frame(width: 320)
        } label: {
            Label("Codex", systemImage: "gauge.medium")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(appDelegate.refreshController)
                .environmentObject(appDelegate.workStatusController)
                .frame(width: 420)
                .padding(20)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let refreshController = QuotaRefreshController()
    let workStatusController = WorkStatusController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        workStatusController.start()
    }
}
