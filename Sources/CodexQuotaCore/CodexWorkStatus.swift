import Darwin
import Foundation

public enum CodexWorkLight: String, Codable, Equatable, Sendable {
    case green
    case yellow
    case red
}

public enum CodexWorkState: String, Codable, CaseIterable, Equatable, Sendable {
    case idle
    case working
    case waiting

    public var light: CodexWorkLight {
        switch self {
        case .idle:
            return .green
        case .working:
            return .yellow
        case .waiting:
            return .red
        }
    }

    public var defaultMessage: String {
        switch self {
        case .idle:
            return "没有项目在运行"
        case .working:
            return "正在处理"
        case .waiting:
            return "需要你回来处理"
        }
    }
}

public enum CodexWorkProjectState: String, Codable, Equatable, Sendable {
    case running
    case waiting
}

public struct CodexWorkProject: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var state: CodexWorkProjectState
    public var message: String
    public var updatedAt: Date

    public init(
        id: String,
        name: String,
        state: CodexWorkProjectState,
        message: String,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.state = state
        self.message = message
        self.updatedAt = updatedAt
    }
}

public struct CodexWorkStatus: Codable, Equatable, Sendable {
    public var state: CodexWorkState
    public var message: String
    public var updatedAt: Date
    public var projects: [CodexWorkProject]

    public init(
        state: CodexWorkState,
        message: String? = nil,
        updatedAt: Date = Date(),
        projects: [CodexWorkProject] = []
    ) {
        self.state = state
        self.message = message?.isEmpty == false ? message! : state.defaultMessage
        self.updatedAt = updatedAt
        self.projects = projects
    }

    private enum CodingKeys: String, CodingKey {
        case state
        case message
        case updatedAt
        case projects
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decode(CodexWorkState.self, forKey: .state)
        message = try container.decode(String.self, forKey: .message)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        projects = try container.decodeIfPresent([CodexWorkProject].self, forKey: .projects) ?? []
    }

    public var light: CodexWorkLight {
        state.light
    }

    public static func fallback(now: Date = Date()) -> CodexWorkStatus {
        CodexWorkStatus(state: .idle, updatedAt: now, projects: [])
    }
}

public struct CodexWorkStatusStore: Sendable {
    public var statusURL: URL

    public init(statusURL: URL) {
        self.statusURL = statusURL
    }

    public static func defaultStore(fileManager: FileManager = .default) -> CodexWorkStatusStore {
        CodexWorkStatusStore(statusURL: defaultStatusURL(fileManager: fileManager))
    }

    public static func defaultStatusURL(fileManager: FileManager = .default) -> URL {
        realHomeDirectory(fileManager: fileManager)
            .appendingPathComponent(".codex-status", isDirectory: true)
            .appendingPathComponent("state.json")
    }

    public func load(now: Date = Date()) -> CodexWorkStatus {
        do {
            let data = try Data(contentsOf: statusURL)
            let decoder = Self.makeDecoder()
            return try decoder.decode(CodexWorkStatus.self, from: data)
        } catch {
            return .fallback(now: now)
        }
    }

    public func save(_ status: CodexWorkStatus) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(status)
        try FileManager.default.createDirectory(
            at: statusURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: statusURL, options: [.atomic])
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            if let date = CodexDateParser.parseTimestamp(value) {
                return date
            }

            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Expected ISO-8601 date string"
            )
        }
        return decoder
    }

    private static func realHomeDirectory(fileManager: FileManager) -> URL {
        if let passwd = getpwuid(getuid()), let home = passwd.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: home), isDirectory: true)
        }

        return fileManager.homeDirectoryForCurrentUser
    }
}
