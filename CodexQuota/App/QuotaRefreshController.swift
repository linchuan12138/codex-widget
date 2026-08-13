import AppKit
import Foundation
import OSLog
import WidgetKit

@MainActor
final class QuotaRefreshController: ObservableObject {
    @Published private(set) var snapshot: QuotaSnapshot
    @Published private(set) var codexFolderURL: URL
    @Published private(set) var isRefreshing = false
    @Published var launchAtLoginEnabled: Bool

    private let folderAccess = FolderAccessManager()
    private let collector = CodexQuotaCollector(eventCache: RolloutParsedEventCache())
    private let accountUsageClient = CodexAccountUsageClient()
    private let activityScanner = RolloutLogScanner()
    private let store = QuotaSnapshotStore.defaultStore()
    private let logger = Logger(subsystem: "com.guohuaz.CodexQuota", category: "Refresh")
    private let widgetKind = "CodexQuotaWidget"
    private let activeRefreshInterval: TimeInterval = 5 * 60
    private let idleRefreshInterval: TimeInterval = 30 * 60
    private let activeEventWindow: TimeInterval = 5 * 60
    private let accountUsageActiveRefreshInterval: TimeInterval = 60
    private let accountUsageIdleRefreshInterval: TimeInterval = 5 * 60
    private let watcherDebounceSeconds: Duration = .seconds(5)
    private let watcherMinimumRefreshInterval: TimeInterval = 30
    private var timer: Timer?
    private var watchers: [FolderWatcher] = []
    private var watchedDirectoryPaths = Set<String>()
    private var pendingRefreshTask: Task<Void, Never>?
    private var lastAccountUsageAttemptAt: Date?
    private var lastAccountUsageEventAt: Date?

    init() {
        let loadedSnapshot = try? store.load().markingStaleIfNeeded()
        snapshot = loadedSnapshot ?? .placeholder()
        codexFolderURL = folderAccess.resolvedCodexFolder()
        launchAtLoginEnabled = LaunchAtLoginManager.isEnabled
        if snapshot.source.generatedBy == CodexAccountUsageConstants.generatedBy {
            lastAccountUsageAttemptAt = snapshot.updatedAt
            lastAccountUsageEventAt = snapshot.source.latestEventAt
        }
        start()
    }

    func start() {
        guard timer == nil else {
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            Task { @MainActor in
                self?.logger.info("Initial refresh requested")
                await self?.refresh()
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: activeRefreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshIfNeeded()
            }
        }
        rebuildWatchers()
    }

    func refreshIfNeeded(now: Date = Date()) async {
        guard shouldRunScheduledRefresh(now: now) else {
            logger.debug("Skipped scheduled refresh while Codex logs are idle")
            return
        }

        await refresh()
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let url = codexFolderURL
        let accessGranted = folderAccess.startAccessing(url)
        defer {
            if accessGranted {
                folderAccess.stopAccessing(url)
            }
        }

        let collector = collector
        let now = Date()
        let collected = await Task.detached(priority: .utility) {
            collector.collect(from: url, now: now)
        }.value
        let enrichedSnapshot = await applyingAccountUsageTrend(to: collected, now: now)
        let stableSnapshot = enrichedSnapshot.preservingStableValues(from: snapshot, now: now)
        logger.info("Collected snapshot status=\(collected.status.rawValue, privacy: .public) stableStatus=\(stableSnapshot.status.rawValue, privacy: .public) files=\(collected.source.scannedFileCount) events=\(collected.source.parsedEventCount)")

        do {
            try store.save(stableSnapshot)
            snapshot = stableSnapshot.markingStaleIfNeeded()
            reloadWidgetTimelines()
            logger.info("Saved snapshot and reloaded widget timelines")
        } catch {
            if snapshot.hasDisplayableQuotaData {
                snapshot = snapshot.markingStaleIfNeeded()
            } else {
                snapshot = .error("无法写入共享快照：\(error.localizedDescription)", rootPath: url.path)
            }
            logger.error("Failed to save snapshot: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func reloadWidgetTimelines() {
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
    }

    private func applyingAccountUsageTrend(to collected: QuotaSnapshot, now: Date) async -> QuotaSnapshot {
        let previousHasAccountUsage = snapshot.source.generatedBy == CodexAccountUsageConstants.generatedBy
        guard shouldRefreshAccountUsage(for: collected, now: now) else {
            return previousHasAccountUsage
                ? collected.replacingTrend(
                    with: snapshot.trend,
                    generatedBy: CodexAccountUsageConstants.generatedBy
                )
                : collected
        }

        lastAccountUsageAttemptAt = now
        let client = accountUsageClient
        do {
            let usage = try await Task.detached(priority: .utility) {
                try client.fetch()
            }.value
            let canonicalTrend = usage.fiveCompletedDayTrend(now: now)
            if usage.dailyUsageBuckets.isEmpty,
               (snapshot.trend.contains { $0.tokens > 0 } || collected.trend.contains { $0.tokens > 0 }) {
                throw CodexAccountUsageError.invalidResponse
            }

            lastAccountUsageEventAt = collected.source.latestEventAt
            let previous = previousHasAccountUsage ? snapshot : nil
            let updated = collected.replacingTrend(
                with: canonicalTrend,
                generatedBy: CodexAccountUsageConstants.generatedBy,
                preservingNondecreasingValuesFrom: previous
            )
            logger.info("Applied Codex account token usage with \(usage.dailyUsageBuckets.count) daily buckets")
            return updated
        } catch {
            logger.warning("Codex account usage unavailable; retaining safe trend fallback: \(error.localizedDescription, privacy: .public)")
            return previousHasAccountUsage
                ? collected.replacingTrend(
                    with: retainedAccountUsageTrend(now: now),
                    generatedBy: CodexAccountUsageConstants.generatedBy
                )
                : collected
        }
    }

    private func shouldRefreshAccountUsage(for collected: QuotaSnapshot, now: Date) -> Bool {
        let expectedDayKeys = TrendCalendar.lastFiveCompletedDayStarts(now: now).map {
            TrendCalendar.dayKey(for: $0)
        }
        if snapshot.trend.map(\.dayKey) != expectedDayKeys {
            return true
        }

        guard let lastAttemptAt = lastAccountUsageAttemptAt else {
            return true
        }

        let elapsed = now.timeIntervalSince(lastAttemptAt)
        if elapsed >= accountUsageIdleRefreshInterval {
            return true
        }

        guard elapsed >= accountUsageActiveRefreshInterval,
              let latestEventAt = collected.source.latestEventAt
        else {
            return false
        }

        guard let lastEventAt = lastAccountUsageEventAt else {
            return true
        }
        return latestEventAt > lastEventAt
    }

    private func retainedAccountUsageTrend(now: Date) -> [DailyTokenUsage] {
        let tokensByDay = snapshot.trend.reduce(into: [String: Int]()) { values, point in
            values[point.dayKey] = max(values[point.dayKey, default: 0], point.tokens)
        }
        return TrendCalendar.lastFiveCompletedDayStarts(now: now).map { dayStart in
            let key = TrendCalendar.dayKey(for: dayStart)
            return DailyTokenUsage(
                dayKey: key,
                label: TrendCalendar.shortLabel(for: dayStart),
                tokens: tokensByDay[key, default: 0]
            )
        }
    }

    private func shouldRunScheduledRefresh(now: Date) -> Bool {
        switch snapshot.status {
        case .empty, .error:
            return true
        case .ready, .stale:
            break
        }

        if let latestEventAt = snapshot.source.latestEventAt,
           now.timeIntervalSince(latestEventAt) <= activeEventWindow {
            return true
        }

        if hasRolloutLogChanges(since: snapshot.updatedAt, now: now) {
            return true
        }

        return now.timeIntervalSince(snapshot.updatedAt) >= idleRefreshInterval
    }

    private func hasRolloutLogChanges(since date: Date, now: Date) -> Bool {
        let url = codexFolderURL
        let accessGranted = folderAccess.startAccessing(url)
        defer {
            if accessGranted {
                folderAccess.stopAccessing(url)
            }
        }

        return activityScanner.rolloutFiles(in: url, now: now).contains { file in
            guard let modifiedAt = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
                return false
            }

            return modifiedAt > date
        }
    }

    func chooseCodexFolder() {
        guard let selectedURL = folderAccess.chooseCodexFolder(currentURL: codexFolderURL) else {
            return
        }
        codexFolderURL = selectedURL
        pendingRefreshTask?.cancel()
        pendingRefreshTask = nil
        rebuildWatchers()
        Task {
            await refresh()
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLoginManager.setEnabled(enabled)
            launchAtLoginEnabled = LaunchAtLoginManager.isEnabled
        } catch {
            launchAtLoginEnabled = LaunchAtLoginManager.isEnabled
            snapshot = .error("无法更新开机启动：\(error.localizedDescription)", rootPath: codexFolderURL.path)
        }
    }

    func revealSnapshotInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([store.snapshotURL])
    }

    private func rebuildWatchers() {
        let urls = watchedDirectories()
        let paths = Set(urls.map { $0.standardizedFileURL.path })
        guard paths != watchedDirectoryPaths else {
            return
        }

        watchers.removeAll()
        watchedDirectoryPaths = paths
        for url in urls {
            if let watcher = FolderWatcher(url: url, onChange: { [weak self] in
                Task { @MainActor in
                    self?.scheduleRefreshSoon()
                }
            }) {
                watchers.append(watcher)
            }
        }
    }

    private func watchedDirectories() -> [URL] {
        let sessions = codexFolderURL.appendingPathComponent("sessions", isDirectory: true)
        let archived = codexFolderURL.appendingPathComponent("archived_sessions", isDirectory: true)
        var urls: [URL] = []
        var seen = Set<String>()

        func appendDirectory(_ url: URL) {
            guard FileManager.default.fileExists(atPath: url.path) else {
                return
            }
            let path = url.standardizedFileURL.path
            guard seen.insert(path).inserted else {
                return
            }
            urls.append(url)
        }

        [codexFolderURL, sessions, archived].forEach(appendDirectory)

        if let enumerator = FileManager.default.enumerator(
            at: sessions,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let directoryURL as URL in enumerator {
                guard (try? directoryURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                    continue
                }
                appendDirectory(directoryURL)
            }
        }

        return urls
    }

    private func scheduleRefreshSoon() {
        guard pendingRefreshTask == nil else {
            return
        }

        let elapsed = Date().timeIntervalSince(snapshot.updatedAt)
        let throttleSeconds = max(0, watcherMinimumRefreshInterval - elapsed)
        let delay = max(watcherDebounceSeconds, .milliseconds(Int64((throttleSeconds * 1_000).rounded(.up))))
        pendingRefreshTask = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                self?.pendingRefreshTask = nil
                return
            }

            guard let self, !Task.isCancelled else {
                return
            }
            self.rebuildWatchers()
            await self.refresh()
            self.pendingRefreshTask = nil
        }
    }
}
