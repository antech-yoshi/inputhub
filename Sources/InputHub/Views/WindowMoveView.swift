import AppKit
import InputHubCore
import SwiftUI

/// 修飾キーを押したままマウスを動かして、カーソルの下のウィンドウを動かす機能
struct WindowMoveView: View {
    @EnvironmentObject var state: AppState

    private var settings: WindowMoveSettings { state.config.windowMove }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("ウィンドウの移動")
                    .font(.system(size: 22, weight: .semibold))
                Text("修飾キーを押したままマウスを動かすと、カーソルの下のウィンドウが付いてきます。クリックは要りません。")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 26)
            .padding(.top, 4)
            .padding(.bottom, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if !state.accessibilityGranted {
                        AccessibilityBanner()
                    }
                    controlSection
                    behaviorSection
                }
                .padding(.horizontal, 26)
                .padding(.bottom, 26)
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 2)
    }

    // MARK: 操作

    private var controlSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            heading("操作")
            RowGroup {
                HStack(spacing: 12) {
                    Toggle("修飾キーとマウスの移動でウィンドウを動かす", isOn: Binding(
                        get: { settings.isEnabled },
                        set: { state.config.windowMove.isEnabled = $0 }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    gesture
                        .opacity(settings.isEnabled ? 1 : 0.5)
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                RowDivider()

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("押しておく修飾キー")
                        Text("選んだキーだけを押している間に働きます。ほかの修飾キーも押しているときは働きません。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    ModifierToggles(
                        modifiers: Binding(
                            get: { settings.modifiers },
                            set: { state.config.windowMove.modifiers = $0 }
                        ),
                        allowsSides: true
                    )
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                RowDivider()

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("つかんだウィンドウを手前に出す")
                        Text("動かし始めに、そのウィンドウを一番手前に出して操作の対象にします。同じアプリのほかのウィンドウも、一緒に手前に来ます。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Toggle("つかんだウィンドウを手前に出す", isOn: Binding(
                        get: { settings.raisesWindow },
                        set: { state.config.windowMove.raisesWindow = $0 }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                RowDivider()

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("画面の端に寄せて並べる")
                        Text("動かしながらカーソルを画面の端まで運ぶと、並ぶ範囲が枠で表示されます。そこで修飾キーを離すと、上端なら最大化、左右の端なら半分、角なら 4 分の 1 の大きさになります。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Toggle("画面の端に寄せて並べる", isOn: Binding(
                        get: { settings.snapsToEdges },
                        set: { state.config.windowMove.snapsToEdges = $0 }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(notices, id: \.text) { notice in
                    InfoNote(text: notice.text, systemImage: notice.systemImage, tint: notice.tint)
                }
            }
            .padding(.leading, 2)
            .padding(.top, 3)
        }
    }

    /// 「⌃ ⌥ ＋ マウスを動かす → ウィンドウが動く」という操作の図
    private var gesture: some View {
        HStack(spacing: 8) {
            if settings.modifiers.isEmpty {
                Text("修飾キーが未選択")
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 3) {
                    ForEach(settings.modifiers.symbols, id: \.self) { KeyCap(text: $0) }
                }
            }
            Text("＋")
                .foregroundStyle(.secondary)
            Label("マウスを動かす", systemImage: "cursorarrow.motionlines")
                .labelStyle(.titleAndIcon)
            Image(systemName: "arrow.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
            Label("カーソルの下のウィンドウが動く", systemImage: "macwindow.on.rectangle")
                .labelStyle(.titleAndIcon)
        }
    }

    private struct Notice {
        let text: String
        var systemImage = "info.circle"
        var tint: Color = .secondary
    }

    /// いまの設定について知らせておくこと
    private var notices: [Notice] {
        var result: [Notice] = []
        if settings.isEnabled, settings.modifiers.isEmpty {
            result.append(Notice(
                text: "修飾キーを 1 つ以上選ぶと働きます。",
                systemImage: "exclamationmark.triangle.fill",
                tint: Palette.caution
            ))
        }
        if settings.isActive, !state.config.isEnabled {
            result.append(Notice(text: "InputHub 全体を停止しているので、いまは働きません。", systemImage: "pause.circle"))
        }
        if settings.isActive, let app = state.secureInputApp {
            result.append(Notice(
                text: "「\(app)」がセキュア入力を使用中です。その間は修飾キーの状態を受け取れないので、働きません。",
                systemImage: "lock.fill"
            ))
        }
        let taps = state.tapRulesSharingWindowMoveKey
        if !taps.isEmpty {
            let names = taps.map { "「\($0.input.displayName)」" }.joined(separator: "、")
            result.append(Notice(
                text: "\(names)のルールと同じキーです。短く押して離したときは単押しが働き、押したままウィンドウを動かしたときは単押しを送りません。"
            ))
        }
        if settings.modifiers.collapsed.count == 1 {
            result.append(Notice(
                text: "修飾キーが 1 つだけだと、ショートカットを押す途中でマウスが動いたときにもウィンドウが動きます。⌃⌥ のように、ふだん単独では押さない組み合わせがおすすめです。"
            ))
        }
        return result
    }

    // MARK: 動き方

    private var behaviorSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            heading("動き方")
            RowGroup {
                behaviorRow(
                    "macwindow.on.rectangle",
                    "動くのは、動かし始めたときにカーソルの下にあるウィンドウです",
                    settings.raisesWindow
                        ? "後ろに重なっているウィンドウもつかめます。つかんだウィンドウは手前に出ます。"
                        : "後ろに重なっているウィンドウも、手前に出さずにそのまま動かせます。"
                )
                RowDivider()
                behaviorRow(
                    "timer",
                    "押してから動き始めるまで、わずかな間があります（\(Self.holdDelayText) 秒）",
                    "短く押して離しただけでは動きません。動かし始めには、カーソルを少し動かす必要があります。"
                )
                RowDivider()
                behaviorRow(
                    "keyboard",
                    "キーを押すかクリックすると、その回の移動は終わります",
                    "修飾キーをショートカットに使ったときに、ウィンドウが動かないようにするためです。修飾キーを押し直すと、また動かせます。"
                )
                if settings.snapsToEdges {
                    RowDivider()
                    behaviorRow(
                        "rectangle.split.2x1",
                        "並べたウィンドウは、もう一度つかむと元の大きさに戻ります",
                        "ほかの画面と接している端では、カーソルが隣の画面へ通り過ぎるだけの場合と区別するため、端で少し止めると枠が出ます。大きさを変えられないウィンドウは並べられません。"
                    )
                }
                RowDivider()
                behaviorRow(
                    "nosign",
                    "動かせないもの",
                    "フルスクリーンのウィンドウ、メニューバー、Dock、デスクトップは動きません。"
                )
            }
        }
    }

    private static let holdDelayText = String(format: "%.2f", WindowMoveLogic.holdDelay)

    private func behaviorRow(_ systemImage: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
