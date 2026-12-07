import Foundation

struct Hub: Decodable { let httpsPort: Int; let httpPort: Int; let csrfToken: String }
struct Reply: Encodable { let ok: Bool; let available: Bool; let buckets: [Bucket]; let message: String? }
struct Bucket: Encodable { let id: String; let label: String; let remainingPercent: Int; let resetText: String? }

struct Raw: Decodable { struct Response: Decodable { struct Group: Decodable { struct Item: Decodable { let bucketId: String?; let displayName: String?; let window: String?; let remainingFraction: Double?; let resetTime: String? }; let displayName: String?; let buckets: [Item]? }; let groups: [Group]? }; let response: Response? }

func fail(_ message: String) -> Never {
    print(String(data: try! JSONEncoder().encode(Reply(ok: false, available: false, buckets: [], message: message)), encoding: .utf8)!)
    exit(0)
}

let daemon = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".gemini/antigravity/daemon")
let files = (try? FileManager.default.contentsOfDirectory(at: daemon, includingPropertiesForKeys: nil)) ?? []
guard let file = files.filter({ $0.lastPathComponent.hasPrefix("hub_") && $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent > $1.lastPathComponent }).first,
      let hub = try? JSONDecoder().decode(Hub.self, from: Data(contentsOf: file)) else { fail("Antigravity language server 未运行。") }
var request = URLRequest(url: URL(string: "http://127.0.0.1:\(hub.httpPort)/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary")!)
request.httpMethod = "POST"
request.setValue("application/json", forHTTPHeaderField: "Content-Type")
request.setValue(hub.csrfToken, forHTTPHeaderField: "x-codeium-csrf-token")
request.httpBody = Data("{}".utf8)
let semaphore = DispatchSemaphore(value: 0)
var output: Data?
URLSession.shared.dataTask(with: request) { data, response, _ in
    if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) { output = data }
    semaphore.signal()
}.resume()
semaphore.wait()
guard let output, let raw = try? JSONDecoder().decode(Raw.self, from: output) else { fail("无法读取 Antigravity 额度。") }
let groups = raw.response?.groups ?? []
let buckets = groups.enumerated().flatMap { index, group in (group.buckets ?? []).compactMap { item -> Bucket? in
    guard let fraction = item.remainingFraction, let window = item.window else { return nil }
    let suffix = window == "5h" ? "fiveHour" : (window == "weekly" ? "weekly" : item.bucketId ?? window)
    let id = "group\(index)-\(suffix)"
    let label = "\(group.displayName ?? "Antigravity") · \(item.displayName ?? (window == "5h" ? "Five Hour Limit Remaining" : "Weekly Limit Remaining"))"
    // Match Antigravity's UI semantics: a partially exhausted bucket below
    // one percent is shown as 0%, rather than rounded up to 1%.
    let percent = max(0, min(100, Int(fraction * 100)))
    let resetText: String? = item.resetTime.flatMap { raw in
        let parser = ISO8601DateFormatter()
        guard let date = parser.date(from: raw) else { return raw }
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
    return Bucket(id: id, label: label, remainingPercent: percent, resetText: resetText)
} }
guard !buckets.isEmpty else { fail("Antigravity 没有返回额度窗口。") }
print(String(data: try! JSONEncoder().encode(Reply(ok: true, available: true, buckets: buckets, message: nil)), encoding: .utf8)!)
