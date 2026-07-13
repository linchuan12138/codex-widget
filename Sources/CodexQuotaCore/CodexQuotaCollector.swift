import Foundation

public struct CodexQuotaCollector: Sendable {
    public var scanner: RolloutLogScanner
    public var eventCache: RolloutParsedEventCache?

    public init(scanner: RolloutLogScanner = RolloutLogScanner(), eventCache: RolloutParsedEventCache? = nil) {
        self.scanner = scanner
        self.eventCache = eventCache
    }

    public func collect(from codexRoot: URL, now: Date = Date(), calendar: Calendar = .current) -> QuotaSnapshot {
        let rootPath = codexRoot.standardizedFileURL.path
        let snapshotRootPath = Self.sanitizedRootPath(codexRoot)
        guard FileManager.default.fileExists(atPath: rootPath) else {
            return .error("找不到 Codex 数据目录", now: now, rootPath: snapshotRootPath)
        }

        let files = scanner.rolloutFiles(in: codexRoot, now: now)
        eventCache?.retainOnly(paths: Set(files.map { $0.standardizedFileURL.path }))
        var events: [RolloutTokenEvent] = []
        var seen = Set<String>()

        for file in files {
            let parsedEvents = eventCache?.events(for: file) ?? RolloutLogParser.parseFile(at: file)
            let sessionIdentifier = Self.sessionIdentifier(for: file)
            for parsedEvent in parsedEvents {
                var event = parsedEvent
                event.sessionIdentifier = event.sessionIdentifier ?? sessionIdentifier
                guard seen.insert(event.duplicateKey).inserted else {
                    continue
                }
                events.append(event)
            }
        }

        return QuotaSnapshotBuilder.build(
            events: events,
            rootPath: snapshotRootPath,
            scannedFileCount: files.count,
            now: now,
            calendar: calendar
        )
    }

    private static func sessionIdentifier(for url: URL) -> String? {
        let filename = url.deletingPathExtension().lastPathComponent
        guard filename.count >= 36 else {
            return nil
        }

        let candidate = String(filename.suffix(36))
        return UUID(uuidString: candidate)?.uuidString.lowercased()
    }

    private static func sanitizedRootPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        let homePath = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        if path == homePath {
            return "~"
        }
        if path.hasPrefix(homePath + "/") {
            return "~" + path.dropFirst(homePath.count)
        }
        return url.lastPathComponent
    }
}

enum QuotaSnapshotBuilder {
    static func build(
        events: [RolloutTokenEvent],
        rootPath: String,
        scannedFileCount: Int,
        now: Date,
        calendar: Calendar
    ) -> QuotaSnapshot {
        guard !events.isEmpty else {
            return QuotaSnapshot(
                updatedAt: now,
                status: .empty,
                limits: QuotaLimit.defaultLimits(),
                trend: DailyTokenUsage.emptyLastFiveDays(now: now, calendar: calendar),
                dailyAverageTokens: 0,
                source: SnapshotSource(rootPath: rootPath, scannedFileCount: scannedFileCount, parsedEventCount: 0, latestEventAt: nil),
                message: "运行 Codex 后会显示额度数据"
            )
        }

        let sortedEvents = events.sorted { $0.timestamp < $1.timestamp }
        let latestEventAt = sortedEvents.last?.timestamp
        let latestRateLimitEvent = latestCodexRateLimitEvent(in: sortedEvents)
        let trend = buildTrend(from: events, now: now, calendar: calendar)
        let dailyAverage = trend.isEmpty ? 0 : trend.reduce(0) { $0 + $1.tokens } / trend.count
        let limits = buildLimits(from: latestRateLimitEvent)
        let message = limits.allSatisfy { $0.usedPercent == nil } ? "已找到 token 历史，但暂无额度窗口数据" : nil

        return QuotaSnapshot(
            updatedAt: now,
            status: .ready,
            limits: limits,
            trend: trend,
            dailyAverageTokens: dailyAverage,
            source: SnapshotSource(rootPath: rootPath, scannedFileCount: scannedFileCount, parsedEventCount: events.count, latestEventAt: latestEventAt),
            message: message
        )
    }

    private static func latestCodexRateLimitEvent(in sortedEvents: [RolloutTokenEvent]) -> RolloutTokenEvent? {
        let rateLimitEvents = sortedEvents.filter { $0.primary != nil || $0.secondary != nil }
        return rateLimitEvents.last { $0.limitID == "codex" }
            ?? rateLimitEvents.last { $0.limitID == nil }
            ?? rateLimitEvents.last
    }

    private static func buildLimits(from event: RolloutTokenEvent?) -> [QuotaLimit] {
        guard let event else {
            return QuotaLimit.defaultLimits()
        }

        let windows = [event.primary, event.secondary].compactMap { $0 }
        let fiveHourWindow = windows.last { (4 * 60)...(6 * 60) ~= $0.windowMinutes }
        let weeklyWindow = windows.last { (6 * 24 * 60)...(8 * 24 * 60) ~= $0.windowMinutes }

        // Codex may expose only one active window. Classify by duration instead
        // of assuming primary is always five hours and secondary is always weekly.
        if fiveHourWindow != nil || weeklyWindow != nil {
            return [
                QuotaLimit(
                    id: "primary",
                    label: "5小时",
                    usedPercent: fiveHourWindow?.usedPercent,
                    resetsAt: fiveHourWindow?.resetsAt,
                    windowMinutes: 300
                ),
                QuotaLimit(
                    id: "secondary",
                    label: "周限额",
                    usedPercent: weeklyWindow?.usedPercent,
                    resetsAt: weeklyWindow?.resetsAt,
                    windowMinutes: 10_080
                )
            ]
        }

        // Preserve compatibility with older log formats that omitted known durations.
        return [
            QuotaLimit(
                id: "primary",
                label: "5小时",
                usedPercent: event.primary?.usedPercent,
                resetsAt: event.primary?.resetsAt,
                windowMinutes: event.primary?.windowMinutes ?? 300
            ),
            QuotaLimit(
                id: "secondary",
                label: "周限额",
                usedPercent: event.secondary?.usedPercent,
                resetsAt: event.secondary?.resetsAt,
                windowMinutes: event.secondary?.windowMinutes ?? 10_080
            )
        ]
    }

    private static func buildTrend(from events: [RolloutTokenEvent], now: Date, calendar: Calendar) -> [DailyTokenUsage] {
        let dayStarts = TrendCalendar.lastFiveCompletedDayStarts(now: now, calendar: calendar)
        guard let firstDay = dayStarts.first, let lastDay = dayStarts.last else {
            return []
        }

        var eventsByDay = Dictionary(uniqueKeysWithValues: dayStarts.map {
            (TrendCalendar.dayKey(for: $0, calendar: calendar), [RolloutTokenEvent]())
        })

        for event in events {
            let dayStart = calendar.startOfDay(for: event.timestamp)
            guard dayStart >= firstDay, dayStart <= lastDay else {
                continue
            }
            let key = TrendCalendar.dayKey(for: dayStart, calendar: calendar)
            eventsByDay[key, default: []].append(event)
        }

        return dayStarts.map { dayStart in
            let key = TrendCalendar.dayKey(for: dayStart, calendar: calendar)
            let tokens = trendEvents(from: eventsByDay[key, default: []])
                .reduce(0) { $0 + $1.lastTotalTokens }
            return DailyTokenUsage(
                dayKey: key,
                label: TrendCalendar.shortLabel(for: dayStart, calendar: calendar),
                tokens: tokens
            )
        }
    }

    private static func trendEvents(from events: [RolloutTokenEvent]) -> [RolloutTokenEvent] {
        let usageEvents = events.filter { $0.lastTotalTokens > 0 }
        let primaryQuotaEvents = usageEvents.filter { $0.limitID == "codex" }
        if !primaryQuotaEvents.isEmpty {
            return primaryQuotaEvents
        }

        let legacyEvents = usageEvents.filter { $0.limitID == nil }
        return legacyEvents.isEmpty ? usageEvents : legacyEvents
    }
}
