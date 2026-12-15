import AppKit
import InputHubCore
import SwiftUI

/// ルールの追加／編集シート
struct RuleEditorView: View {
    @EnvironmentObject var state: AppState

    let draft: RuleDraft
    @State private var rule: Rule
    @State private var capturedSource: EventSource?
    @State private var capturing: CaptureMode?
    @State private var limitsToApps: Bool

    init(draft: RuleDraft) {
        self.draft = draft
        _rule = State(initialValue: draft.rule)
        _capturedSource = State(initialValue: draft.capturedSource)
        _limitsToApps = State(initialValue: !draft.rule.appBundleIDs.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(draft.isNew ? "ルールを追加" : "ルールを編集")
                .font(.system(size: 17, weight: .semibold))
                .padding(.horizontal, 22)
                .padding(.top, 20)
                .padding(.bottom, 14)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    inputSection
                    outputSection
                    appSection
                    noteSection
                }
                .padding(22)
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
            footer
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
        }
        .frame(width: 580, height: 680)
        .onDisappear { state.cancelCapture() }
    }

    private func section<Content: View>(
        _ title: String,
        _ caption: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(caption).font(.callout).foregroundStyle(.secondary)
            }
            content()
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }

    // MARK: 入力

    private var inputSection: some View {
        section("入力", "どのボタン／キーを押したときに働かせるか") {
            CaptureField(
                isCapturing: capturing == .trigger,
                prompt: "ボタンかキーを押してください（修飾キーだけを押して離すと「単押し」）…",
                canRecord: state.engineRunning,
                onRecord: { startCapture(.trigger) },
                onCancel: stopCapture
            ) {
                InputLabel(input: rule.input, modifiers: rule.modifiers)
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    fieldLabel("デバイス")
                    deviceMenu
                }
                if rule.input.kind != .modifierTap {
                    GridRow {
                        fieldLabel("修飾キー")
                        HStack(spacing: 8) {
                            ModifierToggles(modifiers: $rule.modifiers, allowsSides: true)
                            Text("を押しながら").foregroundStyle(.secondary)
                        }
                    }
                }
                GridRow {
                    fieldLabel("押さずに指定")
                    InputPickerMenu(includeMouseButtons: true) { picked in
                        rule.input = picked
                        if picked.kind == .modifierTap { rule.modifiers = [] }
                    }
                }
            }

            if let source = capturedSource, source.isKarabinerVirtualDevice {
                InfoNote(text: "この入力は Karabiner-Elements を経由して届いたため、元のデバイスは区別できません。区別したいときは、Karabiner の Devices 設定でそのデバイスの「Modify events」をオフにしてから記録し直してください。")
            } else if let source = capturedSource, source.origin == .unknown {
                InfoNote(text: "この入力の送信元は判定できませんでした。「すべてのデバイス」を対象にしてください。")
            } else if let source = capturedSource {
                InfoNote(text: "「\(source.name)」から届きました。", systemImage: "checkmark.circle", tint: Palette.signal)
            }
        }
    }

    private var deviceMenu: some View {
        Menu {
            Toggle("すべてのデバイス", isOn: Binding(
                get: { rule.sourceKeys.isEmpty },
                set: { if $0 { rule.sourceKeys = [] } }
            ))
            Divider()
            ForEach(state.pickerSources) { entry in
                Toggle(isOn: Binding(
                    get: { rule.sourceKeys.contains(entry.key) },
                    set: { isOn in
                        if isOn {
                            if !rule.sourceKeys.contains(entry.key) { rule.sourceKeys.append(entry.key) }
                        } else {
                            rule.sourceKeys.removeAll { $0 == entry.key }
                        }
                    }
                )) {
                    Text(entry.status == .disconnected ? "\(entry.name)（未接続）" : entry.name)
                }
            }
        } label: {
            Text(deviceSummary)
        }
        .fixedSize()
    }

    private var deviceSummary: String {
        if rule.sourceKeys.isEmpty { return "すべてのデバイス" }
        let names = rule.sourceKeys.map { state.sourceName($0) }
        return names.count == 1 ? "\(names[0]) だけ" : names.joined(separator: "、")
    }

    // MARK: 出力

    private var outputSection: some View {
        section("出力", "代わりに何を送るか") {
            Picker("出力の種類", selection: Binding(
                get: { rule.action.kind },
                set: { rule.action.kind = $0 }
            )) {
                Text("ショートカットを送る").tag(Action.Kind.shortcut)
                Text("無効化する（何も送らない）").tag(Action.Kind.block)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            if rule.action.kind == .shortcut {
                CaptureField(
                    isCapturing: capturing == .shortcut,
                    prompt: "送りたいショートカットをキーボードで押してください…",
                    canRecord: state.engineRunning,
                    onRecord: { startCapture(.shortcut) },
                    onCancel: stopCapture
                ) {
                    ActionLabel(action: rule.action)
                }

                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        fieldLabel("修飾キー")
                        ModifierToggles(modifiers: $rule.action.modifiers)
                    }
                    GridRow {
                        fieldLabel("押さずに指定")
                        InputPickerMenu(includeMouseButtons: false) { rule.action.keyCode = $0.code }
                    }
                }

                if rule.input.kind != .modifierTap {
                    Toggle("押している間、キーをリピートする", isOn: $rule.repeats)
                    Toggle("ほかに押している修飾キーも、そのまま付けて送る", isOn: $rule.passesModifiers)
                        .help("例: 「右⇧ + ; → ←」で、⌘ も押していれば ⌘← を送る")
                }
            }
        }
    }

    // MARK: 対象アプリ

    private var appSection: some View {
        section("対象アプリ", "アプリを指定したルールは、共通のルールより優先されます") {
            Picker("対象アプリ", selection: $limitsToApps) {
                Text("すべてのアプリ").tag(false)
                Text("指定したアプリだけ").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            if limitsToApps {
                if !rule.appBundleIDs.isEmpty {
                    RowGroup {
                        ForEach(Array(rule.appBundleIDs.enumerated()), id: \.element) { index, bundleID in
                            if index > 0 { RowDivider(leading: 40) }
                            HStack(spacing: 8) {
                                AppIcon(bundleID: bundleID, size: 20)
                                Text(AppCatalog.shared.name(for: bundleID))
                                Spacer()
                                Button {
                                    rule.appBundleIDs.removeAll { $0 == bundleID }
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .help("対象から外す")
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                        }
                    }
                }
                Menu("アプリを追加") {
                    ForEach(AppCatalog.shared.runningApps().filter { !rule.appBundleIDs.contains($0.bundleID) }, id: \.bundleID) { app in
                        Button(app.name) { rule.appBundleIDs.append(app.bundleID) }
                    }
                    Divider()
                    Button("ほかのアプリを選ぶ…") {
                        if let bundleID = AppCatalog.shared.chooseApp(), !rule.appBundleIDs.contains(bundleID) {
                            rule.appBundleIDs.append(bundleID)
                        }
                    }
                }
                .fixedSize()
            }
        }
    }

    private var noteSection: some View {
        section("メモ", "一覧に表示する説明（省略できます）") {
            TextField("例: タブを閉じる", text: $rule.note)
                .textFieldStyle(.roundedBorder)
        }
    }

    // MARK: 保存

    private var resolvedRule: Rule {
        var result = rule
        if !limitsToApps { result.appBundleIDs = [] }
        result.note = result.note.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    private var isValid: Bool {
        rule.input.isSet && rule.action.isComplete && (!limitsToApps || !rule.appBundleIDs.isEmpty)
    }

    private var hasConflict: Bool {
        let candidate = resolvedRule
        guard candidate.input.isSet else { return false }
        return state.config.rules.contains { $0.id != candidate.id && $0.hasSameCondition(as: candidate) }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if !draft.isNew {
                Button("削除", role: .destructive) {
                    state.delete(rule.id)
                    state.draft = nil
                }
            }
            if hasConflict {
                Label("同じ入力・デバイス・アプリのルールがすでにあります", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(Palette.caution)
                    .lineLimit(1)
            } else if limitsToApps && rule.appBundleIDs.isEmpty {
                Text("対象のアプリを 1 つ以上追加してください")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("キャンセル") { state.draft = nil }
                .keyboardShortcut(.cancelAction)
            Button(draft.isNew ? "ルールを追加" : "変更を保存") {
                state.save(resolvedRule)
                state.draft = nil
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!isValid)
        }
    }

    // MARK: 記録

    private func startCapture(_ mode: CaptureMode) {
        capturing = mode
        state.beginCapture(mode) { captured in
            guard capturing == mode else { return }
            capturing = nil
            switch mode {
            case .trigger:
                rule.input = captured.input
                rule.modifiers = captured.modifiers
                rule.sourceKeys = AppState.defaultSourceKeys(for: captured.source)
                capturedSource = captured.source
            case .shortcut:
                rule.action = .shortcut(captured.input.code, captured.modifiers)
            }
        }
    }

    private func stopCapture() {
        capturing = nil
        state.cancelCapture()
    }
}
