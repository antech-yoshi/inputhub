import AppCommon
import AppKit
import InputHubCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("設定")
                    .font(.system(size: 22, weight: .semibold))
                Text("権限、起動、デバイス判定の状態")
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 26)
            .padding(.top, 4)
            .padding(.bottom, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    permissionSection
                    startupSection
                    detectionSection
                    updateSection
                    fileSection
                }
                .padding(.horizontal, 26)
                .padding(.bottom, 26)
            }
        }
    }

    private func status(_ ok: Bool, _ okText: String, _ ngText: String) -> some View {
        Label(ok ? okText : ngText, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
            .foregroundStyle(ok ? Palette.signal : Palette.caution)
    }

    // MARK: 権限

    private var permissionSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            heading("権限")
            RowGroup {
                row("アクセシビリティ", "ボタンやキーを受け取り、ショートカットを送るために必要です。") {
                    status(state.accessibilityGranted, "許可済み", "未許可")
                }
                if !state.accessibilityGranted {
                    RowDivider()
                    HStack(spacing: 8) {
                        Button("許可をリクエスト") { state.requestAccessibility() }
                            .buttonStyle(.borderedProminent)
                        Button("システム設定を開く") { state.openAccessibilitySettings() }
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                } else if state.needsInputMonitoring {
                    RowDivider()
                    row("入力監視", "この macOS では、キー入力を受け取るためにこの許可も必要です。") {
                        Button("許可をリクエスト") { state.requestInputMonitoring() }
                    }
                } else if state.tapFailed {
                    RowDivider()
                    InfoNote(
                        text: "許可されていますが、入力の監視を開始できませんでした。InputHub を終了して開き直してください。",
                        systemImage: "exclamationmark.triangle.fill",
                        tint: Palette.caution
                    )
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                } else if state.cannotPostEvents {
                    RowDivider()
                    InfoNote(
                        text: "ショートカットを送る許可を確認できません。アクセシビリティの一覧で InputHub を一度オフにしてからオンに戻し、InputHub を開き直してください。",
                        systemImage: "exclamationmark.triangle.fill",
                        tint: Palette.caution
                    )
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    // MARK: 起動

    private var startupSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            heading("起動")
            RowGroup {
                row("ログイン時に InputHub を起動する", "メニューバーに常駐し、ウインドウは開きません。") {
                    Toggle("ログイン時に起動", isOn: Binding(
                        get: { state.launchAtLogin },
                        set: { state.setLaunchAtLogin($0) }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                }
                if let error = state.loginItemError {
                    RowDivider()
                    InfoNote(text: error, systemImage: "exclamationmark.triangle.fill", tint: Palette.caution)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                }
            }
        }
    }

    // MARK: デバイスの判定

    private var detectionSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            heading("デバイスの判定")
            RowGroup {
                row("入力元デバイスの判定", "イベントに付いている HID の送信元情報から、どのデバイスの入力かを見分けます。") {
                    status(state.engine.isDeviceAttributionAvailable, "利用できます", "この macOS では利用できません")
                }
                if state.isKarabinerActive {
                    RowDivider()
                    InfoNote(text: "Karabiner-Elements が動作中です。Karabiner が「Modify events」しているキーボードやマウスの入力は、Karabiner の仮想デバイスから届くため、元のデバイスごとには区別できません。区別したいデバイスは Karabiner の対象から外してください。")
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                }
                if let app = state.secureInputApp {
                    RowDivider()
                    InfoNote(
                        text: "「\(app)」がセキュア入力を使用中です。この間、キーを条件にしたルールは働きません。",
                        systemImage: "lock.fill"
                    )
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    // MARK: アップデートと設定の同期

    private var updateSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            heading("アップデートと設定の同期")
            RowGroup {
                UpdateRows()
                if let sync = SettingsSync.shared {
                    RowDivider()
                    SyncRows(sync: sync)
                }
            }
        }
    }

    // MARK: 設定ファイル

    private var fileSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            heading("設定ファイル")
            RowGroup {
                row("ルールの保存先", ConfigStore.fileURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) {
                    Button("Finder で表示") {
                        NSWorkspace.shared.activateFileViewerSelecting([ConfigStore.fileURL])
                    }
                }
            }
        }
    }
}

/// 版と、新しい版の確かめ方（GitHub の Release）
private struct UpdateRows: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "開発版"
        row("バージョン \(version)", updater.currentLabel) {
            Button("アップデートを確認…") { updater.checkNow() }
                .disabled(!updater.canCheck)
        }
        RowDivider()
        row("新しい版を自分で確かめる", "起動したときと 1 日 1 回、GitHub の Release に新しい版がないかを確かめます。") {
            Toggle("新しい版を自分で確かめる", isOn: Binding(
                get: { updater.checksAutomatically },
                set: { updater.checksAutomatically = $0 }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
        }
    }
}

/// iCloud Drive での設定の同期と、書き出し・読み込み
private struct SyncRows: View {
    @ObservedObject var sync: SettingsSync

    var body: some View {
        row(
            "iCloud Drive で設定を同期する",
            "ルール・キーの入れ替え・ウィンドウの移動・デバイスの別名を、ほかの Mac と同じにします。「置き換えを有効にする」と「ログイン時に起動する」は Mac ごとです。"
        ) {
            Toggle("iCloud Drive で設定を同期する", isOn: Binding(get: { sync.isEnabled }, set: { sync.setEnabled($0) }))
                .toggleStyle(.switch)
                .labelsHidden()
        }
        if sync.isEnabled {
            RowDivider()
            row("同期の状態", sync.statusText) {
                Button("いま同期する") { sync.syncNow() }
            }
        }
        RowDivider()
        row("設定を書き出す・読み込む", "ファイルにして、ほかの Mac に渡したり、バックアップから戻したりします。") {
            HStack(spacing: 8) {
                Button("書き出す…") { sync.exportSettings() }
                Button("読み込む…") { sync.importSettings() }
            }
        }
    }
}

private func heading(_ title: String) -> some View {
    Text(title)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.leading, 2)
}

private func row<Trailing: View>(
    _ title: String,
    _ detail: String? = nil,
    @ViewBuilder trailing: () -> Trailing
) -> some View {
    HStack(alignment: .center, spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        Spacer(minLength: 12)
        trailing()
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
}
