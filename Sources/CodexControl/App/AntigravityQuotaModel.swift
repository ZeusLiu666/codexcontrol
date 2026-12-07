import Combine
import Foundation

struct AntigravityQuotaBucket: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let label: String
    let remainingPercent: Int
    let resetText: String?
}

struct AntigravityQuotaSnapshot: Codable, Equatable, Sendable {
    let buckets: [AntigravityQuotaBucket]
    let updatedAt: Date
}

@MainActor
final class AntigravityQuotaModel: ObservableObject {
    @Published private(set) var snapshot: AntigravityQuotaSnapshot?
    @Published private(set) var error: String?
    @Published private(set) var isRefreshing = false
    @Published private(set) var isCurrent = false

    private struct Reply: Decodable { let ok: Bool; let available: Bool?; let buckets: [AntigravityQuotaBucket]?; let message: String? }
    private struct Cache: Codable { let source: String; let snapshot: AntigravityQuotaSnapshot }
    private let helper: URL?
    private let cacheURL: URL
    private let automaticRefreshEnabled: Bool

    init(resources: URL? = Bundle.main.resourceURL, directory: URL = FileLocations.appSupportDirectory.appendingPathComponent("Antigravity", isDirectory: true), automaticRefresh: Bool = true) {
        self.helper = resources?.deletingLastPathComponent().appendingPathComponent("Helpers/antigravity-usage")
        self.cacheURL = directory.appendingPathComponent("quota.json")
        self.automaticRefreshEnabled = automaticRefresh
        if let data = try? Data(contentsOf: cacheURL), let cached = try? JSONDecoder().decode(Cache.self, from: data), cached.source == "antigravity" {
            snapshot = cached.snapshot
        }
        if automaticRefresh {
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.startAutomaticRefresh()
            }
        }
    }

    deinit { polling?.cancel() }

    private var polling: Task<Void, Never>?

    func startAutomaticRefresh() {
        guard automaticRefreshEnabled, polling == nil else { return }
        polling = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.refresh()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            guard let helper else { throw CocoaError(.fileNoSuchFile) }
            let data = try await Self.run(helper)
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            guard reply.ok, let buckets = reply.buckets, !buckets.isEmpty else { throw NSError(domain: "Antigravity", code: 1, userInfo: [NSLocalizedDescriptionKey: reply.message ?? "无法读取 Antigravity 额度。"]) }
            let fresh = AntigravityQuotaSnapshot(buckets: buckets, updatedAt: Date())
            snapshot = fresh
            isCurrent = true
            error = nil
            try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(Cache(source: "antigravity", snapshot: fresh)).write(to: cacheURL, options: .atomic)
        } catch let failure {
            isCurrent = false
            error = failure.localizedDescription
        }
    }

    private static func run(_ helper: URL) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process(); let pipe = Pipe()
            process.executableURL = helper; process.standardOutput = pipe; process.standardError = Pipe()
            process.terminationHandler = { _ in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                if data.isEmpty { continuation.resume(throwing: CocoaError(.fileReadUnknown)) }
                else { continuation.resume(returning: data) }
            }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
    }
}
