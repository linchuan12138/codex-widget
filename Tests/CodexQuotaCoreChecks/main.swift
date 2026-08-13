import Foundation
import CodexQuotaCore

enum CheckFailure: Error, CustomStringConvertible {
    case failed(String)

    var description: String {
        switch self {
        case .failed(let message):
            return message
        }
    }
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else {
        throw CheckFailure.failed(message)
    }
}

func require<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else {
        throw CheckFailure.failed(message)
    }
    return value
}

@main
struct CodexQuotaCoreChecks {
    static func main() throws {
        let checks = CodexQuotaCoreChecks()
        try checks.parseTokenCountLineWithRateLimits()
        try checks.collectorBuildsFiveDayTrendAndDeduplicatesArchivedCopy()
        try checks.collectorKeepsIdenticalEventsFromDifferentSessions()
        try checks.collectorPrefersCodexRateLimitOverModelSpecificLimit()
        try checks.collectorClassifiesWeeklyOnlyWindowByDuration()
        try checks.collectorRestoresFiveHourWindowWhenItReturns()
        try checks.collectorTrendUsesPrimaryQuotaChannelWithFallbacks()
        try checks.collectorMapsRateLimitWindowsByDuration()
        try checks.collectorHandlesMissingRateLimitData()
        try checks.parserHandlesPayloadRateLimitsWithNullInfo()
        try checks.collectorIgnoresMalformedLinesAndReportsEmptyData()
        try checks.accountUsageBuildsCanonicalFiveDayTrend()
        try checks.completedTrendExcludesCurrentDay()
        try checks.accountUsageTrendDoesNotRegressOnTransientResponse()
        try checks.snapshotPreservesPreviousValuesWhenRefreshIsUnreliable()
        try checks.snapshotAcceptsQuotaResetAfterPreviousWindowExpired()
        try checks.snapshotPreservesOnlySuspiciousLimit()
        try checks.snapshotFormatsMenuBarQuotaText()
        try checks.scannerKeepsRecentHistoryFromLongRunningSessions()
        try checks.parsedEventCacheHandlesPartialAppendsAndFileReplacement()
        try checks.resetLabelUsesTimeTodayAndDateForLaterDay()
        try checks.snapshotStoreWritesAndLoadsMirrorURLs()
        try checks.workStatusMapsStatesToLights()
        try checks.workStatusStoreFallsBackToIdleAndPersistsStatus()
        print("CodexQuotaCoreChecks passed")
    }

    func parseTokenCountLineWithRateLimits() throws {
        let line = try tokenLine(
            timestamp: "2026-06-13T04:31:44.529Z",
            lastTotal: 25_314,
            cumulativeTotal: 25_314,
            primaryUsed: 21,
            secondaryUsed: 9
        )

        let event = try require(RolloutLogParser.parseLine(line), "expected token_count event")
        try check(event.lastTotalTokens == 25_314, "last token count mismatch")
        try check(event.cumulativeTotalTokens == 25_314, "cumulative token count mismatch")
        try check(event.primary?.usedPercent == 21, "primary used percent mismatch")
        try check(event.primary?.windowMinutes == 300, "primary window mismatch")
        try check(event.primary?.resetsAt == Date(timeIntervalSince1970: 1_781_334_127), "primary reset mismatch")
        try check(event.secondary?.usedPercent == 9, "secondary used percent mismatch")
        try check(event.secondary?.windowMinutes == 10_080, "secondary window mismatch")
    }

    func collectorBuildsFiveDayTrendAndDeduplicatesArchivedCopy() throws {
        let root = try makeTemporaryCodexRoot()
        let filename = "rollout-2026-06-09T08-00-00-11111111-1111-1111-1111-111111111111.jsonl"
        let active = try tokenLine(timestamp: "2026-06-09T08:00:00.000Z", lastTotal: 100, cumulativeTotal: 100)
            + "\n"
            + (try tokenLine(timestamp: "2026-06-10T08:00:00.000Z", lastTotal: 200, cumulativeTotal: 300))
            + "\n"
            + (try tokenLine(
                timestamp: "2026-06-13T08:00:00.000Z",
                lastTotal: 300,
                cumulativeTotal: 600,
                primaryUsed: 42,
                secondaryUsed: 11
            ))
        try writeFile(root: root, path: "sessions/2026/06/13/\(filename)", contents: active)

        let duplicate = try tokenLine(timestamp: "2026-06-10T08:00:00.000Z", lastTotal: 200, cumulativeTotal: 300)
        try writeFile(root: root, path: "archived_sessions/\(filename)", contents: duplicate)

        let snapshot = CodexQuotaCollector().collect(from: root, now: date("2026-06-13T12:00:00.000Z"), calendar: utcCalendar)

        try check(snapshot.status == .ready, "snapshot should be ready")
        try check(snapshot.source.rootPath == root.lastPathComponent, "snapshot source should not expose an absolute user path")
        try check(snapshot.source.scannedFileCount == 2, "scanned file count mismatch")
        try check(snapshot.source.parsedEventCount == 3, "parsed event count mismatch")
        try check(snapshot.limits[0].label == "5小时", "primary label mismatch")
        try check(snapshot.limits[0].remainingPercent == 58, "primary remaining mismatch")
        try check(snapshot.limits[1].label == "周限额", "secondary label mismatch")
        try check(snapshot.limits[1].remainingPercent == 89, "secondary remaining mismatch")
        try check(snapshot.trend.map(\.dayKey) == [
            "2026-06-08",
            "2026-06-09",
            "2026-06-10",
            "2026-06-11",
            "2026-06-12"
        ], "trend day keys mismatch")
        try check(snapshot.trend.map(\.tokens) == [0, 100, 200, 0, 0], "trend token buckets mismatch")
        try check(snapshot.dailyAverageTokens == 60, "daily average mismatch")
    }

    func collectorKeepsIdenticalEventsFromDifferentSessions() throws {
        let root = try makeTemporaryCodexRoot()
        let event = try tokenLine(
            timestamp: "2026-06-13T08:00:00.000Z",
            lastTotal: 100,
            cumulativeTotal: 100,
            primaryUsed: 42,
            secondaryUsed: 11
        )

        try writeFile(
            root: root,
            path: "sessions/2026/06/13/rollout-2026-06-13T08-00-00-11111111-1111-1111-1111-111111111111.jsonl",
            contents: event
        )
        try writeFile(
            root: root,
            path: "sessions/2026/06/13/rollout-2026-06-13T08-00-00-22222222-2222-2222-2222-222222222222.jsonl",
            contents: event
        )

        let snapshot = CodexQuotaCollector().collect(
            from: root,
            now: date("2026-06-14T12:00:00.000Z"),
            calendar: utcCalendar
        )

        try check(snapshot.source.parsedEventCount == 2, "distinct sessions should keep identical token events")
        try check(snapshot.trend.last?.tokens == 200, "distinct session token usage should be additive")
    }

    func collectorPrefersCodexRateLimitOverModelSpecificLimit() throws {
        let root = try makeTemporaryCodexRoot()
        let timestamp = "2026-06-13T08:00:00.000Z"
        let contents = try tokenLine(
            timestamp: timestamp,
            lastTotal: 300,
            cumulativeTotal: 600,
            primaryUsed: 0,
            secondaryUsed: 0,
            limitID: "codex_bengalfox"
        )
            + "\n"
            + (try tokenLine(
                timestamp: timestamp,
                lastTotal: 300,
                cumulativeTotal: 600,
                primaryUsed: 42,
                secondaryUsed: 11,
                limitID: "codex"
            ))

        try writeFile(root: root, path: "sessions/2026/06/13/rollout-current.jsonl", contents: contents)

        let snapshot = CodexQuotaCollector().collect(from: root, now: date("2026-06-14T12:00:00.000Z"), calendar: utcCalendar)

        try check(snapshot.status == .ready, "snapshot should be ready")
        try check(snapshot.source.parsedEventCount == 2, "rate limits with different ids should not deduplicate")
        try check(snapshot.limits[0].remainingPercent == 58, "collector should prefer codex primary rate limit")
        try check(snapshot.limits[1].remainingPercent == 89, "collector should prefer codex secondary rate limit")
        try check(snapshot.trend.last?.tokens == 300, "trend should use the primary codex quota channel")
    }

    func collectorClassifiesWeeklyOnlyWindowByDuration() throws {
        let root = try makeTemporaryCodexRoot()
        let contents = try tokenLine(
            timestamp: "2026-07-13T08:00:00.000Z",
            lastTotal: 300,
            cumulativeTotal: 600,
            primaryUsed: 50,
            primaryWindowMinutes: 10_080
        )
        try writeFile(root: root, path: "sessions/2026/07/13/rollout-current.jsonl", contents: contents)

        let snapshot = CodexQuotaCollector().collect(
            from: root,
            now: date("2026-07-13T12:00:00.000Z"),
            calendar: utcCalendar
        )

        try check(snapshot.limits[0].remainingPercent == nil, "missing five-hour window should stay empty")
        try check(snapshot.limits[0].resetsAt == nil, "missing five-hour window should not reuse weekly reset")
        try check(snapshot.limits[1].remainingPercent == 50, "weekly-only primary window should map to weekly quota")
        try check(snapshot.limits[1].resetsAt == Date(timeIntervalSince1970: 1_781_334_127), "weekly reset should follow its source window")
    }

    func collectorRestoresFiveHourWindowWhenItReturns() throws {
        let root = try makeTemporaryCodexRoot()
        let weeklyOnly = try tokenLine(
            timestamp: "2026-07-13T08:00:00.000Z",
            lastTotal: 300,
            cumulativeTotal: 600,
            primaryUsed: 50,
            primaryWindowMinutes: 10_080
        )
        let bothWindows = try tokenLine(
            timestamp: "2026-07-13T09:00:00.000Z",
            lastTotal: 100,
            cumulativeTotal: 700,
            primaryUsed: 12,
            secondaryUsed: 51
        )
        try writeFile(
            root: root,
            path: "sessions/2026/07/13/rollout-current.jsonl",
            contents: weeklyOnly + "\n" + bothWindows
        )

        let snapshot = CodexQuotaCollector().collect(
            from: root,
            now: date("2026-07-13T12:00:00.000Z"),
            calendar: utcCalendar
        )

        try check(snapshot.limits[0].remainingPercent == 88, "restored five-hour window should appear automatically")
        try check(snapshot.limits[1].remainingPercent == 49, "weekly window should remain in the weekly row")
    }

    func collectorTrendUsesPrimaryQuotaChannelWithFallbacks() throws {
        let root = try makeTemporaryCodexRoot()
        let contents = try tokenLine(
            timestamp: "2026-06-09T08:00:00.000Z",
            lastTotal: 50,
            cumulativeTotal: 50,
            limitID: "codex"
        )
            + "\n"
            + (try tokenLine(
                timestamp: "2026-06-09T09:00:00.000Z",
                lastTotal: 120,
                cumulativeTotal: 170,
                limitID: "codex_bengalfox"
            ))
            + "\n"
            + (try tokenLine(
                timestamp: "2026-06-10T08:00:00.000Z",
                lastTotal: 40,
                cumulativeTotal: 210,
                limitID: "codex_bengalfox"
            ))
            + "\n"
            + (try tokenLine(
                timestamp: "2026-06-10T09:00:00.000Z",
                lastTotal: 20,
                cumulativeTotal: 230,
                limitID: "premium"
            ))
            + "\n"
            + (try tokenLine(
                timestamp: "2026-06-11T08:00:00.000Z",
                lastTotal: 70,
                cumulativeTotal: 300,
                includeRateLimits: false
            ))
            + "\n"
            + (try tokenLine(
                timestamp: "2026-06-11T09:00:00.000Z",
                lastTotal: 90,
                cumulativeTotal: 390,
                limitID: "codex_bengalfox"
            ))

        try writeFile(root: root, path: "sessions/2026/06/11/rollout-channels.jsonl", contents: contents)

        let snapshot = CodexQuotaCollector().collect(
            from: root,
            now: date("2026-06-13T12:00:00.000Z"),
            calendar: utcCalendar
        )

        try check(
            snapshot.trend.map(\.tokens) == [0, 50, 60, 70, 0],
            "trend should prefer codex, then legacy events, then other channels"
        )
        try check(snapshot.dailyAverageTokens == 36, "channel-filtered daily average mismatch")
    }

    func collectorMapsRateLimitWindowsByDuration() throws {
        let root = try makeTemporaryCodexRoot()
        let contents = try tokenLine(
            timestamp: "2026-06-13T08:00:00.000Z",
            lastTotal: 300,
            cumulativeTotal: 600,
            primaryUsed: 46,
            secondaryUsed: 11,
            primaryWindowMinutes: 10_080,
            secondaryWindowMinutes: 300
        )
        try writeFile(root: root, path: "sessions/2026/06/13/rollout-swapped.jsonl", contents: contents)

        let snapshot = CodexQuotaCollector().collect(from: root, now: date("2026-06-13T12:00:00.000Z"), calendar: utcCalendar)

        try check(snapshot.limits[0].label == "5小时", "first limit should remain five-hour label")
        try check(snapshot.limits[0].windowMinutes == 300, "five-hour limit should use 300-minute window")
        try check(snapshot.limits[0].remainingPercent == 89, "five-hour limit should come from 300-minute window")
        try check(snapshot.limits[1].label == "周限额", "second limit should remain weekly label")
        try check(snapshot.limits[1].windowMinutes == 10_080, "weekly limit should use 10080-minute window")
        try check(snapshot.limits[1].remainingPercent == 54, "weekly limit should come from 10080-minute window")
    }

    func collectorHandlesMissingRateLimitData() throws {
        let root = try makeTemporaryCodexRoot()
        try writeFile(
            root: root,
            path: "sessions/2026/06/13/rollout-no-rate.jsonl",
            contents: try tokenLine(timestamp: "2026-06-13T08:00:00.000Z", lastTotal: 123, cumulativeTotal: 123, includeRateLimits: false)
        )

        let snapshot = CodexQuotaCollector().collect(from: root, now: date("2026-06-14T12:00:00.000Z"), calendar: utcCalendar)

        try check(snapshot.status == .ready, "snapshot with token history should be ready")
        try check(snapshot.limits[0].usedPercent == nil, "missing rate limits should keep primary empty")
        try check(snapshot.trend.last?.tokens == 123, "trend should include token-only event")
        try check(snapshot.message == "已找到 token 历史，但暂无额度窗口数据", "missing rate limit message mismatch")
    }

    func parserHandlesPayloadRateLimitsWithNullInfo() throws {
        let root: [String: Any] = [
            "timestamp": "2026-06-13T02:30:03.157Z",
            "type": "event_msg",
            "payload": [
                "type": "token_count",
                "info": NSNull(),
                "rate_limits": [
                    "limit_id": "codex",
                    "primary": [
                        "used_percent": 2.0,
                        "window_minutes": 300,
                        "resets_at": 1_781_334_127
                    ],
                    "secondary": [
                        "used_percent": 6.0,
                        "window_minutes": 10_080,
                        "resets_at": 1_781_765_477
                    ]
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        let line = try require(String(data: data, encoding: .utf8), "expected UTF-8 token fixture")
        let event = try require(RolloutLogParser.parseLine(line), "expected payload rate limit event")

        try check(event.lastTotalTokens == 0, "null info should not add tokens")
        try check(event.primary?.usedPercent == 2, "payload primary rate limit mismatch")
        try check(event.secondary?.usedPercent == 6, "payload secondary rate limit mismatch")
    }

    func collectorIgnoresMalformedLinesAndReportsEmptyData() throws {
        let root = try makeTemporaryCodexRoot()
        try writeFile(root: root, path: "sessions/2026/06/13/rollout-bad.jsonl", contents: "{not json}\n\n[]")

        let snapshot = CodexQuotaCollector().collect(from: root, now: date("2026-06-13T12:00:00.000Z"), calendar: utcCalendar)

        try check(snapshot.status == .empty, "bad-only logs should be empty")
        try check(snapshot.source.scannedFileCount == 1, "bad-only scanned file count mismatch")
        try check(snapshot.source.parsedEventCount == 0, "bad-only parsed event count mismatch")
    }

    func accountUsageBuildsCanonicalFiveDayTrend() throws {
        let response = """
        {"id":2,"result":{"summary":{"lifetimeTokens":130000000},"dailyUsageBuckets":[{"startDate":"2026-07-07","tokens":10000000},{"startDate":"2026-07-08","tokens":20000000},{"startDate":"2026-07-09","tokens":70000000},{"startDate":"2026-07-10","tokens":30000000}]}}
        """
        let usage = try require(
            try CodexAccountUsage.parseRPCResponse(Data(response.utf8), requestID: 2),
            "expected account usage response"
        )
        let trend = usage.fiveCompletedDayTrend(
            now: date("2026-07-11T04:00:00.000Z"),
            calendar: utcCalendar
        )

        try check(trend.map(\.dayKey) == ["2026-07-06", "2026-07-07", "2026-07-08", "2026-07-09", "2026-07-10"], "account usage day keys mismatch")
        try check(trend.map(\.tokens) == [0, 10_000_000, 20_000_000, 70_000_000, 30_000_000], "canonical token buckets mismatch")
    }

    func completedTrendExcludesCurrentDay() throws {
        let usage = CodexAccountUsage(dailyUsageBuckets: [
            .init(startDate: "2026-07-10", tokens: 30_000_000),
            .init(startDate: "2026-07-11", tokens: 90_000_000)
        ])
        let trend = usage.fiveCompletedDayTrend(
            now: date("2026-07-11T12:00:00.000Z"),
            calendar: utcCalendar
        )

        try check(!trend.map(\.dayKey).contains("2026-07-11"), "completed trend must exclude today")
        try check(trend.last?.dayKey == "2026-07-10", "completed trend should end at yesterday")
        try check(trend.last?.tokens == 30_000_000, "yesterday token bucket mismatch")
    }

    func accountUsageTrendDoesNotRegressOnTransientResponse() throws {
        let previous = QuotaSnapshot(
            updatedAt: date("2026-07-11T04:00:00.000Z"),
            status: .ready,
            limits: QuotaLimit.defaultLimits(),
            trend: [
                DailyTokenUsage(dayKey: "2026-07-09", label: "07-09", tokens: 70_000_000),
                DailyTokenUsage(dayKey: "2026-07-10", label: "07-10", tokens: 30_000_000)
            ],
            dailyAverageTokens: 50_000_000,
            source: SnapshotSource(
                rootPath: "~/.codex",
                scannedFileCount: 10,
                parsedEventCount: 100,
                latestEventAt: date("2026-07-11T03:59:00.000Z"),
                generatedBy: CodexAccountUsageConstants.generatedBy
            )
        )
        let current = QuotaSnapshot.placeholder(now: date("2026-07-11T04:01:00.000Z"))
            .replacingTrend(
                with: [
                    DailyTokenUsage(dayKey: "2026-07-09", label: "07-09", tokens: 60_000_000),
                    DailyTokenUsage(dayKey: "2026-07-10", label: "07-10", tokens: 40_000_000)
                ],
                generatedBy: CodexAccountUsageConstants.generatedBy,
                preservingNondecreasingValuesFrom: previous
            )

        try check(current.trend.map(\.tokens) == [70_000_000, 40_000_000], "canonical trend should not regress")
        try check(current.dailyAverageTokens == 55_000_000, "canonical daily average should use stabilized values")
    }

    func snapshotPreservesPreviousValuesWhenRefreshIsUnreliable() throws {
        let previous = QuotaSnapshot(
            updatedAt: date("2026-06-13T08:00:00.000Z"),
            status: .ready,
            limits: [
                QuotaLimit(id: "primary", label: "5小时", usedPercent: 25, resetsAt: date("2026-06-13T12:15:34.000Z"), windowMinutes: 300),
                QuotaLimit(id: "secondary", label: "周限额", usedPercent: 24, resetsAt: date("2026-06-18T06:51:17.000Z"), windowMinutes: 10_080)
            ],
            trend: [
                DailyTokenUsage(dayKey: "2026-06-13", label: "06-13", tokens: 140_415_700)
            ],
            dailyAverageTokens: 140_415_700,
            source: SnapshotSource(rootPath: "~/.codex", scannedFileCount: 77, parsedEventCount: 12_962, latestEventAt: date("2026-06-13T07:54:49.000Z"))
        )

        let emptyRefresh = QuotaSnapshot.placeholder(now: date("2026-06-13T08:05:00.000Z"))
        let preservedEmpty = emptyRefresh.preservingStableValues(from: previous, now: date("2026-06-13T08:05:00.000Z"))
        try check(preservedEmpty.limits[0].remainingPercent == 75, "empty refresh should preserve previous primary quota")
        try check(preservedEmpty.dailyAverageTokens == 140_415_700, "empty refresh should preserve previous trend data")

        let suspiciousFullRefresh = QuotaSnapshot(
            updatedAt: date("2026-06-13T08:05:00.000Z"),
            status: .ready,
            limits: [
                QuotaLimit(id: "primary", label: "5小时", usedPercent: 0, resetsAt: date("2026-06-13T12:15:34.000Z"), windowMinutes: 300),
                QuotaLimit(id: "secondary", label: "周限额", usedPercent: 24, resetsAt: date("2026-06-18T06:51:17.000Z"), windowMinutes: 10_080)
            ],
            trend: [
                DailyTokenUsage(dayKey: "2026-06-13", label: "06-13", tokens: 140_500_000)
            ],
            dailyAverageTokens: 140_500_000,
            source: SnapshotSource(rootPath: "~/.codex", scannedFileCount: 78, parsedEventCount: 12_963, latestEventAt: date("2026-06-13T08:04:59.000Z"))
        )
        let preservedSuspicious = suspiciousFullRefresh.preservingStableValues(from: previous, now: date("2026-06-13T08:05:00.000Z"))
        try check(preservedSuspicious.limits[0].remainingPercent == 75, "suspicious full refresh should preserve previous primary quota")

        let genuineResetRefresh = QuotaSnapshot(
            updatedAt: date("2026-06-13T12:16:00.000Z"),
            status: .ready,
            limits: [
                QuotaLimit(id: "primary", label: "5小时", usedPercent: 0, resetsAt: date("2026-06-13T12:15:34.000Z"), windowMinutes: 300),
                QuotaLimit(id: "secondary", label: "周限额", usedPercent: 24, resetsAt: date("2026-06-18T06:51:17.000Z"), windowMinutes: 10_080)
            ],
            trend: [
                DailyTokenUsage(dayKey: "2026-06-13", label: "06-13", tokens: 140_500_000)
            ],
            dailyAverageTokens: 140_500_000,
            source: SnapshotSource(rootPath: "~/.codex", scannedFileCount: 78, parsedEventCount: 12_963, latestEventAt: date("2026-06-13T12:15:59.000Z"))
        )
        let acceptedGenuineReset = genuineResetRefresh.preservingStableValues(from: previous, now: date("2026-06-13T12:16:00.000Z"))
        try check(acceptedGenuineReset.limits[0].remainingPercent == 100, "real reset after reset time should show full remaining quota")
    }

    func snapshotFormatsMenuBarQuotaText() throws {
        let ready = QuotaSnapshot(
            updatedAt: date("2026-06-13T08:00:00.000Z"),
            status: .ready,
            limits: [
                QuotaLimit(id: "primary", label: "5小时", usedPercent: 24.5, resetsAt: nil, windowMinutes: 300),
                QuotaLimit(id: "secondary", label: "周限额", usedPercent: 10, resetsAt: nil, windowMinutes: 10_080)
            ],
            trend: [],
            dailyAverageTokens: 0,
            source: SnapshotSource(rootPath: "~/.codex", scannedFileCount: 1, parsedEventCount: 1, latestEventAt: nil)
        )
        try check(ready.menuBarQuotaText == "76%", "menu bar should show rounded primary remaining quota")

        let secondaryFallback = QuotaSnapshot(
            updatedAt: date("2026-06-13T08:00:00.000Z"),
            status: .ready,
            limits: [
                QuotaLimit(id: "primary", label: "5小时", usedPercent: nil, resetsAt: nil, windowMinutes: 300),
                QuotaLimit(id: "secondary", label: "周限额", usedPercent: 12, resetsAt: nil, windowMinutes: 10_080)
            ],
            trend: [],
            dailyAverageTokens: 0,
            source: SnapshotSource(rootPath: "~/.codex", scannedFileCount: 1, parsedEventCount: 1, latestEventAt: nil)
        )
        try check(secondaryFallback.menuBarQuotaText == "88%", "menu bar should fall back to another displayable limit")

        try check(QuotaSnapshot.placeholder(now: date("2026-06-13T08:00:00.000Z")).menuBarQuotaText == "--", "empty menu bar quota should be placeholder")
        try check(QuotaSnapshot.error("boom", now: date("2026-06-13T08:00:00.000Z")).menuBarQuotaText == "!", "error menu bar quota should show failure marker")
    }

    func snapshotAcceptsQuotaResetAfterPreviousWindowExpired() throws {
        let previous = QuotaSnapshot(
            updatedAt: date("2026-07-01T01:38:14.000Z"),
            status: .ready,
            limits: [
                QuotaLimit(id: "primary", label: "5小时", usedPercent: 7, resetsAt: date("2026-06-30T11:46:48.000Z"), windowMinutes: 300),
                QuotaLimit(id: "secondary", label: "周限额", usedPercent: 8, resetsAt: date("2026-07-07T01:45:18.000Z"), windowMinutes: 10_080)
            ],
            trend: [
                DailyTokenUsage(dayKey: "2026-07-01", label: "07-01", tokens: 24_000_000)
            ],
            dailyAverageTokens: 24_000_000,
            source: SnapshotSource(rootPath: "~/.codex", scannedFileCount: 27, parsedEventCount: 3_067, latestEventAt: date("2026-07-01T01:38:06.000Z"))
        )

        let current = QuotaSnapshot(
            updatedAt: date("2026-07-01T01:39:14.000Z"),
            status: .ready,
            limits: [
                QuotaLimit(id: "primary", label: "5小时", usedPercent: 0, resetsAt: date("2026-07-01T06:37:05.000Z"), windowMinutes: 300),
                QuotaLimit(id: "secondary", label: "周限额", usedPercent: 26, resetsAt: date("2026-07-07T01:45:18.000Z"), windowMinutes: 10_080)
            ],
            trend: [
                DailyTokenUsage(dayKey: "2026-07-01", label: "07-01", tokens: 25_000_000)
            ],
            dailyAverageTokens: 25_000_000,
            source: SnapshotSource(rootPath: "~/.codex", scannedFileCount: 28, parsedEventCount: 3_070, latestEventAt: date("2026-07-01T01:38:33.000Z"))
        )

        let stable = current.preservingStableValues(from: previous, now: date("2026-07-01T01:39:14.000Z"))
        try check(stable.limits[0].remainingPercent == 100, "expired previous window should accept new primary reset")
        try check(stable.limits[1].remainingPercent == 74, "expired previous window should accept current secondary quota")
        try check(stable.source.parsedEventCount == 3_070, "current source should be kept after real reset")
    }

    func snapshotPreservesOnlySuspiciousLimit() throws {
        let previous = QuotaSnapshot(
            updatedAt: date("2026-06-13T08:00:00.000Z"),
            status: .ready,
            limits: [
                QuotaLimit(id: "primary", label: "5小时", usedPercent: 25, resetsAt: date("2026-06-13T12:15:34.000Z"), windowMinutes: 300),
                QuotaLimit(id: "secondary", label: "周限额", usedPercent: 8, resetsAt: date("2026-06-18T06:51:17.000Z"), windowMinutes: 10_080)
            ],
            trend: [
                DailyTokenUsage(dayKey: "2026-06-13", label: "06-13", tokens: 140_415_700)
            ],
            dailyAverageTokens: 140_415_700,
            source: SnapshotSource(rootPath: "~/.codex", scannedFileCount: 77, parsedEventCount: 12_962, latestEventAt: date("2026-06-13T07:54:49.000Z"))
        )

        let current = QuotaSnapshot(
            updatedAt: date("2026-06-13T08:05:00.000Z"),
            status: .ready,
            limits: [
                QuotaLimit(id: "primary", label: "5小时", usedPercent: 0, resetsAt: date("2026-06-13T12:15:34.000Z"), windowMinutes: 300),
                QuotaLimit(id: "secondary", label: "周限额", usedPercent: 26, resetsAt: date("2026-06-18T06:51:17.000Z"), windowMinutes: 10_080)
            ],
            trend: [
                DailyTokenUsage(dayKey: "2026-06-13", label: "06-13", tokens: 140_500_000)
            ],
            dailyAverageTokens: 140_500_000,
            source: SnapshotSource(rootPath: "~/.codex", scannedFileCount: 78, parsedEventCount: 12_963, latestEventAt: date("2026-06-13T08:04:59.000Z"))
        )

        let stable = current.preservingStableValues(from: previous, now: date("2026-06-13T08:05:00.000Z"))
        try check(stable.limits[0].remainingPercent == 75, "suspicious primary reset should preserve only primary")
        try check(stable.limits[1].remainingPercent == 74, "non-suspicious secondary should keep current quota")
        try check(stable.dailyAverageTokens == 140_500_000, "current trend should not be rolled back by one suspicious limit")
    }

    func scannerKeepsRecentHistoryFromLongRunningSessions() throws {
        let root = try makeTemporaryCodexRoot()
        let now = date("2026-06-13T12:00:00.000Z")
        let recentHistoryModifiedAt = date("2026-06-10T10:59:00.000Z")
        let staleModifiedAt = date("2026-06-05T11:59:00.000Z")

        try writeFile(root: root, path: "sessions/2026/06/13/rollout-current.jsonl", contents: "{}")
        try writeFile(root: root, path: "sessions/2026/05/10/rollout-2026-05-10T08-00-00-recent.jsonl", contents: "{}")
        try setModificationDate(root: root, path: "sessions/2026/05/10/rollout-2026-05-10T08-00-00-recent.jsonl", date: recentHistoryModifiedAt)
        try writeFile(root: root, path: "sessions/2026/05/10/rollout-2026-05-10T08-00-00-stale.jsonl", contents: "{}")
        try setModificationDate(root: root, path: "sessions/2026/05/10/rollout-2026-05-10T08-00-00-stale.jsonl", date: staleModifiedAt)
        try writeFile(root: root, path: "archived_sessions/rollout-archived.jsonl", contents: "{}")

        let files = RolloutLogScanner().rolloutFiles(in: root, now: now)
        let paths = files.map(\.path)

        try check(paths.contains { $0.contains("sessions/2026/06/13/rollout-current.jsonl") }, "recent session rollout should be included")
        try check(paths.contains { $0.contains("sessions/2026/05/10/rollout-2026-05-10T08-00-00-recent.jsonl") }, "long-running session with recent trend history should be included")
        try check(paths.contains { $0.contains("archived_sessions/rollout-archived.jsonl") }, "undated recent archived rollout should use mtime fallback")
        try check(!paths.contains { $0.contains("rollout-2026-05-10T08-00-00-stale.jsonl") }, "stale old rollout should be skipped")
    }

    func parsedEventCacheHandlesPartialAppendsAndFileReplacement() throws {
        let root = try makeTemporaryCodexRoot()
        let path = "sessions/2026/06/13/rollout-cache.jsonl"
        let url = root.appendingPathComponent(path)
        let first = try tokenLine(timestamp: "2026-06-13T08:00:00.000Z", lastTotal: 100, cumulativeTotal: 100)
        let second = try tokenLine(timestamp: "2026-06-13T09:00:00.000Z", lastTotal: 200, cumulativeTotal: 300)
        let replacement = try tokenLine(timestamp: "2026-06-13T10:00:00.000Z", lastTotal: 400, cumulativeTotal: 400)
        let splitIndex = second.index(second.startIndex, offsetBy: second.count / 2)
        let cache = RolloutParsedEventCache()

        try writeFile(root: root, path: path, contents: first + "\n")
        try check(cache.events(for: url).map(\.lastTotalTokens) == [100], "initial cache parse mismatch")

        try appendFile(url: url, contents: String(second[..<splitIndex]))
        try check(cache.events(for: url).map(\.lastTotalTokens) == [100], "partial appended line should not be parsed")

        try appendFile(url: url, contents: String(second[splitIndex...]) + "\n")
        let completedTokens = cache.events(for: url).map(\.lastTotalTokens)
        try check(
            completedTokens == [100, 200],
            "completed appended line should be parsed once; got \(completedTokens)"
        )

        try replacement.write(to: url, atomically: true, encoding: .utf8)
        try check(cache.events(for: url).map(\.lastTotalTokens) == [400], "replaced file should be fully reparsed")
    }

    func resetLabelUsesTimeTodayAndDateForLaterDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!

        let now = date("2026-06-13T04:00:00.000Z")
        let sameDayReset = date("2026-06-13T07:30:00.000Z")
        let laterReset = date("2026-06-18T01:00:00.000Z")

        try check(TrendCalendar.resetLabel(for: sameDayReset, now: now, calendar: calendar) == "15:30", "same-day reset label mismatch")
        try check(TrendCalendar.resetLabel(for: laterReset, now: now, calendar: calendar) == "6月18日", "later reset label mismatch")
    }

    func snapshotStoreWritesAndLoadsMirrorURLs() throws {
        let root = try makeTemporaryCodexRoot()
        let primaryURL = root.appendingPathComponent("group/quota-snapshot.json")
        let mirrorURL = root.appendingPathComponent("widget/quota-snapshot.json")
        let store = QuotaSnapshotStore(snapshotURL: primaryURL, mirrorURLs: [mirrorURL])
        let snapshot = QuotaSnapshot(
            updatedAt: date("2026-06-13T08:00:00.000Z"),
            status: .ready,
            limits: [
                QuotaLimit(id: "primary", label: "5小时", usedPercent: 25, resetsAt: date("2026-06-13T12:15:34.000Z"), windowMinutes: 300),
                QuotaLimit(id: "secondary", label: "周限额", usedPercent: 24, resetsAt: date("2026-06-18T06:51:17.000Z"), windowMinutes: 10_080)
            ],
            trend: [
                DailyTokenUsage(dayKey: "2026-06-13", label: "06-13", tokens: 140_415_700)
            ],
            dailyAverageTokens: 140_415_700,
            source: SnapshotSource(rootPath: "~/.codex", scannedFileCount: 77, parsedEventCount: 12_962, latestEventAt: date("2026-06-13T07:54:49.000Z"))
        )

        try store.save(snapshot)
        try check(FileManager.default.fileExists(atPath: primaryURL.path), "primary snapshot was not written")
        try check(FileManager.default.fileExists(atPath: mirrorURL.path), "mirror snapshot was not written")

        var newerSnapshot = snapshot
        newerSnapshot.updatedAt = date("2026-06-13T09:00:00.000Z")
        newerSnapshot.dailyAverageTokens = 150_000_000
        try QuotaSnapshotStore(snapshotURL: mirrorURL).save(newerSnapshot)
        let freshest = try store.load()
        try check(freshest.updatedAt == newerSnapshot.updatedAt, "store should load the newest readable snapshot")
        try check(freshest.dailyAverageTokens == 150_000_000, "newest mirror data mismatch")

        try FileManager.default.removeItem(at: primaryURL)
        let loaded = try store.load()
        try check(loaded.status == .ready, "mirror snapshot should load after primary is missing")
        try check(loaded.limits[0].remainingPercent == 75, "mirror primary remaining mismatch")
        try check(loaded.dailyAverageTokens == 150_000_000, "mirror daily average mismatch")
    }

    func workStatusMapsStatesToLights() throws {
        try check(CodexWorkStatus(state: .idle).light == .green, "idle should use green light")
        try check(CodexWorkStatus(state: .working).light == .yellow, "working should use yellow light")
        try check(CodexWorkStatus(state: .waiting).light == .red, "waiting should use red light")

        let noProjects = CodexWorkStatus(state: .waiting, message: "no projects", projects: [])
        try check(noProjects.light == .red, "top-level waiting state should remain red")

        let running = CodexWorkStatus(
            state: .working,
            projects: [
                CodexWorkProject(id: "one", name: "One", state: .running, message: "running")
            ]
        )
        try check(running.light == .yellow, "running project should use yellow light")

        let waiting = CodexWorkStatus(
            state: .waiting,
            projects: [
                CodexWorkProject(id: "one", name: "One", state: .running, message: "running"),
                CodexWorkProject(id: "two", name: "Two", state: .waiting, message: "waiting")
            ]
        )
        try check(waiting.light == .red, "waiting project should use red light")
    }

    func workStatusStoreFallsBackToIdleAndPersistsStatus() throws {
        let root = try makeTemporaryCodexRoot()
        let statusURL = root.appendingPathComponent("state.json")
        let store = CodexWorkStatusStore(statusURL: statusURL)
        let now = date("2026-06-13T08:00:00.000Z")

        let missing = store.load(now: now)
        try check(missing.state == .idle, "missing work status should fall back to idle")
        try check(missing.light == .green, "missing work status should show green")

        try writeFile(root: root, path: "state.json", contents: "{not json}")
        let invalid = store.load(now: now)
        try check(invalid.state == .idle, "invalid work status should fall back to idle")
        try check(invalid.light == .green, "invalid work status should show green")

        let waitingWithoutProject = CodexWorkStatus(
            state: .waiting,
            message: "等待审批",
            updatedAt: date("2026-06-13T08:05:00.000Z")
        )
        try store.save(waitingWithoutProject)
        let loadedWithoutProject = store.load(now: now)
        try check(loadedWithoutProject.state == .waiting, "persisted work status state mismatch")
        try check(loadedWithoutProject.message == "等待审批", "persisted work status message mismatch")
        try check(loadedWithoutProject.light == .red, "persisted waiting state should show red")

        let waitingWithProject = CodexWorkStatus(
            state: .waiting,
            message: "等待审批",
            updatedAt: date("2026-06-13T08:05:00.000Z"),
            projects: [
                CodexWorkProject(
                    id: "one",
                    name: "One",
                    state: .waiting,
                    message: "等待审批",
                    updatedAt: date("2026-06-13T08:05:00.000Z")
                )
            ]
        )
        try store.save(waitingWithProject)
        let loadedWithProject = store.load(now: now)
        try check(loadedWithProject.light == .red, "waiting project should show red")
    }

    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func makeTemporaryCodexRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexQuotaChecks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func writeFile(root: URL, path: String, contents: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }

    private func appendFile(url: URL, contents: String) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(contents.utf8))
    }

    private func setModificationDate(root: URL, path: String, date: Date) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    private func date(_ value: String) -> Date {
        CodexDateParser.parseTimestamp(value)!
    }

    private func tokenLine(
        timestamp: String,
        lastTotal: Int,
        cumulativeTotal: Int,
        primaryUsed: Double? = nil,
        secondaryUsed: Double? = nil,
        primaryWindowMinutes: Int = 300,
        secondaryWindowMinutes: Int = 10_080,
        includeRateLimits: Bool = true,
        limitID: String = "codex"
    ) throws -> String {
        var root: [String: Any] = [
            "timestamp": timestamp,
            "type": "event_msg",
            "payload": [
                "type": "token_count",
                "info": [
                    "total_token_usage": ["total_tokens": cumulativeTotal],
                    "last_token_usage": ["total_tokens": lastTotal],
                    "model_context_window": 258_400
                ]
            ]
        ]

        if includeRateLimits {
            var rateLimits: [String: Any] = [:]
            rateLimits["limit_id"] = limitID
            if let primaryUsed {
                rateLimits["primary"] = [
                    "used_percent": primaryUsed,
                    "window_minutes": primaryWindowMinutes,
                    "resets_at": 1_781_334_127
                ]
            }
            if let secondaryUsed {
                rateLimits["secondary"] = [
                    "used_percent": secondaryUsed,
                    "window_minutes": secondaryWindowMinutes,
                    "resets_at": 1_781_765_477
                ]
            }
            root["rate_limits"] = rateLimits
        }

        let data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        guard let line = String(data: data, encoding: .utf8) else {
            throw CheckFailure.failed("could not encode token fixture as UTF-8")
        }
        return line
    }
}
