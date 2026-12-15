import AppKit
import InputHubCore
import SwiftUI

/// 押されたボタン／キーが「どのデバイスから届き、どう扱われたか」を表示する。
struct MonitorView: View {
    @EnvironmentObject var state: AppState

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("イベントモニタ")
                        .font(.system(size: 22, weight: .semibold))
                    Text("この画面を開いている間だけ表示します。記録は保存されません。")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("表示を消去") { state.monitorEntries.removeAll() }
                    .disabled(state.monitorEntries.isEmpty)
            }
            .padding(.horizontal, 26)
            .padding(.top, 4)
            .padding(.bottom, 16)

            if !state.accessibilityGranted {
                AccessibilityBanner()
                    .padding(.horizontal, 26)
                    .padding(.bottom, 14)
            }

            columnHeader
            Rectangle().fill(Palette.hairline).frame(height: 1)

            if state.monitorEntries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 30))
                        .foregroundStyle(.tertiary)
                    Text("マウスのボタンやキーを押すと、ここに表示されます")
                        .font(.headline)
                    Text("左クリックと右クリック、修飾キーだけの操作は対象外です。")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(state.monitorEntries) { entry in
                                row(entry).id(entry.id)
                                Rectangle().fill(Palette.hairline).frame(height: 1)
                            }
                        }
                    }
                    .onChange(of: state.monitorEntries.last?.id) { _, last in
                        if let last { proxy.scrollTo(last, anchor: .bottom) }
                    }
                }
            }
        }
        .onAppear { state.setMonitorActive(true) }
        .onDisappear { state.setMonitorActive(false) }
    }

    private var columnHeader: some View {
        HStack(spacing: 12) {
            Text("時刻").frame(width: 62, alignment: .leading)
            Text("届いたデバイス").frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
            Text("入力").frame(width: 150, alignment: .leading)
            Text("結果").frame(width: 190, alignment: .leading)
            Color.clear.frame(width: 26, height: 1)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 26)
        .padding(.bottom, 6)
    }

    private func row(_ entry: MonitorEntry) -> some View {
        HStack(spacing: 12) {
            Text(Self.timeFormatter.string(from: entry.date))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 62, alignment: .leading)

            HStack(spacing: 7) {
                SourceIcon(kind: entry.source.kind)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.source.key.map { state.sourceName($0) } ?? entry.source.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let bundleID = entry.appBundleID {
                        Text("\(AppCatalog.shared.name(for: bundleID)) を使用中")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)

            InputLabel(input: entry.input, modifiers: entry.modifiers)
                .frame(width: 150, alignment: .leading)

            outcome(entry.outcome)
                .frame(width: 190, alignment: .leading)

            Button {
                state.newRule(from: entry)
            } label: {
                Image(systemName: "plus.circle")
            }
            .buttonStyle(.borderless)
            .help("この入力でルールを作る")
            .frame(width: 26)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 7)
    }

    @ViewBuilder private func outcome(_ outcome: MonitorEntry.Outcome) -> some View {
        switch outcome {
        case .remapped(_, let action):
            HStack(spacing: 7) {
                Image(systemName: "arrow.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.signal)
                ActionLabel(action: action)
            }
        case .passed:
            Text("そのまま通過").foregroundStyle(.secondary)
        case .captured:
            Text("記録に使用").foregroundStyle(.secondary)
        case .engineDisabled:
            Text("停止中のため通過").foregroundStyle(.secondary)
        }
    }
}
