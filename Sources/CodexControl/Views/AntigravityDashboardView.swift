import SwiftUI

struct AntigravityDashboardView: View {
    @ObservedObject var model: AntigravityQuotaModel

    private func displayReset(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let date = ISO8601DateFormatter().date(from: raw) ?? {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.timeZone = .current
            parser.dateFormat = "yyyy/M/d HH:mm"
            return parser.date(from: raw)
        }()
        guard let date else { return raw }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "M月d日 HH:mm"
        return "重置时间：" + formatter.string(from: date)
    }

    var body: some View {
        let current = model.isCurrent ? model.snapshot : nil
        DashboardAccountCard(isExpanded: false) {
            HStack(spacing: 8) {
                DashboardAccountTitle(name: "Antigravity", subtitle: current == nil ? "未连接" : "已连接")
                    .frame(maxWidth: .infinity, alignment: .leading)
                if model.isRefreshing { ProgressView().controlSize(.small) }
                else {
                    HeaderActionPill(title: current == nil ? "连接" : "刷新", systemName: current == nil ? "link" : "arrow.clockwise") {
                        Task { await model.refresh() }
                    }
                }
            }
            if let snapshot = current {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(snapshot.buckets.sorted { $0.id < $1.id }) { bucket in
                        DashboardQuotaTile(title: bucket.label, value: "剩余 \(bucket.remainingPercent)%", remainingPercent: Double(bucket.remainingPercent), reset: displayReset(bucket.resetText), showsRawResetText: false)
                    }
                }
                Text("Antigravity 更新于 " + snapshot.updatedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            } else if let error = model.error {
                InlineStatePill(text: error, systemName: "exclamationmark.circle", tint: .orange, lineLimit: 3)
            } else {
                Text("连接后读取 Antigravity 独立额度。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
