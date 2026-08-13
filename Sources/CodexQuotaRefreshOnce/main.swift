import CodexQuotaCore
import Darwin
import Foundation

@main
struct CodexQuotaRefreshOnce {
    static func main() throws {
        let root = codexRoot()
        var snapshot = CodexQuotaCollector().collect(from: root)
        if let accountUsage = try? CodexAccountUsageClient().fetch() {
            snapshot = snapshot.replacingTrend(
                with: accountUsage.fiveCompletedDayTrend(),
                generatedBy: CodexAccountUsageConstants.generatedBy
            )
        }
        try QuotaSnapshotStore.defaultStore().save(snapshot)

        let primary = snapshot.limits.first { $0.id == "primary" }
        let secondary = snapshot.limits.first { $0.id == "secondary" }
        print("status=\(snapshot.status.rawValue)")
        print("updatedAt=\(snapshot.updatedAt)")
        print("root=\(snapshot.source.rootPath)")
        print("files=\(snapshot.source.scannedFileCount) events=\(snapshot.source.parsedEventCount)")
        print("menuBarQuota=\(snapshot.menuBarQuotaText)")
        print("primaryUsed=\(primary?.usedPercent.map { String(Int($0.rounded())) } ?? "nil")")
        print("primaryRemaining=\(primary?.remainingPercent.map { String(Int($0.rounded())) } ?? "nil")")
        print("secondaryUsed=\(secondary?.usedPercent.map { String(Int($0.rounded())) } ?? "nil")")
        print("secondaryRemaining=\(secondary?.remainingPercent.map { String(Int($0.rounded())) } ?? "nil")")
    }

    private static func codexRoot() -> URL {
        if let path = CommandLine.arguments.dropFirst().first {
            return URL(fileURLWithPath: path, isDirectory: true)
        }

        return realHomeDirectory().appendingPathComponent(".codex", isDirectory: true)
    }

    private static func realHomeDirectory() -> URL {
        if let passwd = getpwuid(getuid()), let home = passwd.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: home), isDirectory: true)
        }

        return FileManager.default.homeDirectoryForCurrentUser
    }
}
