import AppKit
import InputHubCore
import SwiftUI

enum RuleFilter: Equatable {
    case all
    case source(String)
    case app(String)
}

struct RulesView: View {
    @EnvironmentObject var state: AppState
    let filter: RuleFilter

    private struct RuleGroup: Identifiable {
        let id: String
        let bundleIDs: [String]
        /// このグループのルールが対象にしているデバイス（空なら、すべてのデバイス）
        let sourceKeys: [String]
        var rules: [Rule]
    }

    private var rules: [Rule] {
        switch filter {
        case .all:
            return state.config.rules
        case .source(let key):
            return state.config.rules.filter { $0.sourceKeys.contains(key) }
        case .app(let bundleID):
            return state.config.rules.filter { $0.appBundleIDs.contains(bundleID) }
        }
    }

    /// 対象アプリと対象デバイスが同じルールをまとめる。「すべてのアプリ」を先頭に置く。
    private var groups: [RuleGroup] {
        var order: [String] = []
        var byKey: [String: RuleGroup] = [:]
        for rule in rules {
            let bundleIDs = rule.appBundleIDs.sorted()
            let sourceKeys = rule.sourceKeys.sorted()
            let key = bundleIDs.joined(separator: "|") + "#" + sourceKeys.joined(separator: "|")
            if byKey[key] == nil {
                byKey[key] = RuleGroup(id: key, bundleIDs: bundleIDs, sourceKeys: sourceKeys, rules: [])
                order.append(key)
            }
            byKey[key]?.rules.append(rule)
        }
        let groups = order.compactMap { byKey[$0] }
        return groups.filter { $0.bundleIDs.isEmpty } + groups.filter { !$0.bundleIDs.isEmpty }
    }

    /// キーボードとして使えるデバイス（または入れ替えの指定があるデバイス）にだけ出す
    private func showsKeyMap(for key: String) -> Bool {
        if state.config.keyMaps[key] != nil { return true }
        guard let entry = state.sourceEntry(key) else { return false }
        return entry.kind == .keyboard
    }

    private var sourceEntry: SourceEntry? {
        if case .source(let key) = filter { return state.sourceEntry(key) }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 26)
                .padding(.top, 4)
                .padding(.bottom, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    notices
                    if rules.isEmpty {
                        emptyState
                    } else {
                        ForEach(groups) { group in
                            groupView(group)
                        }
                    }
                    if case .source(let key) = filter, showsKeyMap(for: key) {
                        KeySwapGroup(mapKey: key, title: "このデバイスのキーの入れ替え")
                    }
                }
                .padding(.horizontal, 26)
                .padding(.bottom, 26)
            }
        }
    }

    // MARK: 見出し

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            switch filter {
            case .all:
                titleBlock("すべてのルール", "ボタンやキーを、別のショートカットに置き換えます。")
            case .source(let key):
                SourceHeader(key: key)
            case .app(let bundleID):
                HStack(spacing: 12) {
                    AppIcon(bundleID: bundleID, size: 36)
                    titleBlock(AppCatalog.shared.name(for: bundleID), "このアプリを使っているときだけ働くルール")
                }
            }
            Spacer(minLength: 12)
            Button {
                addRule()
            } label: {
                Label("ルールを追加", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    private func titleBlock(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .lineLimit(1)
            Text(subtitle)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func addRule() {
        switch filter {
        case .all:
            state.newRule()
        case .source(let key):
            state.newRule(sourceKey: key)
        case .app(let bundleID):
            state.newRule(appBundleID: bundleID)
        }
    }

    // MARK: 注意書き

    @ViewBuilder private var notices: some View {
        if !state.accessibilityGranted {
            AccessibilityBanner()
        } else if state.tapFailed {
            TapFailedBanner()
        } else if state.cannotPostEvents {
            CannotPostBanner()
        }
        ForEach(state.conflicts) { conflict in
            Banner(
                systemImage: "exclamationmark.triangle.fill",
                tint: Palette.caution,
                title: conflict.title,
                message: conflict.message
            ) { EmptyView() }
        }
        if let app = state.secureInputApp {
            InfoNote(
                text: "「\(app)」がセキュア入力（パスワード入力の保護）を使っている間は、キーを条件にしたルールは働きません。マウスのボタンは影響を受けません。",
                systemImage: "lock.fill"
            )
        }
        if let entry = sourceEntry {
            if entry.isKarabiner {
                InfoNote(text: "Karabiner-Elements の仮想デバイスです。Karabiner が処理しているキーボードやマウスの入力は、元のデバイスではなく、すべてここから届きます。")
            } else if state.isKarabinerActive, entry.status == .connected, entry.kind == .mouse || entry.kind == .keyboard {
                InfoNote(text: "Karabiner-Elements が動作中です。このデバイスが Karabiner の「Modify events」の対象なら、入力は Karabiner の仮想デバイスから届くため、このデバイスだけを対象にしたルールは発火しません。")
            }
        }
    }

    // MARK: 一覧

    private func groupView(_ group: RuleGroup) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                if group.bundleIDs.isEmpty {
                    Text("すべてのアプリ")
                } else {
                    ForEach(group.bundleIDs, id: \.self) { bundleID in
                        HStack(spacing: 4) {
                            AppIcon(bundleID: bundleID, size: 15)
                            Text(AppCatalog.shared.name(for: bundleID))
                        }
                        .padding(.trailing, 4)
                    }
                }
                if !group.sourceKeys.isEmpty {
                    Label(
                        group.sourceKeys.map { state.sourceName($0) }.joined(separator: "、") + " から届いた入力だけ",
                        systemImage: "scope"
                    )
                    .fontWeight(.regular)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.leading, 6)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 2)

            RowGroup {
                ForEach(Array(group.rules.enumerated()), id: \.element.id) { index, rule in
                    if index > 0 { RowDivider(leading: 56) }
                    RuleRow(rule: rule)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "cursorarrow.click.2")
                .font(.system(size: 34))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 2)
            switch filter {
            case .all:
                Text("まだルールがありません").font(.headline)
                Text("マウスのボタンやキーを押して、代わりに送るショートカットを割り当てます。")
                    .foregroundStyle(.secondary)
            case .source:
                Text("このデバイスだけを対象にしたルールはありません").font(.headline)
                Text("同じキーでも、このデバイスから届いたときだけ働くルールを作れます。")
                    .foregroundStyle(.secondary)
            case .app:
                Text("このアプリ用のルールはありません").font(.headline)
                Text("共通のルールより優先される、このアプリ専用のルールを作れます。")
                    .foregroundStyle(.secondary)
            }
            Button("ルールを追加") { addRule() }
                .padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 54)
    }
}

// MARK: - デバイスの見出し

private struct SourceHeader: View {
    @EnvironmentObject var state: AppState
    let key: String
    @State private var isRenaming = false
    @State private var aliasDraft = ""

    var body: some View {
        let entry = state.sourceEntry(key)
        HStack(spacing: 12) {
            SourceIcon(kind: entry?.kind ?? .other)
                .font(.system(size: 26))
                .foregroundStyle(Color.accentColor)
                .frame(width: 38)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry?.name ?? key)
                        .font(.system(size: 22, weight: .semibold))
                        .lineLimit(1)
                    Button {
                        aliasDraft = state.config.aliases[key] ?? ""
                        isRenaming = true
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.borderless)
                    .help("表示名を変更")
                    .popover(isPresented: $isRenaming, arrowEdge: .bottom) {
                        renamePopover(original: entry?.originalName ?? key)
                    }
                }
                Text(subtitle(entry))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func subtitle(_ entry: SourceEntry?) -> String {
        guard let entry else { return "このデバイスの情報はありません" }
        var parts: [String] = []
        switch entry.status {
        case .connected: parts.append("接続中")
        case .disconnected: parts.append("未接続")
        case .software: break
        }
        if entry.name != entry.originalName { parts.append(entry.originalName) }
        if !entry.detail.isEmpty { parts.append(entry.detail) }
        return parts.joined(separator: "　")
    }

    private func renamePopover(original: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("表示名").font(.headline)
            TextField(original, text: $aliasDraft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .onSubmit { commit() }
            HStack {
                Button("元の名前に戻す") {
                    aliasDraft = ""
                    commit()
                }
                Spacer()
                Button("変更") { commit() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
    }

    private func commit() {
        state.setAlias(aliasDraft, for: key)
        isRenaming = false
    }
}

// MARK: - ルールの 1 行

private struct RuleRow: View {
    @EnvironmentObject var state: AppState
    let rule: Rule
    @State private var isHovering = false

    var body: some View {
        let fireCount = state.fireCounts[rule.id] ?? 0
        HStack(spacing: 12) {
            Toggle("ルールを有効にする", isOn: Binding(
                get: { rule.isEnabled },
                set: { state.setRuleEnabled(rule.id, $0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()

            // 入力は右寄せ、出力は左寄せにして、矢印を縦にそろえる
            HStack(spacing: 9) {
                InputLabel(input: rule.input, modifiers: rule.modifiers)
                    .frame(width: 132, alignment: .trailing)
                SignalArrow(fireCount: fireCount)
                ActionLabel(action: rule.action)
                    .frame(width: 118, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 1) {
                if !rule.note.isEmpty {
                    Text(rule.note).lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if fireCount > 0 {
                Text("\(fireCount) 回")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .help("InputHub を起動してから発火した回数")
            }

            Menu {
                Button("編集…") { state.edit(rule) }
                Button("複製") { state.duplicate(rule) }
                Divider()
                Button("削除", role: .destructive) { state.delete(rule.id) }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(isHovering ? 1 : 0.45)
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .opacity(rule.isEnabled ? 1 : 0.55)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture(count: 2) { state.edit(rule) }
        .contextMenu {
            Button("編集…") { state.edit(rule) }
            Button("複製") { state.duplicate(rule) }
            Divider()
            Button("削除", role: .destructive) { state.delete(rule.id) }
        }
    }

}
