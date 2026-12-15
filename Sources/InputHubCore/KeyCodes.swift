import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// 仮想キーコードの表示名と、イベントに付けるフラグ。
public enum KeyCodes {
    /// 配列に依存しないキーの名前
    public static let specialNames: [Int: String] = [
        0x24: "Return", 0x30: "Tab", 0x31: "Space", 0x33: "Delete", 0x35: "Esc",
        0x75: "Fwd Delete", 0x73: "Home", 0x77: "End", 0x74: "Page Up", 0x79: "Page Down", 0x72: "Help",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6",
        0x62: "F7", 0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
        0x69: "F13", 0x6B: "F14", 0x71: "F15", 0x6A: "F16", 0x40: "F17", 0x4F: "F18",
        0x50: "F19", 0x5A: "F20",
        0x52: "テンキー 0", 0x53: "テンキー 1", 0x54: "テンキー 2", 0x55: "テンキー 3", 0x56: "テンキー 4",
        0x57: "テンキー 5", 0x58: "テンキー 6", 0x59: "テンキー 7", 0x5B: "テンキー 8", 0x5C: "テンキー 9",
        0x41: "テンキー .", 0x43: "テンキー *", 0x45: "テンキー +", 0x4E: "テンキー -", 0x4B: "テンキー /",
        0x51: "テンキー =", 0x4C: "テンキー Enter", 0x47: "テンキー Clear", 0x5F: "テンキー ,",
        0x66: "英数", 0x68: "かな", 0x5D: "¥", 0x5E: "_", 0x0A: "§", 0x6E: "メニュー",
        0x39: "Caps Lock", 0x37: "左⌘", 0x36: "右⌘", 0x38: "左⇧", 0x3C: "右⇧",
        0x3A: "左⌥", 0x3D: "右⌥", 0x3B: "左⌃", 0x3E: "右⌃", 0x3F: "fn",
    ]

    /// 配列を調べられないときに使う US 配列での名前
    public static let ansiNames: [Int: String] = [
        0x00: "A", 0x0B: "B", 0x08: "C", 0x02: "D", 0x0E: "E", 0x03: "F", 0x05: "G", 0x04: "H",
        0x22: "I", 0x26: "J", 0x28: "K", 0x25: "L", 0x2E: "M", 0x2D: "N", 0x1F: "O", 0x23: "P",
        0x0C: "Q", 0x0F: "R", 0x01: "S", 0x11: "T", 0x20: "U", 0x09: "V", 0x0D: "W", 0x07: "X",
        0x10: "Y", 0x06: "Z",
        0x1D: "0", 0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x17: "5", 0x16: "6", 0x1A: "7",
        0x1C: "8", 0x19: "9",
        0x1B: "-", 0x18: "=", 0x21: "[", 0x1E: "]", 0x2A: "\\", 0x29: ";", 0x27: "'", 0x2B: ",",
        0x2F: ".", 0x2C: "/", 0x32: "`",
    ]

    public struct PickerGroup: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let codes: [Int]
    }

    /// 手動でキーを選ぶメニュー用の並び
    public static let pickerGroups: [PickerGroup] = [
        PickerGroup(id: "letters", title: "文字", codes: [
            0x00, 0x0B, 0x08, 0x02, 0x0E, 0x03, 0x05, 0x04, 0x22, 0x26, 0x28, 0x25, 0x2E,
            0x2D, 0x1F, 0x23, 0x0C, 0x0F, 0x01, 0x11, 0x20, 0x09, 0x0D, 0x07, 0x10, 0x06,
        ]),
        PickerGroup(id: "digits", title: "数字", codes: [0x1D, 0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19]),
        PickerGroup(id: "symbols", title: "記号", codes: [0x1B, 0x18, 0x21, 0x1E, 0x2A, 0x29, 0x27, 0x2B, 0x2F, 0x2C, 0x32]),
        PickerGroup(id: "function", title: "ファンクション", codes: [
            0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D,
            0x67, 0x6F, 0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A,
        ]),
        PickerGroup(id: "navigation", title: "移動と編集", codes: [
            0x24, 0x30, 0x31, 0x33, 0x75, 0x35, 0x7B, 0x7C, 0x7E, 0x7D, 0x73, 0x77, 0x74, 0x79,
        ]),
        PickerGroup(id: "keypad", title: "テンキー", codes: [
            0x52, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5B, 0x5C,
            0x41, 0x43, 0x45, 0x4E, 0x4B, 0x51, 0x4C, 0x47,
        ]),
        PickerGroup(id: "japanese", title: "日本語", codes: [0x66, 0x68]),
    ]

    private static let modifierKeyCodes: Set<Int> = [0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F]

    /// 実機のイベントで fn フラグが立つキー（F キー・矢印・ナビゲーション）。
    /// システムのホットキー（F11 でデスクトップ表示など）はこのフラグ込みで照合される。
    private static let functionFlagKeys: Set<Int> = [
        0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F,
        0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A,
        0x7B, 0x7C, 0x7D, 0x7E, 0x73, 0x77, 0x74, 0x79, 0x75, 0x72,
    ]

    /// 実機のイベントでテンキーフラグが立つキー（テンキーと矢印）
    private static let numericPadFlagKeys: Set<Int> = [
        0x52, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5B, 0x5C,
        0x41, 0x43, 0x45, 0x4E, 0x4B, 0x51, 0x4C, 0x47, 0x5F,
        0x7B, 0x7C, 0x7D, 0x7E,
    ]

    public static func isModifierKey(_ keyCode: Int) -> Bool { modifierKeyCodes.contains(keyCode) }

    /// 単押しを検出できる修飾キー（左⌘ 右⌘ 左⌥ 右⌥ 左⌃ 右⌃ 左⇧ 右⇧ fn）
    public static let tapModifierKeyCodes: [Int] = [0x37, 0x36, 0x3A, 0x3D, 0x3B, 0x3E, 0x38, 0x3C, 0x3F]

    /// 修飾キーごとの「左右を区別するビット」と「左右共通のマスク」
    private static let modifierBits: [Int: (device: UInt64, generic: UInt64)] = [
        0x37: (0x08, CGEventFlags.maskCommand.rawValue), 0x36: (0x10, CGEventFlags.maskCommand.rawValue),
        0x38: (0x02, CGEventFlags.maskShift.rawValue), 0x3C: (0x04, CGEventFlags.maskShift.rawValue),
        0x3A: (0x20, CGEventFlags.maskAlternate.rawValue), 0x3D: (0x40, CGEventFlags.maskAlternate.rawValue),
        0x3B: (0x01, CGEventFlags.maskControl.rawValue), 0x3E: (0x2000, CGEventFlags.maskControl.rawValue),
        0x3F: (0, CGEventFlags.maskSecondaryFn.rawValue),
    ]
    private static let allDeviceBits: UInt64 = 0x207F

    /// 修飾キーのイベント（flagsChanged）が「押した」のか「離した」のかを返す。修飾キーでなければ nil。
    public static func modifierIsDown(keyCode: Int, flags: CGEventFlags) -> Bool? {
        guard let bits = modifierBits[keyCode] else { return nil }
        let raw = flags.rawValue
        // 実機のイベントには左右を区別するビットが付くので、それを優先する
        if bits.device != 0, raw & allDeviceBits != 0 { return raw & bits.device != 0 }
        return raw & bits.generic != 0
    }

    /// その修飾キーだけを押しているときに、イベントから読める修飾キーの状態（例: 左⌘ → [⌘, 左⌘]）。
    /// fn や Caps Lock のように ⌃⌥⇧⌘ でないキーは nil。
    public static func heldModifiers(forModifierKey keyCode: Int) -> Modifiers? {
        switch keyCode {
        case 0x3B: return [.control, .leftControl]
        case 0x3E: return [.control, .rightControl]
        case 0x3A: return [.option, .leftOption]
        case 0x3D: return [.option, .rightOption]
        case 0x38: return [.shift, .leftShift]
        case 0x3C: return [.shift, .rightShift]
        case 0x37: return [.command, .leftCommand]
        case 0x36: return [.command, .rightCommand]
        default: return nil
        }
    }

    // 配列から求めた名前のキャッシュ。メインスレッドからのみ触る。
    private static var layoutCache: [Int: String] = [:]

    public static func name(for keyCode: Int) -> String {
        if let special = specialNames[keyCode] { return special }
        if Thread.isMainThread {
            if let cached = layoutCache[keyCode] { return cached }
            if let character = layoutCharacter(for: keyCode) {
                layoutCache[keyCode] = character
                return character
            }
        }
        if let ansi = ansiNames[keyCode] { return ansi }
        return "キーコード \(keyCode)"
    }

    /// 現在のキーボード配列で、そのキーに刻印されている文字。メインスレッド専用（TIS の制約）。
    static func layoutCharacter(for keyCode: Int) -> String? {
        guard keyCode >= 0, keyCode < 128,
              let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var deadKeyState: UInt32 = 0
        var characters = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { buffer -> OSStatus in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else {
                return OSStatus(paramErr)
            }
            return UCKeyTranslate(
                layout,
                UInt16(keyCode),
                UInt16(kUCKeyActionDisplay),
                0,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask),
                &deadKeyState,
                characters.count,
                &length,
                &characters
            )
        }
        guard status == noErr, length > 0 else { return nil }
        let string = String(utf16CodeUnits: characters, count: length)
        let printable = string.unicodeScalars.allSatisfy { scalar in
            scalar.value > 0x20 && scalar.value != 0x7F && !(0xF700...0xF8FF).contains(scalar.value)
        }
        guard printable, !string.isEmpty else { return nil }
        return string.uppercased()
    }

    /// 実機のキー入力と同じ見え方になるフラグを組み立てる。
    public static func eventFlags(keyCode: Int, modifiers: Modifiers) -> CGEventFlags {
        var raw: UInt64 = 0x100 // NX_NONCOALSESCEDMASK
        let modifiers = modifiers.collapsed
        // 下位ビットは「左側の修飾キー」を表すデバイス依存フラグ
        if modifiers.contains(.control) { raw |= CGEventFlags.maskControl.rawValue | 0x01 }
        if modifiers.contains(.shift) { raw |= CGEventFlags.maskShift.rawValue | 0x02 }
        if modifiers.contains(.command) { raw |= CGEventFlags.maskCommand.rawValue | 0x08 }
        if modifiers.contains(.option) { raw |= CGEventFlags.maskAlternate.rawValue | 0x20 }
        if functionFlagKeys.contains(keyCode) { raw |= CGEventFlags.maskSecondaryFn.rawValue }
        if numericPadFlagKeys.contains(keyCode) { raw |= CGEventFlags.maskNumericPad.rawValue }
        return CGEventFlags(rawValue: raw)
    }
}

public extension Modifiers {
    /// イベントのフラグから読む。左右が分かる場合は、左右を問わない指定と左右別の指定の両方を含める。
    init(cgFlags: CGEventFlags) {
        var value: Modifiers = []
        let raw = cgFlags.rawValue
        if cgFlags.contains(.maskControl) {
            value.insert(.control)
            if raw & 0x01 != 0 { value.insert(.leftControl) }
            if raw & 0x2000 != 0 { value.insert(.rightControl) }
        }
        if cgFlags.contains(.maskAlternate) {
            value.insert(.option)
            if raw & 0x20 != 0 { value.insert(.leftOption) }
            if raw & 0x40 != 0 { value.insert(.rightOption) }
        }
        if cgFlags.contains(.maskShift) {
            value.insert(.shift)
            if raw & 0x02 != 0 { value.insert(.leftShift) }
            if raw & 0x04 != 0 { value.insert(.rightShift) }
        }
        if cgFlags.contains(.maskCommand) {
            value.insert(.command)
            if raw & 0x08 != 0 { value.insert(.leftCommand) }
            if raw & 0x10 != 0 { value.insert(.rightCommand) }
        }
        self = value
    }
}

/// HID のキー（デバイスの入口で入れ替える対象）の名前と一覧
public enum HIDKeys {
    /// 仮想キーコード → HID キーボード usage（ページ 0x07）
    public static let usageByKeyCode: [Int: Int] = [
        0x00: 0x04, 0x0B: 0x05, 0x08: 0x06, 0x02: 0x07, 0x0E: 0x08, 0x03: 0x09, 0x05: 0x0A, 0x04: 0x0B,
        0x22: 0x0C, 0x26: 0x0D, 0x28: 0x0E, 0x25: 0x0F, 0x2E: 0x10, 0x2D: 0x11, 0x1F: 0x12, 0x23: 0x13,
        0x0C: 0x14, 0x0F: 0x15, 0x01: 0x16, 0x11: 0x17, 0x20: 0x18, 0x09: 0x19, 0x0D: 0x1A, 0x07: 0x1B,
        0x10: 0x1C, 0x06: 0x1D,
        0x12: 0x1E, 0x13: 0x1F, 0x14: 0x20, 0x15: 0x21, 0x17: 0x22, 0x16: 0x23, 0x1A: 0x24, 0x1C: 0x25,
        0x19: 0x26, 0x1D: 0x27,
        0x24: 0x28, 0x35: 0x29, 0x33: 0x2A, 0x30: 0x2B, 0x31: 0x2C, 0x1B: 0x2D, 0x18: 0x2E, 0x21: 0x2F,
        0x1E: 0x30, 0x2A: 0x31, 0x29: 0x33, 0x27: 0x34, 0x32: 0x35, 0x2B: 0x36, 0x2F: 0x37, 0x2C: 0x38,
        0x39: 0x39,
        0x7A: 0x3A, 0x78: 0x3B, 0x63: 0x3C, 0x76: 0x3D, 0x60: 0x3E, 0x61: 0x3F, 0x62: 0x40, 0x64: 0x41,
        0x65: 0x42, 0x6D: 0x43, 0x67: 0x44, 0x6F: 0x45,
        0x69: 0x68, 0x6B: 0x69, 0x71: 0x6A, 0x6A: 0x6B, 0x40: 0x6C, 0x4F: 0x6D, 0x50: 0x6E, 0x5A: 0x6F,
        0x72: 0x49, 0x73: 0x4A, 0x74: 0x4B, 0x75: 0x4C, 0x77: 0x4D, 0x79: 0x4E,
        0x7C: 0x4F, 0x7B: 0x50, 0x7D: 0x51, 0x7E: 0x52,
        0x47: 0x53, 0x4B: 0x54, 0x43: 0x55, 0x4E: 0x56, 0x45: 0x57, 0x4C: 0x58,
        0x53: 0x59, 0x54: 0x5A, 0x55: 0x5B, 0x56: 0x5C, 0x57: 0x5D, 0x58: 0x5E, 0x59: 0x5F, 0x5B: 0x60,
        0x5C: 0x61, 0x52: 0x62, 0x41: 0x63, 0x51: 0x67,
        0x6E: 0x65, 0x66: 0x91, 0x68: 0x90, 0x5D: 0x89, 0x5E: 0x87, 0x5F: 0x85, 0x0A: 0x64,
        0x3B: 0xE0, 0x38: 0xE1, 0x3A: 0xE2, 0x37: 0xE3, 0x3E: 0xE4, 0x3C: 0xE5, 0x3D: 0xE6, 0x36: 0xE7,
    ]

    public static let keyCodeByUsage: [Int: Int] = Dictionary(
        usageByKeyCode.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first }
    )

    public static func key(forKeyCode keyCode: Int) -> HIDKey? {
        if keyCode == 0x3F { return .fn }
        return usageByKeyCode[keyCode].map(HIDKey.keyboard)
    }

    public static func name(_ key: HIDKey) -> String {
        if key == .fn { return "fn" }
        if key.page == 0x07, let keyCode = keyCodeByUsage[key.usage] { return KeyCodes.name(for: keyCode) }
        return String(format: "HID %02X:%02X", key.page, key.usage)
    }

    public struct Group: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let keys: [HIDKey]
    }

    /// 入れ替えの対象を選ぶメニュー用の並び（修飾キーを先頭に）
    public static let pickerGroups: [Group] = {
        var groups = [Group(id: "modifiers", title: "修飾キー", keys:
            [0x39, 0xE0, 0xE1, 0xE2, 0xE3, 0xE4, 0xE5, 0xE6, 0xE7].map(HIDKey.keyboard) + [.fn])]
        for group in KeyCodes.pickerGroups {
            groups.append(Group(id: group.id, title: group.title, keys: group.codes.compactMap { key(forKeyCode: $0) }))
        }
        groups.append(Group(id: "others", title: "その他", keys: [.keyboard(0x65)]))
        return groups
    }()
}
