import AppKit
import SwiftUI

@MainActor
final class WorkStatusController: ObservableObject {
    @Published private(set) var status: CodexWorkStatus
    @Published private(set) var isStatusLightVisible: Bool

    private let store = CodexWorkStatusStore.defaultStore()
    private let syncInterval: TimeInterval = 3
    private let hiddenKey = "workStatusPanelHidden"
    private var isSyncing = false
    private var lastSyncAt = Date.distantPast
    private var syncProcess: Process?
    private var timer: Timer?
    private var panelController: WorkStatusPanelController?

    private var syncScriptURL: URL? {
        Bundle.main.url(forResource: "codex-status-sync", withExtension: "command")
    }

    init() {
        status = store.load()
        isStatusLightVisible = !UserDefaults.standard.bool(forKey: hiddenKey)
    }

    func start() {
        loadStatus()
        if isStatusLightVisible {
            showStatusLight()
        }
    }

    func reload() {
        guard isStatusLightVisible else {
            loadStatus()
            return
        }

        syncFromSessionLogsIfNeeded()
        loadStatus()
    }

    private func loadStatus() {
        let loaded = store.load()
        if loaded != status {
            status = loaded
        }
    }

    func showStatusLight() {
        UserDefaults.standard.set(false, forKey: hiddenKey)
        isStatusLightVisible = true
        ensurePanelController().show()
        startMonitoring()
        reload()
    }

    func hideStatusLight() {
        UserDefaults.standard.set(true, forKey: hiddenKey)
        isStatusLightVisible = false
        panelController?.hide()
        stopMonitoring()
    }

    func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    private func ensurePanelController() -> WorkStatusPanelController {
        if let panelController {
            return panelController
        }

        let panelController = WorkStatusPanelController(statusController: self)
        self.panelController = panelController
        return panelController
    }

    private func startMonitoring() {
        guard timer == nil else {
            return
        }

        lastSyncAt = Date.distantPast
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.reload()
            }
        }
    }

    private func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }

    private func syncFromSessionLogsIfNeeded() {
        guard isStatusLightVisible else {
            return
        }

        let now = Date()
        guard now.timeIntervalSince(lastSyncAt) >= syncInterval else {
            return
        }
        guard !isSyncing else {
            return
        }
        guard let syncScriptURL, FileManager.default.fileExists(atPath: syncScriptURL.path) else {
            return
        }

        lastSyncAt = now
        isSyncing = true

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [syncScriptURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self else {
                    return
                }

                self.isSyncing = false
                self.syncProcess = nil
                self.loadStatus()
            }
        }

        do {
            syncProcess = process
            try process.run()
        } catch {
            isSyncing = false
            syncProcess = nil
        }
    }
}

@MainActor
private final class WorkStatusPanelController: NSObject, NSWindowDelegate {
    private let frameKey = "workStatusPanelFrame"
    private let panelSize = NSSize(width: 82, height: 34)
    private let statusController: WorkStatusController
    private var panel: NSPanel?

    init(statusController: WorkStatusController) {
        self.statusController = statusController
    }

    func show() {
        let panel = ensurePanel()
        moveIntoVisibleArea(panel)
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    func windowDidMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else {
            return
        }

        UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: frameKey)
    }

    private func ensurePanel() -> NSPanel {
        if let panel {
            return panel
        }

        let panel = NSPanel(
            contentRect: defaultFrame(),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        panel.contentView = NSHostingView(
            rootView: WorkStatusFloatingView(controller: statusController)
        )
        panel.delegate = self
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        restoreFrame(for: panel)

        self.panel = panel
        return panel
    }

    private func defaultFrame() -> NSRect {
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        return NSRect(
            x: screenFrame.maxX - panelSize.width - 18,
            y: screenFrame.maxY - panelSize.height - 18,
            width: panelSize.width,
            height: panelSize.height
        )
    }

    private func restoreFrame(for panel: NSPanel) {
        if let storedFrame = UserDefaults.standard.string(forKey: frameKey) {
            let frame = NSRectFromString(storedFrame)
            if let visibleFrame = normalizedVisibleFrame(from: frame) {
                panel.setFrame(visibleFrame, display: false)
                return
            }
        }

        panel.setFrame(defaultFrame(), display: false)
    }

    private func moveIntoVisibleArea(_ panel: NSPanel) {
        let frame = panel.frame
        if let visibleFrame = normalizedVisibleFrame(from: frame), visibleFrame != frame {
            panel.setFrame(visibleFrame, display: false)
        }
    }

    private func normalizedVisibleFrame(from frame: NSRect) -> NSRect? {
        guard frame.width > 0, frame.height > 0 else {
            return nil
        }

        let sizedFrame = NSRect(
            x: frame.origin.x,
            y: frame.origin.y,
            width: panelSize.width,
            height: panelSize.height
        )
        let screenFrame = targetScreenFrame(for: sizedFrame)
        let margin: CGFloat = 8
        let minX = screenFrame.minX + margin
        let maxX = max(minX, screenFrame.maxX - panelSize.width - margin)
        let minY = screenFrame.minY + margin
        let maxY = max(minY, screenFrame.maxY - panelSize.height - margin)

        return NSRect(
            x: min(max(sizedFrame.origin.x, minX), maxX),
            y: min(max(sizedFrame.origin.y, minY), maxY),
            width: panelSize.width,
            height: panelSize.height
        )
    }

    private func targetScreenFrame(for frame: NSRect) -> NSRect {
        if let containingScreen = NSScreen.screens.first(where: { $0.visibleFrame.contains(frame.center) }) {
            return containingScreen.visibleFrame
        }

        let screenWithMostOverlap = NSScreen.screens.max { lhs, rhs in
            lhs.visibleFrame.intersection(frame).area < rhs.visibleFrame.intersection(frame).area
        }

        if let screenWithMostOverlap, screenWithMostOverlap.visibleFrame.intersects(frame) {
            return screenWithMostOverlap.visibleFrame
        }

        return NSScreen.main?.visibleFrame ?? defaultScreenFrame
    }

    private var defaultScreenFrame: NSRect {
        NSRect(x: 0, y: 0, width: 1280, height: 800)
    }
}

private extension NSRect {
    var center: NSPoint {
        NSPoint(x: midX, y: midY)
    }

    var area: CGFloat {
        guard width > 0, height > 0 else {
            return 0
        }

        return width * height
    }
}

private struct WorkStatusFloatingView: View {
    @ObservedObject var controller: WorkStatusController
    @State private var isHovering = false

    var body: some View {
        ZStack {
            Capsule()
                .fill(.regularMaterial)
                .overlay(
                    Capsule()
                        .strokeBorder(.primary.opacity(0.08), lineWidth: 1)
                )

            HStack(spacing: 9) {
                statusLight(.green)
                statusLight(.yellow)
                statusLight(.red)
            }

            HStack {
                Spacer()
                Button {
                    controller.hideStatusLight()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .symbolRenderingMode(.hierarchical)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("隐藏状态灯")
                .opacity(isHovering ? 0.85 : 0)
                .padding(.trailing, 6)
            }
        }
        .frame(width: 82, height: 34)
        .contentShape(Capsule())
        .onHover { hovering in
            isHovering = hovering
        }
        .help(helpText)
    }

    private func statusLight(_ light: CodexWorkLight) -> some View {
        let isActive = controller.status.light == light
        let color = color(for: light)

        return Circle()
            .fill(color.opacity(isActive ? 1 : 0.18))
            .frame(width: 10, height: 10)
            .shadow(color: isActive ? color.opacity(0.55) : .clear, radius: 4)
            .accessibilityLabel(accessibilityLabel(for: light))
    }

    private var helpText: String {
        "\(controller.status.message) · \(updatedTime)"
    }

    private var updatedTime: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: controller.status.updatedAt)
    }

    private func color(for light: CodexWorkLight) -> Color {
        switch light {
        case .green:
            return .green
        case .yellow:
            return .yellow
        case .red:
            return .red
        }
    }

    private func accessibilityLabel(for light: CodexWorkLight) -> String {
        switch light {
        case .green:
            return "空闲或已完成"
        case .yellow:
            return "正在工作"
        case .red:
            return "需要处理"
        }
    }
}
