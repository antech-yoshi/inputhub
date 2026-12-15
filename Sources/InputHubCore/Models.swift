import Foundation

// MARK: - 修飾キー

/// ⌃⌥⇧⌘ の組み合わせ。左右を問わない指定と、左右を区別する指定の両方を持てる。
public struct Modifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    // 左右を問わない指定
    public static let control = Modifiers(rawValue: 1 << 0)
    public static let option = Modifiers(rawValue: 1 << 1)
    public static let shift = Modifiers(rawValue: 1 << 2)
    public static let command = Modifiers(rawValue: 1 << 3)

    // 左右を区別する指定
    public static let leftControl = Modifiers(rawValue: 1 << 4)
    public static let rightControl = Modifiers(rawValue: 1 << 5)
    public static let leftOption = Modifiers(rawValue: 1 << 6)
    public static let rightOption = Modifiers(rawValue: 1 << 7)
    public static let leftShift = Modifiers(rawValue: 1 << 8)
    public static let rightShift = Modifiers(rawValue: 1 << 9)
    public static let leftCommand = Modifiers(rawValue: 1 << 10)
    public static let rightCommand = Modifiers(rawValue: 1 << 11)

    public static let generic: Modifiers = [.control, .option, .shift, .command]

    public struct Kind: Sendable {
        public let generic: Modifiers
        public let left: Modifiers
        public let right: Modifiers
        public let symbol: String
        public let name: String
    }

    /// 表示順（macOS 標準の ⌃⌥⇧⌘）
    public static let kinds: [Kind] = [
        Kind(generic: .control, left: .leftControl, right: .rightControl, symbol: "⌃", name: "Control"),
        Kind(generic: .option, left: .leftOption, right: .rightOption, symbol: "⌥", name: "Option"),
        Kind(generic: .shift, left: .leftShift, right: .rightShift, symbol: "⇧", name: "Shift"),
        Kind(generic: .command, left: .leftCommand, right: .rightCommand, symbol: "⌘", name: "Command"),
    ]

    public static let ordered: [(modifier: Modifiers, symbol: String, name: String)] =
        kinds.map { ($0.generic, $0.symbol, $0.name) }

    /// 指定の数（多いほど限定的なルール）
    public var count: Int { rawValue.nonzeroBitCount }

    public var symbols: [String] {
        var result: [String] = []
        for kind in Modifiers.kinds {
            if contains(kind.generic) {
                result.append(kind.symbol)
            } else {
                if contains(kind.left) { result.append("左" + kind.symbol) }
                if contains(kind.right) { result.append("右" + kind.symbol) }
            }
        }
        return result
    }

    /// 左右の区別を落とす（イベントから読んだ値を、記録や表示に使うとき）
    public var withoutSides: Modifiers { intersection(.generic) }

    /// 左右どちらかの指定があれば、左右を問わない指定にまとめる（出力に使うとき）
    public var collapsed: Modifiers {
        var result: Modifiers = []
        for kind in Modifiers.kinds where contains(kind.generic) || contains(kind.left) || contains(kind.right) {
            result.insert(kind.generic)
        }
        return result
    }

    /// 実際に押されている修飾キー（self）から、ルールが要求した分（required）を除いた残り。
    /// 「右⇧ + ; → ←」のようなルールで、右⇧ は消費し、同時に押している ⌘ などはそのまま出力に付けるために使う。
    public func passingThrough(required: Modifiers) -> Modifiers {
        var result: Modifiers = []
        for kind in Modifiers.kinds where contains(kind.generic) {
            if required.contains(kind.generic) { continue }
            let leftHeld = contains(kind.left)
            let rightHeld = contains(kind.right)
            if !leftHeld && !rightHeld {
                result.insert(kind.generic)
                continue
            }
            let leftRemains = leftHeld && !required.contains(kind.left)
            let rightRemains = rightHeld && !required.contains(kind.right)
            if leftRemains || rightRemains { result.insert(kind.generic) }
        }
        return result
    }

    /// 実際に押されている修飾キー（self、イベントから読んだ値）が、指定（required）とちょうど一致するか。
    /// 指定に無い修飾キーが 1 つでも押されていれば一致しない。左右の指定がある種類は、その側だけが押されていること。
    public func matchesExactly(_ required: Modifiers) -> Bool {
        guard !required.isEmpty else { return false }
        for kind in Modifiers.kinds {
            let wantsEither = required.contains(kind.generic)
            let wantsLeft = required.contains(kind.left)
            let wantsRight = required.contains(kind.right)
            let held = contains(kind.generic)
            guard wantsEither || wantsLeft || wantsRight else {
                if held { return false }
                continue
            }
            guard held else { return false }
            if wantsEither { continue }
            if contains(kind.left) != wantsLeft || contains(kind.right) != wantsRight { return false }
        }
        return true
    }
}

// MARK: - 入力（トリガーになるボタン／キー）

public struct Input: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case key
        case mouseButton
        /// 修飾キーを、ほかのキーと組み合わせずに単独で押して離す
        case modifierTap
    }

    public var kind: Kind
    /// `key` と `modifierTap` は仮想キーコード、`mouseButton` は macOS のボタン番号（0=左, 1=右, 2=中, 3〜）。
    /// ボタン番号は BetterTouchTool の「ボタン N」と同じ。
    public var code: Int

    public init(kind: Kind, code: Int) {
        self.kind = kind
        self.code = code
    }

    public static func key(_ code: Int) -> Input { Input(kind: .key, code: code) }
    public static func mouseButton(_ number: Int) -> Input { Input(kind: .mouseButton, code: number) }
    public static func modifierTap(_ code: Int) -> Input { Input(kind: .modifierTap, code: code) }
    /// 未設定を表す値
    public static let unset = Input(kind: .key, code: -1)

    public var isSet: Bool { code >= 0 }

    public var displayName: String {
        guard isSet else { return "未設定" }
        switch kind {
        case .key: return KeyCodes.name(for: code)
        case .mouseButton: return MouseButtons.name(code)
        case .modifierTap: return KeyCodes.name(for: code) + " 単押し"
        }
    }
}

public enum MouseButtons {
    public static func name(_ number: Int) -> String {
        switch number {
        case 0: return "左クリック"
        case 1: return "右クリック"
        case 2: return "中ボタン"
        default: return "ボタン \(number)"
        }
    }
}

// MARK: - 出力（アクション）

public struct Action: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// キーボードショートカットを送る
        case shortcut
        /// 何も送らない（入力を捨てる）
        case block
    }

    public var kind: Kind
    public var keyCode: Int
    public var modifiers: Modifiers

    public init(kind: Kind, keyCode: Int = -1, modifiers: Modifiers = []) {
        self.kind = kind
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public static func shortcut(_ keyCode: Int, _ modifiers: Modifiers = []) -> Action {
        Action(kind: .shortcut, keyCode: keyCode, modifiers: modifiers)
    }

    public static let block = Action(kind: .block)

    public var isComplete: Bool {
        switch kind {
        case .shortcut: return keyCode >= 0
        case .block: return true
        }
    }

    /// キーキャップ表示用（例: ["⌘", "W"]）
    public var displayParts: [String] {
        switch kind {
        case .shortcut:
            guard keyCode >= 0 else { return [] }
            return modifiers.symbols + [KeyCodes.name(for: keyCode)]
        case .block:
            return []
        }
    }

    public var displayString: String {
        switch kind {
        case .shortcut: return keyCode >= 0 ? displayParts.joined() : "未設定"
        case .block: return "無効化"
        }
    }

    private enum CodingKeys: String, CodingKey { case kind, keyCode, modifiers }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        keyCode = try c.decodeIfPresent(Int.self, forKey: .keyCode) ?? -1
        modifiers = try c.decodeIfPresent(Modifiers.self, forKey: .modifiers) ?? []
    }
}

// MARK: - ルール

public struct Rule: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var isEnabled: Bool
    public var note: String
    /// 対象デバイス（`SourceKey`）。空なら「すべてのデバイス」。
    public var sourceKeys: [String]
    public var input: Input
    /// 一緒に押されている必要がある修飾キー
    public var modifiers: Modifiers
    public var action: Action
    /// 対象アプリの bundle identifier。空なら「すべてのアプリ」。
    public var appBundleIDs: [String]
    /// 押している間、出力キーをリピートするか
    public var repeats: Bool
    /// ルールが要求した修飾キー以外に押されている修飾キーを、出力にそのまま付けるか
    public var passesModifiers: Bool

    public init(
        id: UUID = UUID(),
        isEnabled: Bool = true,
        note: String = "",
        sourceKeys: [String] = [],
        input: Input,
        modifiers: Modifiers = [],
        action: Action,
        appBundleIDs: [String] = [],
        repeats: Bool = false,
        passesModifiers: Bool = false
    ) {
        self.id = id
        self.isEnabled = isEnabled
        self.note = note
        self.sourceKeys = sourceKeys
        self.input = input
        self.modifiers = modifiers
        self.action = action
        self.appBundleIDs = appBundleIDs
        self.repeats = repeats
        self.passesModifiers = passesModifiers
    }

    private enum CodingKeys: String, CodingKey {
        case id, isEnabled, note, sourceKeys, input, modifiers, action, appBundleIDs, repeats, passesModifiers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        sourceKeys = try c.decodeIfPresent([String].self, forKey: .sourceKeys) ?? []
        input = try c.decode(Input.self, forKey: .input)
        modifiers = try c.decodeIfPresent(Modifiers.self, forKey: .modifiers) ?? []
        action = try c.decode(Action.self, forKey: .action)
        appBundleIDs = try c.decodeIfPresent([String].self, forKey: .appBundleIDs) ?? []
        repeats = try c.decodeIfPresent(Bool.self, forKey: .repeats) ?? false
        passesModifiers = try c.decodeIfPresent(Bool.self, forKey: .passesModifiers) ?? false
    }

    /// 入力条件（デバイス・入力・修飾キー・対象アプリ）がまったく同じか
    public func hasSameCondition(as other: Rule) -> Bool {
        input == other.input
            && modifiers == other.modifiers
            && Set(sourceKeys) == Set(other.sourceKeys)
            && Set(appBundleIDs) == Set(other.appBundleIDs)
    }
}

// MARK: - 入力元（デバイス／アプリ）の記録

public struct KnownSource: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case mouse, keyboard, virtual, app, other
    }

    public var name: String
    public var kind: Kind
    public var detail: String

    public init(name: String, kind: Kind, detail: String) {
        self.name = name
        self.kind = kind
        self.detail = detail
    }
}

// MARK: - キーの入れ替え（デバイスの入口で行う）

/// HID のキー（usage page と usage）。キーボードのキーはページ 0x07。
public struct HIDKey: Codable, Hashable, Sendable {
    public var page: Int
    public var usage: Int

    public init(page: Int, usage: Int) {
        self.page = page
        self.usage = usage
    }

    public static func keyboard(_ usage: Int) -> HIDKey { HIDKey(page: 0x07, usage: usage) }
    /// Apple キーボードの fn（地球儀）キー
    public static let fn = HIDKey(page: 0xFF, usage: 0x03)

    /// macOS のキー入れ替え機構（UserKeyMapping）に渡す値
    public var mappingValue: UInt64 { (UInt64(page) << 32) | UInt64(usage) }
    public var displayName: String { HIDKeys.name(self) }
}

/// 「このキーを押したら、あのキーとして扱う」という 1 件の入れ替え
public struct KeySwap: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var from: HIDKey
    public var to: HIDKey

    public init(id: UUID = UUID(), from: HIDKey, to: HIDKey) {
        self.id = id
        self.from = from
        self.to = to
    }

    private enum CodingKeys: String, CodingKey { case id, from, to }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        from = try c.decode(HIDKey.self, forKey: .from)
        to = try c.decode(HIDKey.self, forKey: .to)
    }
}

// MARK: - ウィンドウの移動

/// 修飾キーを押したままマウスを動かすと、カーソルの下のウィンドウが一緒に動く機能の設定
public struct WindowMoveSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    /// 押している間だけ働く修飾キーの組み合わせ（左右を区別した指定もできる）
    public var modifiers: Modifiers
    /// つかんだウィンドウを手前に出すか（そのアプリを前面にして、ウィンドウを一番上にする）
    public var raisesWindow: Bool
    /// 画面の端に寄せて離したときに、最大化や左右半分に並べるか
    public var snapsToEdges: Bool

    /// 初めてオンにしたときの組み合わせ。ふだん単独では押さないものにしてある。
    public static let defaultModifiers: Modifiers = [.control, .option]

    public init(
        isEnabled: Bool = false,
        modifiers: Modifiers = WindowMoveSettings.defaultModifiers,
        raisesWindow: Bool = true,
        snapsToEdges: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.modifiers = modifiers
        self.raisesWindow = raisesWindow
        self.snapsToEdges = snapsToEdges
    }

    /// 実際に働く設定か（オンで、修飾キーが 1 つ以上選ばれている）
    public var isActive: Bool { isEnabled && !modifiers.isEmpty }

    private enum CodingKeys: String, CodingKey { case isEnabled, modifiers, raisesWindow, snapsToEdges }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        modifiers = try c.decodeIfPresent(Modifiers.self, forKey: .modifiers) ?? WindowMoveSettings.defaultModifiers
        raisesWindow = try c.decodeIfPresent(Bool.self, forKey: .raisesWindow) ?? true
        snapsToEdges = try c.decodeIfPresent(Bool.self, forKey: .snapsToEdges) ?? true
    }
}

// MARK: - 設定ファイル全体

public struct Config: Codable, Equatable, Sendable {
    public var version: Int
    public var isEnabled: Bool
    public var rules: [Rule]
    /// デバイスに付けた別名（SourceKey → 表示名）
    public var aliases: [String: String]
    /// これまでに見えた入力元の名前（切断中でも表示できるように）
    public var knownSources: [String: KnownSource]
    /// キーの入れ替え。キーは SourceKey、または `Config.allKeyboards`（すべてのキーボード）。
    public var keyMaps: [String: [KeySwap]]
    /// 修飾キーとマウスの移動でウィンドウを動かす機能
    public var windowMove: WindowMoveSettings

    /// `keyMaps` で「すべてのキーボード」を表すキー
    public static let allKeyboards = "*"

    public init(
        version: Int = 1,
        isEnabled: Bool = true,
        rules: [Rule] = [],
        aliases: [String: String] = [:],
        knownSources: [String: KnownSource] = [:],
        keyMaps: [String: [KeySwap]] = [:],
        windowMove: WindowMoveSettings = WindowMoveSettings()
    ) {
        self.version = version
        self.isEnabled = isEnabled
        self.rules = rules
        self.aliases = aliases
        self.knownSources = knownSources
        self.keyMaps = keyMaps
        self.windowMove = windowMove
    }

    private enum CodingKeys: String, CodingKey {
        case version, isEnabled, rules, aliases, knownSources, keyMaps, windowMove
    }

    /// あるデバイスに実際に適用する入れ替え。デバイス専用の指定が優先で、
    /// 同じキーの指定が無ければ「すべてのキーボード」の指定も加わる。
    public func effectiveKeySwaps(for sourceKey: String) -> [KeySwap] {
        let own = (keyMaps[sourceKey] ?? []).filter { $0.from != $0.to }
        let overridden = Set((keyMaps[sourceKey] ?? []).map(\.from))
        let shared = (keyMaps[Config.allKeyboards] ?? []).filter { $0.from != $0.to && !overridden.contains($0.from) }
        return own + shared
    }

    /// 壊れたルールが 1 件あっても、残りは読み込めるようにする。
    private struct LossyRule: Decodable {
        let rule: Rule?
        init(from decoder: Decoder) throws { rule = try? Rule(from: decoder) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        rules = (try c.decodeIfPresent([LossyRule].self, forKey: .rules) ?? []).compactMap(\.rule)
        aliases = try c.decodeIfPresent([String: String].self, forKey: .aliases) ?? [:]
        knownSources = try c.decodeIfPresent([String: KnownSource].self, forKey: .knownSources) ?? [:]
        keyMaps = try c.decodeIfPresent([String: [KeySwap]].self, forKey: .keyMaps) ?? [:]
        // 壊れていても、ほかの設定は読み込めるようにする
        windowMove = (try? c.decodeIfPresent(WindowMoveSettings.self, forKey: .windowMove)) ?? WindowMoveSettings()
    }

    public static func decode(from data: Data) throws -> Config {
        try JSONDecoder().decode(Config.self, from: data)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

// MARK: - 入力元のキー

/// ルールが「どのデバイスからの入力か」を指すための文字列キー。
public enum SourceKey {
    public static func hid(vendorID: Int, productID: Int, product: String) -> String {
        if vendorID == 0 && productID == 0 {
            return "hid:0000:0000:" + product
        }
        return String(format: "hid:%04x:%04x", vendorID, productID)
    }

    public static func app(bundleID: String) -> String { "app:" + bundleID }
    public static func process(name: String) -> String { "proc:" + name }
}
