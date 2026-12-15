import AppKit
import InputHubCore
import SwiftUI

/// キーそのものの入れ替え（Caps Lock を ⌘ にする、⌃ と ⌘ を入れ替える、など）
struct KeyMapView: View {
    @EnvironmentObject var state: AppState

    private var addableDevices: [SourceEntry] {
        state.sourceEntries.filter {
            $0.status == .connected && !$0.isKarabiner && state.config.keyMaps[$0.key] == nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("キーの入れ替え")
                        .font(.system(size: 22, weight: .semibold))
                    Text("キーそのものを、別のキーとして扱います。修飾キーも入れ替えられます。")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                Menu {
                    ForEach(addableDevices) { entry in
                        Button(entry.name) { state.addKeySwap(to: entry.key) }
                    }
                    if addableDevices.isEmpty {
                        Text("追加できるデバイスがありません")
                    }
                } label: {
                    Label("デバイスを追加", systemImage: "plus")
                }
                .menuStyle(.button)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .fixedSize()
            }
            .padding(.horizontal, 26)
            .padding(.top, 4)
            .padding(.bottom, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if state.isKarabinerActive {
                        InfoNote(text: "Karabiner-Elements が動作中です。Karabiner が処理しているキーボードでは Karabiner の設定が使われ、ここでの入れ替えは Karabiner を終了したときから働きます。")
                    }
                    KeySwapGroup(mapKey: Config.allKeyboards, title: "すべてのキーボード")
                    ForEach(state.keyMapDeviceKeys, id: \.self) { key in
                        KeySwapGroup(mapKey: key, title: nil)
                    }
                    InfoNote(text: "デバイスごとの指定は「すべてのキーボード」の指定より優先されます。入れ替えたあとのキーが、ルールの入力（単押しや組み合わせ）として扱われます。")
                }
                .padding(.horizontal, 26)
                .padding(.bottom, 26)
            }
        }
    }
}

/// 1 台分（または全キーボード共通）の入れ替え一覧
struct KeySwapGroup: View {
    @EnvironmentObject var state: AppState
    let mapKey: String
    /// nil ならデバイス名を見出しにする
    let title: String?

    private var swaps: [KeySwap] { state.config.keyMaps[mapKey] ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            heading
            RowGroup {
                ForEach(Array(swaps.enumerated()), id: \.element.id) { index, swap in
                    if index > 0 { RowDivider() }
                    row(swap)
                }
                if !swaps.isEmpty { RowDivider() }
                Button {
                    state.addKeySwap(to: mapKey)
                } label: {
                    Label("入れ替えを追加", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
            }
        }
    }

    private var heading: some View {
        HStack(spacing: 7) {
            if let title {
                Text(title)
            } else {
                let entry = state.sourceEntry(mapKey)
                SourceIcon(kind: entry?.kind ?? .keyboard)
                Text(entry?.name ?? state.sourceName(mapKey))
                if entry?.status != .connected {
                    Text("未接続").fontWeight(.regular)
                }
            }
            if state.keyMapActiveSources.contains(mapKey) {
                Label("適用中", systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(Palette.signal)
                    .fontWeight(.regular)
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.leading, 2)
    }

    private func row(_ swap: KeySwap) -> some View {
        HStack(spacing: 10) {
            HIDKeyMenu(key: swap.from) { picked in
                var updated = swap
                updated.from = picked
                state.updateKeySwap(updated, in: mapKey)
            }
            .frame(width: 150, alignment: .trailing)
            Image(systemName: "arrow.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
            HIDKeyMenu(key: swap.to) { picked in
                var updated = swap
                updated.to = picked
                state.updateKeySwap(updated, in: mapKey)
            }
            if swap.from == swap.to {
                Text("同じキーなので何も変わりません")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button {
                state.removeKeySwap(swap.id, from: mapKey)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("この入れ替えを削除")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}
