import Combine
import Darwin
import AppKit
import Foundation

struct GeminiAppQuotaBucket: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let label: String
    let remainingPercent: Int
    let resetText: String?
}

struct GeminiAppQuotaSnapshot: Codable, Equatable, Sendable {
    let buckets: [GeminiAppQuotaBucket]
    let accountEmail: String?
    let updatedAt: Date
    var sourceUpdatedAt: Date? = nil

    fileprivate static func validBuckets(_ buckets: [GeminiAppQuotaBucket]) -> Bool {
        !buckets.isEmpty && Set(buckets.map(\.id)).count == buckets.count && buckets.allSatisfy {
            ["fiveHour", "weekly"].contains($0.id) &&
                !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                (0...100).contains($0.remainingPercent)
        }
    }
}

@MainActor
final class GeminiAppQuotaModel: ObservableObject {
    @Published private(set) var snapshot: GeminiAppQuotaSnapshot?
    @Published private(set) var accountSnapshots: [GeminiAppQuotaSnapshot] = []
    @Published private(set) var error: String?
    @Published private(set) var errorCode: String?
    @Published private var pendingUserActions = 0
    var isRefreshing: Bool { pendingUserActions > 0 }
    /// True after reading the live panel. Restoring a cache or finding the panel closed clears this flag.
    @Published private(set) var isCurrent = false
    /// True after the user has connected Gemini's quota reader. This remains
    /// true across transient panel/Accessibility failures so the automatic
    /// loop keeps retrying the hidden reader instead of falling back to a
    /// passive peek forever.
    @Published private(set) var isConnected = false

    private struct HelperReply: Decodable, Sendable {
        let ok: Bool
        let available: Bool?
        let buckets: [GeminiAppQuotaBucket]?
        let accountEmail: String?
        let asOf: Double?
        let updatedText: String?
        let code: String?
        let message: String?
    }

    private struct Cache: Codable {
        let source: String
        let snapshot: GeminiAppQuotaSnapshot
        let accounts: [GeminiAppQuotaSnapshot]?
    }

    private enum Mode: String {
        case peek
        case updateOpen = "update-open"
        case inspect
        case refresh
        case connectBackground = "connect-background"
        case backgroundRefresh = "background-refresh"
        case accounts

        var isExplicitAction: Bool {
            switch self {
            case .refresh, .connectBackground, .inspect, .backgroundRefresh, .accounts: true
            case .peek, .updateOpen: false
            }
        }
    }

    private let directory: URL
    private let helper: URL?
    private let now: () -> Date
    private var lastReloadAttempt: Date?
    private var active: (mode: Mode, task: Task<Void, Never>)?
    private var polling: Task<Void, Never>?
    private var cacheNeedsRetry = false
    private var cacheURL: URL { directory.appendingPathComponent("quota.json") }

    private static func normalizedReset(_ value: String?) -> String? {
        guard let value else { return nil }
        // Repair snapshots written by the older parser, which could preserve
        // Gemini's compact “12月 116:24” form instead of separating day/hour.
        let pattern = #"^(重(?:置|設)(?:时间|時間)?[：:]\s*)([0-9]{1,2})月\s*([0-9])([0-9]{2}):([0-9]{2})$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) else { return value }
        let ns = value as NSString
        guard let month = Int(ns.substring(with: match.range(at: 2))),
              let day = Int(ns.substring(with: match.range(at: 3))),
              let hour = Int(ns.substring(with: match.range(at: 4))),
              let minute = Int(ns.substring(with: match.range(at: 5))),
              (1...12).contains(month), (1...31).contains(day), (0...23).contains(hour), (0...59).contains(minute) else { return value }
        return "\(ns.substring(with: match.range(at: 1)))\(month)月\(day)日 \(String(format: "%02d:%02d", hour, minute))"
    }

    private static func normalized(_ snapshot: GeminiAppQuotaSnapshot) -> GeminiAppQuotaSnapshot {
        GeminiAppQuotaSnapshot(
            buckets: snapshot.buckets.map { GeminiAppQuotaBucket(id: $0.id, label: $0.label, remainingPercent: $0.remainingPercent, resetText: normalizedReset($0.resetText)) },
            accountEmail: snapshot.accountEmail, updatedAt: snapshot.updatedAt, sourceUpdatedAt: snapshot.sourceUpdatedAt)
    }

    init(directory: URL = FileLocations.appSupportDirectory.appendingPathComponent("GeminiApp", isDirectory: true),
         resources: URL? = Bundle.main.resourceURL, automaticRefresh: Bool = true,
         now: @escaping () -> Date = { Date() }) {
        self.now = now
        self.directory = directory
        self.helper = resources?.deletingLastPathComponent().appendingPathComponent("Helpers/gemini-app-usage")
        do {
            let cached = try JSONDecoder().decode(Cache.self, from: Data(contentsOf: cacheURL))
            guard cached.source == "gemini-app", GeminiAppQuotaSnapshot.validBuckets(cached.snapshot.buckets) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            snapshot = Self.normalized(cached.snapshot)
            accountSnapshots = Self.namedSnapshots((cached.accounts ?? []).map(Self.normalized) + [Self.normalized(cached.snapshot)])
            isConnected = true
        } catch let err as CocoaError where err.code == .fileReadNoSuchFile {
            // The first successful read creates a cache.
        } catch {
            self.error = "无法读取上次保存的 Gemini App 额度。"
        }
        if automaticRefresh {
            // Start with the same passive inspect loop used by the working
            // Gemini quota implementation. It only reads an already-open (or
            // minimized) Usage limits pane; explicit user refresh is the only
            // operation that opens Gemini Settings.
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.startAutomaticRefresh()
            }
        }
    }

    deinit { polling?.cancel() }

    func startAutomaticRefresh() {
        guard polling == nil else { return }
        polling = Task { [weak self] in
            guard let self else { return }
            // Give the current signed app one explicit inspect pass so the
            // helper can surface macOS's one-time Accessibility authorization
            // prompt. The pass only reads the existing/minimized Usage Limits
            // pane; it never opens Gemini Settings.
            await self.inspect()
            while !Task.isCancelled {
                await self.refreshInBackground()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }

    /// User initiated. The helper may bring Gemini App's settings to the front.
    func refresh() async { await performUserAction(.refresh) }

    /// Gemini handles the account chooser and any sign-in itself.
    func manageAccounts() async { await performUserAction(.accounts) }

    /// Explicitly open the official quota panel and minimize it for background updates.
    func connectForBackgroundUpdates() async { await performUserAction(.connectBackground) }

    /// Explicit dashboard-wide refresh. Inspect the existing Gemini Usage
    /// Limits pane without opening or activating Gemini.
    func refreshOpenPanel() async { await inspect() }

    /// Read the existing Gemini Usage Limits pane without opening or
    /// activating Gemini. This is the inspect path used by the earlier
    /// working quota reader and also works when the pane is minimized.
    func inspect() async { await performUserAction(.inspect) }

    /// User initiated refresh that can establish a live reading without
    /// bringing Gemini's Settings window to the foreground.
    func refreshFromUser() async {
        // Every manual refresh uses the hidden reader. It opens or reuses the
        // Usage Limits pane, reloads the values, then closes the pane again.
        // This keeps the behavior identical whether a stale cache exists or
        // a previous live snapshot is already displayed.
        let previous = NSWorkspace.shared.frontmostApplication
        let gemini = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.GeminiMacOS")
            .first { !$0.isTerminated }
        gemini?.activate(options: [.activateAllWindows])
        await performUserAction(.backgroundRefresh)
        if let previous, previous.bundleIdentifier != "com.google.GeminiMacOS" {
            previous.activate(options: [])
        }
    }

    /// Periodic reads inspect only an already-existing Usage Limits pane after
    /// connection. The pane created by an explicit connection is kept
    /// minimized, so this path never presses its reload control, activates
    /// Gemini, or changes the user's frontmost page. A user initiated refresh
    /// remains the explicit path that reloads the panel.
    func refreshInBackground() async {
        // Pressing the SwiftUI reload button through AX can make macOS raise
        // the minimized Gemini window even when the helper itself never calls
        // activate(). A passive peek is the only fully focus-neutral path.
        // If the user closed the hidden reader, retain the last snapshot and
        // wait for an explicit refresh.
        // Keep this unconditional: even before the first explicit connection,
        // a user may have a minimized Usage Limits pane open. Never press its
        // reload control from a timer, because SwiftUI can raise Gemini as a
        // side effect of that AX action.
        await read(.peek)
    }

    private func performUserAction(_ mode: Mode) async {
        pendingUserActions += 1
        defer { pendingUserActions -= 1 }
        await read(mode)
    }

    private func read(_ mode: Mode) async {
        if let active {
            await active.task.value
            let needsAction = (mode.isExplicitAction && active.mode != mode) ||
                (mode == .updateOpen && (active.mode == .peek || active.mode == .accounts))
            if needsAction && !Task.isCancelled { await read(mode) }
            return
        }
        if mode != .peek && mode != .accounts { lastReloadAttempt = now() }
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.active = nil }
            do {
                guard let helper else { throw CocoaError(.fileNoSuchFile) }
                let reply = try await Self.run(helper: helper, argument: mode.rawValue)
                if mode == .accounts {
                    self.errorCode = reply.ok ? nil : reply.code
                    self.error = reply.ok ? nil : (reply.message ?? "无法打开 Gemini App 的账号菜单。")
                    return
                }
                guard reply.ok, reply.available != false else {
                    self.isCurrent = false
                    let idle = ["appNotRunning", "panelClosed", "appNotInstalled"].contains(reply.code ?? "")
                    if mode.isExplicitAction || (!idle && reply.available != false) {
                        self.errorCode = reply.code
                        self.error = reply.message ?? "暂时无法读取 Gemini App 的额度。"
                    }
                    return
                }
                guard let buckets = reply.buckets, GeminiAppQuotaSnapshot.validBuckets(buckets) else {
                    throw CocoaError(.coderReadCorrupt)
                }
                let fresh = self.observedSnapshot(buckets: buckets, reply: reply, now: self.now())
                if mode == .backgroundRefresh || mode == .connectBackground {
                    self.isConnected = true
                }
                self.isCurrent = true
                self.error = nil
                self.errorCode = nil
                // A successful live read is authoritative even when the
                // percentage is unchanged: refresh the visible snapshot and
                // source timestamp so an old cached reading cannot linger.
                self.snapshot = fresh
                self.accountSnapshots = Self.namedSnapshots(self.accountSnapshots + [fresh])
                do {
                    try self.persist(fresh)
                    self.cacheNeedsRetry = false
                } catch {
                    self.cacheNeedsRetry = true
                    self.error = "已读取 Gemini App 额度，但无法在本机保存。"
                }
            } catch {
                if mode != .accounts { self.isCurrent = false }
                self.errorCode = "unavailable"
                self.error = mode == .accounts ? "无法打开 Gemini App 的账号菜单。" : "Gemini App 额度读取工具不可用或返回了无效数据。"
            }
        }
        active = (mode, task)
        await task.value
    }

    private func observedSnapshot(buckets: [GeminiAppQuotaBucket], reply: HelperReply, now: Date) -> GeminiAppQuotaSnapshot {
        let email = Self.email(reply.accountEmail)
        let sourceDate = reply.asOf.flatMap { seconds -> Date? in
            guard seconds > 0, seconds <= now.timeIntervalSince1970 + 5 else { return nil }
            return Date(timeIntervalSince1970: min(seconds, now.timeIntervalSince1970))
        }
        if let old = snapshot, old.buckets == buckets, old.accountEmail?.lowercased() == email?.lowercased() {
            guard let sourceDate else { return old }
            // Relative labels have limited precision. Reading “2 minutes ago” again
            // should not manufacture a new update on each background poll.
            let label = reply.updatedText?.lowercased() ?? ""
            let precision: TimeInterval
            if label.contains("day") || label.contains("天") { precision = 86_400 }
            else if label.contains("hour") || label.contains("小时") || label.contains("小時") { precision = 3_600 }
            else { precision = 60 }
            if let previous = old.sourceUpdatedAt, sourceDate.timeIntervalSince(previous) < precision { return old }
        }
        return GeminiAppQuotaSnapshot(buckets: buckets, accountEmail: email, updatedAt: now, sourceUpdatedAt: sourceDate)
    }

    private static func email(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              value.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil else { return nil }
        return value
    }

    private static func namedSnapshots(_ records: [GeminiAppQuotaSnapshot]) -> [GeminiAppQuotaSnapshot] {
        var latest: [String: GeminiAppQuotaSnapshot] = [:]
        for record in records {
            guard let key = email(record.accountEmail)?.lowercased(),
                  GeminiAppQuotaSnapshot.validBuckets(record.buckets),
                  record.updatedAt >= (latest[key]?.updatedAt ?? .distantPast) else { continue }
            latest[key] = record
        }
        return latest.keys.sorted().compactMap { latest[$0] }
    }

    private func persist(_ fresh: GeminiAppQuotaSnapshot) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // Multiple copies of the menu-bar app may observe different signed-in accounts.
        let lock = open(directory.path, O_RDONLY | O_DIRECTORY)
        guard lock >= 0 else { throw POSIXError(.EACCES) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
        var latest = fresh
        if let data = try? Data(contentsOf: cacheURL), let cached = try? JSONDecoder().decode(Cache.self, from: data),
           cached.source == "gemini-app", GeminiAppQuotaSnapshot.validBuckets(cached.snapshot.buckets) {
            accountSnapshots = Self.namedSnapshots(accountSnapshots + (cached.accounts ?? []) + [cached.snapshot])
            if cached.snapshot.updatedAt > latest.updatedAt { latest = cached.snapshot }
        }
        let cache = Cache(source: "gemini-app", snapshot: latest, accounts: accountSnapshots)
        try JSONEncoder().encode(cache).write(to: cacheURL, options: .atomic)
    }

    nonisolated private static func run(helper: URL, argument: String) async throws -> HelperReply {
        try await Task.detached(priority: .utility) {
            let process = Process()
            let output = Pipe()
            process.executableURL = helper
            process.arguments = [argument]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let timeout = Task {
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
                guard process.isRunning else { return }
                process.terminate()
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
            }
            defer { timeout.cancel() }
            let data = try output.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            let reply = try JSONDecoder().decode(HelperReply.self, from: data)
            guard !reply.ok || process.terminationStatus == 0 else { throw CocoaError(.executableRuntimeMismatch) }
            return reply
        }.value
    }
}
