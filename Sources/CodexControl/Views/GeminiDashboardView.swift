import SwiftUI

struct GeminiDashboardView: View {
    @ObservedObject var model: GeminiAppQuotaModel
    let search: String

    @Environment(\.openURL) private var openURL
    @State private var expandedAccounts: Set<String> = []

    private func matches(_ email: String?) -> Bool {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || "Gemini App".localizedCaseInsensitiveContains(query)
            || (email?.localizedCaseInsensitiveContains(query) == true)
    }

    var body: some View {
        // Keep the last valid reading on screen while a background read is
        // waiting or temporarily cannot reach Gemini's panel. `isCurrent`
        // only controls the timestamp/status wording; it must not erase a
        // useful cached quota card after a transient panelClosed error.
        let current = model.snapshot
        let showReader = matches(current?.accountEmail)
        let saved = model.accountSnapshots.filter { item in
            guard let email = item.accountEmail else { return false }
            return email.caseInsensitiveCompare(current?.accountEmail ?? "") != .orderedSame && matches(email)
        }

        VStack(alignment: .leading, spacing: 8) {
            if showReader {
                accountCard(for: current, canRefresh: true)
            }
            ForEach(saved, id: \.accountEmail) { snapshot in
                accountCard(for: snapshot, canRefresh: false)
            }
            if !showReader && saved.isEmpty {
                Text("没有匹配的 Gemini App 账号")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
        }
    }

    @ViewBuilder
    private func accountCard(for snapshot: GeminiAppQuotaSnapshot?, canRefresh: Bool) -> some View {
        let key = accountKey(for: snapshot)
        let isExpanded = expandedAccounts.contains(key)

        DashboardAccountCard(isExpanded: isExpanded) {
            header(for: snapshot, canRefresh: canRefresh, isExpanded: isExpanded) {
                toggleExpanded(key)
            }

            if let snapshot {
                windows(for: snapshot)
                lastRead(snapshot, isLive: canRefresh && model.isCurrent)
            } else if model.error == nil {
                Text("连接后，额度窗口会最小化并在后台更新。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            // A cached snapshot remains useful when macOS temporarily
            // rejects the helper's Accessibility check. Keep the useful quota
            // card visible and expose the permission action inline.
            if let error = model.error {
                if snapshot == nil || model.errorCode != "accessibilityDenied" {
                    InlineStatePill(text: error, systemName: "exclamationmark.circle",
                                    tint: .orange, lineLimit: 5)
                        .help(error)
                }
                if model.errorCode == "accessibilityDenied" {
                    Button("打开辅助功能设置") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            openURL(url)
                        }
                    }
                    .controlSize(.small)
                }
            }

            if isExpanded {
                Divider()
                    .overlay(Color.primary.opacity(0.08))
                HStack(spacing: 6) {
                    if canRefresh {
                        RowActionButton(
                            systemName: "arrow.clockwise",
                            title: "刷新",
                            action: { Task { await model.refreshFromUser() } })
                            .disabled(model.isRefreshing)
                    }
                    RowActionButton(
                        systemName: "person.crop.circle.badge.checkmark",
                        title: "管理 Gemini 账号",
                        action: { Task { await model.manageAccounts() } })
                        .disabled(model.isRefreshing)
                    Spacer()
                    if let snapshot {
                        Text("更新于 \(snapshot.updatedAt.formatted(date: .omitted, time: .shortened))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func accountKey(for snapshot: GeminiAppQuotaSnapshot?) -> String {
        snapshot?.accountEmail?.lowercased() ?? "__gemini_connection__"
    }

    private func toggleExpanded(_ key: String) {
        if expandedAccounts.contains(key) {
            expandedAccounts.remove(key)
        } else {
            expandedAccounts.insert(key)
        }
    }

    private func header(
        for snapshot: GeminiAppQuotaSnapshot?,
        canRefresh: Bool,
        isExpanded: Bool,
        onToggle: @escaping () -> Void
    ) -> some View {
        let name = snapshot?.accountEmail ?? (snapshot == nil ? "连接 Gemini App" : "Gemini App")
        let status = snapshot == nil ? nil : (canRefresh && model.isConnected ? "已连接" : "已保存的额度")
        return HStack(spacing: 8) {
            Button(action: onToggle) {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 10)
                        .accessibilityHidden(true)
                    DashboardAccountTitle(name: name, subtitle: status)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "已展开" : "已收起")
            .accessibilityHint(isExpanded ? "收起账号详情" : "展开账号详情")
            if model.isRefreshing {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("正在读取 Gemini App 额度")
            } else if canRefresh && snapshot == nil {
                HeaderActionPill(title: "连接", systemName: "link") {
                    Task { await model.refreshFromUser() }
                }
                .help("连接 Gemini App 并读取当前账号的聊天额度。")
            } else if canRefresh && !isExpanded {
                HeaderActionPill(title: "刷新", systemName: "arrow.clockwise") {
                    Task { await model.refreshFromUser() }
                }
                .help("刷新 Gemini App 当前账号的聊天额度。")
            }
        }
    }

    private func windows(for snapshot: GeminiAppQuotaSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(snapshot.buckets.sorted { $0.id < $1.id }) { bucket in
                DashboardQuotaTile(title: bucket.id == "fiveHour" ? "5 小时额度" : "每周额度",
                                   value: "剩余 \(bucket.remainingPercent)%",
                                   remainingPercent: Double(bucket.remainingPercent),
                                   reset: bucket.resetText, showsRawResetText: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func lastRead(_ snapshot: GeminiAppQuotaSnapshot, isLive: Bool) -> some View {
        let readDate = snapshot.updatedAt.formatted(date: .abbreviated, time: .shortened)
        let readTime = (isLive ? "读取于 " : "上次读取 ") + readDate
        return VStack(alignment: .leading, spacing: 3) {
            if let updated = snapshot.sourceUpdatedAt {
                Label("Gemini 更新于 " + updated.formatted(date: .abbreviated, time: .shortened),
                      systemImage: "clock")
            }
            Text(readTime)
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
    }
}
