import Foundation

public enum CodexAccountUsageConstants {
    public static let generatedBy = "CodexQuotaCollector+account/usage/read"
}

public struct CodexAccountUsage: Equatable, Sendable {
    public struct DailyBucket: Equatable, Sendable {
        public var startDate: String
        public var tokens: Int

        public init(startDate: String, tokens: Int) {
            self.startDate = startDate
            self.tokens = max(0, tokens)
        }
    }

    public var dailyUsageBuckets: [DailyBucket]

    public init(dailyUsageBuckets: [DailyBucket]) {
        self.dailyUsageBuckets = dailyUsageBuckets
    }

    public func fiveCompletedDayTrend(now: Date = Date(), calendar: Calendar = .current) -> [DailyTokenUsage] {
        var tokensByDay: [String: Int] = [:]
        for bucket in dailyUsageBuckets {
            tokensByDay[bucket.startDate] = max(tokensByDay[bucket.startDate, default: 0], bucket.tokens)
        }

        return TrendCalendar.lastFiveCompletedDayStarts(now: now, calendar: calendar).map { dayStart in
            let key = TrendCalendar.dayKey(for: dayStart, calendar: calendar)
            return DailyTokenUsage(
                dayKey: key,
                label: TrendCalendar.shortLabel(for: dayStart, calendar: calendar),
                tokens: tokensByDay[key, default: 0]
            )
        }
    }

    public static func parseRPCResponse(_ data: Data, requestID: Int) throws -> CodexAccountUsage? {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let responseID = (object["id"] as? NSNumber)?.intValue,
              responseID == requestID
        else {
            return nil
        }

        if let error = object["error"] as? [String: Any] {
            let message = error["message"] as? String ?? "Codex 返回未知错误"
            throw CodexAccountUsageError.server(message)
        }

        guard let result = object["result"] as? [String: Any] else {
            throw CodexAccountUsageError.invalidResponse
        }

        let buckets = (result["dailyUsageBuckets"] as? [[String: Any]] ?? []).compactMap { bucket -> DailyBucket? in
            guard let startDate = bucket["startDate"] as? String,
                  let number = bucket["tokens"] as? NSNumber
            else {
                return nil
            }
            return DailyBucket(startDate: startDate, tokens: Int(clamping: number.int64Value))
        }
        return CodexAccountUsage(dailyUsageBuckets: buckets)
    }
}

public enum CodexAccountUsageError: Error, LocalizedError, Sendable {
    case noCompatibleCodex
    case launchFailed(String)
    case timedOut
    case invalidResponse
    case server(String)

    public var errorDescription: String? {
        switch self {
        case .noCompatibleCodex:
            return "未找到支持账户用量查询的 Codex 版本"
        case .launchFailed(let message):
            return "无法启动 Codex 用量服务：\(message)"
        case .timedOut:
            return "Codex 用量查询超时"
        case .invalidResponse:
            return "Codex 用量响应格式无效"
        case .server(let message):
            return "Codex 用量服务错误：\(message)"
        }
    }
}

public struct CodexAccountUsageClient: Sendable {
    private let executableURLs: [URL]
    private let timeout: TimeInterval

    public init(executableURLs: [URL]? = nil, timeout: TimeInterval = 12) {
        self.executableURLs = executableURLs ?? Self.defaultExecutableURLs()
        self.timeout = timeout
    }

    public func fetch() throws -> CodexAccountUsage {
        var lastError: Error?
        for executableURL in executableURLs where FileManager.default.isExecutableFile(atPath: executableURL.path) {
            do {
                return try fetch(using: executableURL)
            } catch {
                lastError = error
            }
        }

        if let lastError {
            throw lastError
        }
        throw CodexAccountUsageError.noCompatibleCodex
    }

    private func fetch(using executableURL: URL) throws -> CodexAccountUsage {
        let requestID = 2
        let process = Process()
        let standardInput = Pipe()
        let standardOutput = Pipe()
        let standardError = Pipe()
        let responseState = AppServerResponseState(requestID: requestID)

        process.executableURL = executableURL
        process.arguments = ["app-server"]
        process.standardInput = standardInput
        process.standardOutput = standardOutput
        process.standardError = standardError

        standardOutput.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                responseState.finishIfNeeded(with: .invalidResponse)
            } else {
                responseState.consume(data)
            }
        }
        standardError.fileHandleForReading.readabilityHandler = { handle in
            _ = handle.availableData
        }
        process.terminationHandler = { _ in
            responseState.finishIfNeeded(with: .invalidResponse)
        }

        do {
            try process.run()
        } catch {
            standardOutput.fileHandleForReading.readabilityHandler = nil
            standardError.fileHandleForReading.readabilityHandler = nil
            throw CodexAccountUsageError.launchFailed(error.localizedDescription)
        }

        let request = """
        {"id":1,"method":"initialize","params":{"clientInfo":{"name":"codex-quota","title":"Codex Quota","version":"1.0"},"capabilities":{"experimentalApi":true}}}
        {"method":"initialized","params":{}}
        {"id":\(requestID),"method":"account/usage/read","params":null}

        """

        do {
            try standardInput.fileHandleForWriting.write(contentsOf: Data(request.utf8))
        } catch {
            cleanup(
                process: process,
                standardInput: standardInput,
                standardOutput: standardOutput,
                standardError: standardError
            )
            throw CodexAccountUsageError.launchFailed(error.localizedDescription)
        }

        let result = responseState.wait(timeout: timeout)
        cleanup(
            process: process,
            standardInput: standardInput,
            standardOutput: standardOutput,
            standardError: standardError
        )
        return try result.get()
    }

    private func cleanup(process: Process, standardInput: Pipe, standardOutput: Pipe, standardError: Pipe) {
        standardOutput.fileHandleForReading.readabilityHandler = nil
        standardError.fileHandleForReading.readabilityHandler = nil
        try? standardInput.fileHandleForWriting.close()
        if process.isRunning {
            process.terminate()
        }
    }

    private static func defaultExecutableURLs() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let fixedPaths = [
            "/Applications/ChatGPT.app/Contents/Resources/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            home.appendingPathComponent(".local/bin/codex").path,
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex"
        ]
        let pathURLs = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map { URL(fileURLWithPath: String($0)).appendingPathComponent("codex") }

        var seen = Set<String>()
        return (fixedPaths.map { URL(fileURLWithPath: $0) } + pathURLs).filter {
            seen.insert($0.standardizedFileURL.path).inserted
        }
    }
}

private final class AppServerResponseState: @unchecked Sendable {
    private let requestID: Int
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var buffer = Data()
    private var result: Result<CodexAccountUsage, Error>?

    init(requestID: Int) {
        self.requestID = requestID
    }

    func consume(_ data: Data) {
        var lines: [Data] = []
        lock.lock()
        buffer.append(data)
        while let newlineIndex = buffer.firstIndex(of: 0x0A) {
            lines.append(Data(buffer[..<newlineIndex]))
            buffer.removeSubrange(...newlineIndex)
        }
        lock.unlock()

        for line in lines where !line.isEmpty {
            do {
                if let usage = try CodexAccountUsage.parseRPCResponse(line, requestID: requestID) {
                    finish(.success(usage))
                    return
                }
            } catch {
                finish(.failure(error))
                return
            }
        }
    }

    func finishIfNeeded(with error: CodexAccountUsageError) {
        finish(.failure(error))
    }

    func wait(timeout: TimeInterval) -> Result<CodexAccountUsage, Error> {
        guard semaphore.wait(timeout: .now() + timeout) == .success else {
            return .failure(CodexAccountUsageError.timedOut)
        }

        lock.lock()
        defer { lock.unlock() }
        return result ?? .failure(CodexAccountUsageError.invalidResponse)
    }

    private func finish(_ newResult: Result<CodexAccountUsage, Error>) {
        lock.lock()
        guard result == nil else {
            lock.unlock()
            return
        }
        result = newResult
        lock.unlock()
        semaphore.signal()
    }
}
