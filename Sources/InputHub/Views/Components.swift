import AppKit
import InputHubCore
import SwiftUI

// MARK: - 色と記号

enum Palette {
    /// キーキャップの表面。ライトでは白、ダークでは一段明るいグレー。
    static let keyFace = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 0.29, alpha: 1)
            : NSColor.white
    })

    /// キーキャップの下端（厚み）
    static let keyEdge = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 0.0, alpha: 0.55)
            : NSColor(white: 0.0, alpha: 0.22)
    })

    static let group = Color(nsColor: .controlBackgroundColor)
    static let hairline = Color.primary.opacity(0.09)
    /// ルールが発火した瞬間に点く色
    static let signal = Color(nsColor: .systemGreen)
    static let caution = Color(nsColor: .systemOrange)
}

func sourceSymbol(_ kind: KnownSource.Kind) -> String {
    switch kind {
    case .mouse: return "computermouse.fill"
    case .keyboard: return "keyboard.fill"
    case .virtual: return "arrow.triangle.branch"
    case .app: return "app.dashed"
    case .other: return "questionmark.square.dashed"
    }
}

// MARK: - サイドバーの背景

struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
    }
}

// MARK: - キーキャップ

/// キーは角丸の四角、マウスのボタンは丸い錠剤形で描き分ける。
struct KeyCap: View {
    enum Style { case key, button }

    let text: String
    var style: Style = .key

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style == .button ? 12 : 6, style: .continuous)
        Text(text)
            .font(.system(size: 12.5, weight: .medium, design: .rounded))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, style == .button ? 10 : 7)
            .frame(minWidth: 25, minHeight: 24)
            .background(shape.fill(Palette.keyFace).shadow(color: Palette.keyEdge, radius: 0, x: 0, y: 1.5))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.13), lineWidth: 0.5))
            .padding(.bottom, 1.5)
    }
}

/// ルールの入力側（修飾キー + ボタン／キー）
struct InputLabel: View {
    let input: Input
    var modifiers: Modifiers = []

    var body: some View {
        if input.isSet, input.kind == .modifierTap {
            HStack(spacing: 5) {
                KeyCap(text: KeyCodes.name(for: input.code))
                Text("単押し")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } else if input.isSet {
            HStack(spacing: 3) {
                ForEach(modifiers.symbols, id: \.self) { KeyCap(text: $0) }
                KeyCap(text: input.displayName, style: input.kind == .mouseButton ? .button : .key)
            }
        } else {
            Text("未設定").foregroundStyle(.secondary)
        }
    }
}

/// ルールの出力側
struct ActionLabel: View {
    let action: Action

    var body: some View {
        switch action.kind {
        case .shortcut:
            if action.isComplete {
                HStack(spacing: 3) {
                    ForEach(Array(action.displayParts.enumerated()), id: \.offset) { part in
                        KeyCap(text: part.element)
                    }
                }
            } else {
                Text("未設定").foregroundStyle(.secondary)
            }
        case .block:
            Label("無効化", systemImage: "nosign")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.secondary)
        }
    }
}

/// 入力から出力へ向かう矢印。ルールが発火すると一瞬点灯する。
struct SignalArrow: View {
    let fireCount: Int
    @State private var lit = false

    var body: some View {
        Image(systemName: "arrow.right")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(lit ? AnyShapeStyle(Palette.signal) : AnyShapeStyle(.tertiary))
            .onChange(of: fireCount) { _, _ in
                lit = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    withAnimation(.easeOut(duration: 0.9)) { lit = false }
                }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - 入力元の表示

struct SourceIcon: View {
    let kind: KnownSource.Kind

    var body: some View {
        Image(systemName: sourceSymbol(kind))
            .symbolRenderingMode(.hierarchical)
    }
}

struct AppIcon: View {
    let bundleID: String
    var size: CGFloat = 16

    var body: some View {
        if let icon = AppCatalog.shared.icon(for: bundleID) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "app.dashed")
                .frame(width: size, height: size)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - 囲みと注記

/// ルールの一覧や設定項目をまとめる囲み
struct RowGroup<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.group))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
    }
}

struct RowDivider: View {
    var leading: CGFloat = 14

    var body: some View {
        Rectangle().fill(Palette.hairline).frame(height: 1).padding(.leading, leading)
    }
}

/// 補足説明（情報）
struct InfoNote: View {
    let text: String
    var systemImage = "info.circle"
    var tint: Color = .secondary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: systemImage).foregroundStyle(tint)
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
    }
}

/// 対応が必要な状態を知らせる帯
struct Banner<Actions: View>: View {
    let systemImage: String
    let tint: Color
    let title: String
    let message: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(message)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) { actions() }.padding(.top, 6)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint.opacity(0.35), lineWidth: 1))
    }
}

struct AccessibilityBanner: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Banner(
            systemImage: "hand.raised.fill",
            tint: Palette.caution,
            title: "アクセシビリティの許可が必要です",
            message: "ボタンやキーを置き換えるには、「システム設定 › プライバシーとセキュリティ › アクセシビリティ」で InputHub をオンにしてください。オンにすると自動で動き始めます。"
        ) {
            Button("許可をリクエスト") { state.requestAccessibility() }
                .buttonStyle(.borderedProminent)
            Button("システム設定を開く") { state.openAccessibilitySettings() }
        }
    }
}

struct TapFailedBanner: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        if state.needsInputMonitoring {
            Banner(
                systemImage: "hand.raised.fill",
                tint: Palette.caution,
                title: "入力監視の許可も必要です",
                message: "「システム設定 › プライバシーとセキュリティ › 入力監視」でも InputHub をオンにしてください。"
            ) {
                Button("許可をリクエスト") { state.requestInputMonitoring() }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            Banner(
                systemImage: "exclamationmark.triangle.fill",
                tint: Palette.caution,
                title: "入力の監視を開始できません",
                message: "アクセシビリティは許可されていますが、イベントの受け取りを始められませんでした。InputHub を終了して開き直してください。直らない場合は、アクセシビリティの一覧から InputHub を一度削除して追加し直してください。"
            ) { EmptyView() }
        }
    }
}

/// 許可はあるのに、変換後のキーを送れない状態
struct CannotPostBanner: View {
    var body: some View {
        Banner(
            systemImage: "exclamationmark.triangle.fill",
            tint: Palette.caution,
            title: "ショートカットを送る許可を確認できません",
            message: "このままだと、ボタンを押しても何も送られません。アクセシビリティの一覧で InputHub を一度オフにしてからオンに戻し、InputHub を開き直してください。"
        ) { EmptyView() }
    }
}

// MARK: - 記録欄と修飾キー

struct RecordingDot: View {
    @State private var dim = false

    var body: some View {
        Circle()
            .fill(Color.red)
            .frame(width: 8, height: 8)
            .opacity(dim ? 0.25 : 1)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { dim = true }
            }
    }
}

/// 「記録」ボタン付きの入力欄。記録中は次に押されたボタン／キーを受け取る。
struct CaptureField<Content: View>: View {
    let isCapturing: Bool
    let prompt: String
    let canRecord: Bool
    let onRecord: () -> Void
    let onCancel: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        HStack(spacing: 10) {
            if isCapturing {
                RecordingDot()
                Text(prompt).foregroundStyle(.secondary)
            } else {
                content()
            }
            Spacer(minLength: 8)
            if isCapturing {
                Button("中止", action: onCancel)
            } else {
                Button("記録", action: onRecord)
                    .disabled(!canRecord)
                    .help(canRecord ? "次に押したボタン／キーを取り込みます" : "アクセシビリティを許可すると記録できます")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 9)
        .frame(height: 46)
        .background(shape.fill(Color(nsColor: .textBackgroundColor)))
        .overlay(shape.strokeBorder(isCapturing ? Color.accentColor : Color.primary.opacity(0.14), lineWidth: isCapturing ? 2 : 1))
    }
}

struct ModifierToggles: View {
    @Binding var modifiers: Modifiers
    /// 左右を区別した指定（右⇧ だけ、など）もできるようにするか
    var allowsSides = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<Modifiers.kinds.count, id: \.self) { index in
                let kind = Modifiers.kinds[index]
                Toggle(isOn: Binding(
                    get: { modifiers.contains(kind.generic) },
                    set: { isOn in
                        if isOn {
                            modifiers.insert(kind.generic)
                            modifiers.remove([kind.left, kind.right])
                        } else {
                            modifiers.remove(kind.generic)
                        }
                    }
                )) {
                    Text(kind.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 16)
                }
                .toggleStyle(.button)
                .help(kind.name)
            }
            if allowsSides {
                Menu(sideSummary) {
                    ForEach(0..<Modifiers.kinds.count, id: \.self) { index in
                        let kind = Modifiers.kinds[index]
                        sideToggle("左" + kind.symbol + " だけ", kind.left, kind)
                        sideToggle("右" + kind.symbol + " だけ", kind.right, kind)
                    }
                }
                .fixedSize()
                .help("左右どちらの修飾キーかを限定する")
            }
        }
    }

    private var sideSummary: String {
        let sided = modifiers.subtracting(.generic).symbols
        return sided.isEmpty ? "左右を指定" : sided.joined(separator: " ")
    }

    private func sideToggle(_ title: String, _ side: Modifiers, _ kind: Modifiers.Kind) -> some View {
        Toggle(title, isOn: Binding(
            get: { modifiers.contains(side) },
            set: { isOn in
                if isOn {
                    modifiers.insert(side)
                    modifiers.remove(kind.generic)
                } else {
                    modifiers.remove(side)
                }
            }
        ))
    }
}

/// キーの入れ替えで、対象のキーを選ぶメニュー
struct HIDKeyMenu: View {
    let key: HIDKey
    let onPick: (HIDKey) -> Void

    var body: some View {
        Menu {
            ForEach(HIDKeys.pickerGroups) { group in
                if group.id == "modifiers" {
                    ForEach(group.keys, id: \.self) { item in
                        Button(item.displayName) { onPick(item) }
                    }
                    Divider()
                } else {
                    Menu(group.title) {
                        ForEach(group.keys, id: \.self) { item in
                            Button(item.displayName) { onPick(item) }
                        }
                    }
                }
            }
        } label: {
            Text(key.displayName)
        }
        .fixedSize()
    }
}

/// 押さずに一覧からボタン／キーを選ぶメニュー
struct InputPickerMenu: View {
    /// 入力側なら true（マウスのボタンと、修飾キーの単押しも選べる）
    let includeMouseButtons: Bool
    let onPick: (Input) -> Void

    var body: some View {
        Menu("一覧から選ぶ") {
            if includeMouseButtons {
                Menu("マウスのボタン") {
                    ForEach(2..<20, id: \.self) { number in
                        Button(MouseButtons.name(number)) { onPick(.mouseButton(number)) }
                    }
                }
                Menu("修飾キーの単押し") {
                    ForEach(KeyCodes.tapModifierKeyCodes, id: \.self) { code in
                        Button(KeyCodes.name(for: code)) { onPick(.modifierTap(code)) }
                    }
                }
                Divider()
            }
            ForEach(KeyCodes.pickerGroups) { group in
                Menu(group.title) {
                    ForEach(group.codes, id: \.self) { code in
                        Button(KeyCodes.name(for: code)) { onPick(.key(code)) }
                    }
                }
            }
        }
        .fixedSize()
    }
}
