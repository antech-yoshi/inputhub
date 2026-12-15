import AppKit
import InputHubCore
import SwiftUI

struct MainView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 0) {
            SidebarView()
                .frame(width: 238)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Palette.hairline)
                        .frame(width: 1)
                        .ignoresSafeArea()
                }
        }
        .sheet(item: $state.draft) { draft in
            RuleEditorView(draft: draft)
                .environmentObject(state)
        }
    }

    @ViewBuilder private var detail: some View {
        switch state.selection {
        case .allRules:
            RulesView(filter: .all)
        case .keyMaps:
            KeyMapView()
        case .windowMove:
            WindowMoveView()
        case .source(let key):
            RulesView(filter: .source(key))
        case .app(let bundleID):
            RulesView(filter: .app(bundleID))
        case .monitor:
            MonitorView()
        case .settings:
            SettingsView()
        }
    }
}

// MARK: - サイドバー

struct SidebarView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    SidebarRow(item: .allRules, title: "すべてのルール", count: state.config.rules.count) {
                        Image(systemName: "list.bullet")
                    }
                    SidebarRow(
                        item: .keyMaps,
                        title: "キーの入れ替え",
                        count: state.config.keyMaps.values.reduce(0) { $0 + $1.count }
                    ) {
                        Image(systemName: "arrow.left.arrow.right")
                    }
                    SidebarRow(
                        item: .windowMove,
                        title: "ウィンドウの移動",
                        badge: state.config.windowMove.isActive ? "オン" : nil
                    ) {
                        Image(systemName: "macwindow.on.rectangle")
                    }

                    SidebarHeading(title: "デバイス")
                    ForEach(state.sourceEntries) { entry in
                        SidebarRow(item: .source(entry.key), title: entry.name, count: entry.ruleCount, status: entry.status) {
                            SourceIcon(kind: entry.kind)
                        }
                        .help(entry.detail.isEmpty ? entry.originalName : "\(entry.originalName)（\(entry.detail)）")
                    }

                    if !state.appEntries.isEmpty {
                        SidebarHeading(title: "アプリ別")
                        ForEach(state.appEntries) { entry in
                            SidebarRow(item: .app(entry.bundleID), title: entry.name, count: entry.ruleCount) {
                                AppIcon(bundleID: entry.bundleID, size: 16)
                            }
                        }
                    }

                    SidebarHeading(title: "ツール")
                    SidebarRow(item: .monitor, title: "イベントモニタ") {
                        Image(systemName: "waveform.path.ecg")
                    }
                    SidebarRow(item: .settings, title: "設定") {
                        Image(systemName: "gearshape")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 10)
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
            EngineSwitch()
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
        }
        .background(VisualEffectBackground().ignoresSafeArea())
    }
}

private struct SidebarHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 14)
            .padding(.bottom, 3)
    }
}

private struct SidebarRow<Icon: View>: View {
    @EnvironmentObject var state: AppState

    let item: SidebarItem
    let title: String
    var count: Int = 0
    /// 件数の代わりに出す短い状態（「オン」など）
    var badge: String?
    var status: SourceEntry.Status?
    @ViewBuilder var icon: () -> Icon

    var body: some View {
        let isSelected = state.selection == item
        Button {
            state.selection = item
        } label: {
            HStack(spacing: 8) {
                icon()
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 18)
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count)")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                if let badge {
                    Text(badge)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if let status {
                    Circle()
                        .fill(status == .connected ? Palette.signal : Color.clear)
                        .overlay(Circle().strokeBorder(status == .connected ? Color.clear : Color.secondary.opacity(0.6), lineWidth: 1))
                        .frame(width: 7, height: 7)
                        .help(statusText(status))
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.primary.opacity(0.11) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func statusText(_ status: SourceEntry.Status) -> String {
        switch status {
        case .connected: return "接続中"
        case .disconnected: return "未接続"
        case .software: return "アプリが送る入力"
        }
    }
}

/// サイドバー下部の全体スイッチ
private struct EngineSwitch: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 9) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 0) {
                Text("置き換え")
                    .font(.system(size: 12.5, weight: .medium))
                Text(statusText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Toggle("置き換えを有効にする", isOn: Binding(
                get: { state.config.isEnabled },
                set: { state.config.isEnabled = $0 }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
        }
    }

    private var statusColor: Color {
        if !state.accessibilityGranted || state.tapFailed { return Palette.caution }
        return state.config.isEnabled && state.engineRunning ? Palette.signal : Color.secondary.opacity(0.5)
    }

    private var statusText: String {
        if !state.accessibilityGranted { return "アクセシビリティ未許可" }
        if state.tapFailed { return "開始できません" }
        if !state.config.isEnabled { return "停止中" }
        return state.engineRunning ? "動作中" : "準備中"
    }
}
