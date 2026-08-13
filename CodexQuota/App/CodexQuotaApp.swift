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
            MenuBarStatusLabel(controller: appDelegate.refreshController)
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

private struct MenuBarStatusLabel: View {
    @ObservedObject var controller: QuotaRefreshController

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "gauge.medium")
            Text(controller.snapshot.menuBarQuotaText)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .help("Codex 剩余额度 \(controller.snapshot.menuBarQuotaText)")
        .accessibilityLabel("Codex 剩余额度 \(controller.snapshot.menuBarQuotaText)")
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

    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.contains(where: { $0.scheme == "codexquota" && $0.host == "refresh" }) else {
            return
        }

        Task { @MainActor [refreshController] in
            await refreshController.refresh()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Task { @MainActor [refreshController] in
            await refreshController.refresh()
        }
        return false
    }
}
