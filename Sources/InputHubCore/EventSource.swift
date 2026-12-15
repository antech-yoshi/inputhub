import CoreGraphics
import Darwin
import Foundation
import IOKit

/// あるイベントが「どこから来たか」。物理デバイス、仮想デバイス、またはイベントを送ったアプリ。
public struct EventSource: Hashable, Sendable, Identifiable {
    public enum Origin: String, Sendable {
        /// HID デバイス（マウス、キーボード、Karabiner の仮想デバイスなど）
        case hid
        /// 別のアプリがソフトウェア的に送った入力
        case process
        case unknown
    }

    public var origin: Origin
    /// ルールから参照するためのキー。判定できなかったときは nil。
    public var key: String?
    public var name: String
    public var detail: String
    public var kind: KnownSource.Kind

    public var id: String { key ?? "unknown" }

    public init(origin: Origin, key: String?, name: String, detail: String, kind: KnownSource.Kind) {
        self.origin = origin
        self.key = key
        self.name = name
        self.detail = detail
        self.kind = kind
    }

    public static let unknown = EventSource(origin: .unknown, key: nil, name: "判定できない入力元", detail: "", kind: .other)

    /// Karabiner-Elements の仮想デバイスかどうか
    public var isKarabinerVirtualDevice: Bool {
        origin == .hid && name.localizedCaseInsensitiveContains("Karabiner")
    }

    public var knownSource: KnownSource { KnownSource(name: name, kind: kind, detail: detail) }

    public static func hid(
        vendorID: Int,
        productID: Int,
        product: String,
        transport: String,
        isPointer: Bool,
        isKeyboard: Bool
    ) -> EventSource {
        var name = product.isEmpty ? String(format: "HID デバイス %04X:%04X", vendorID, productID) : product
        let isVirtual = name.localizedCaseInsensitiveContains("Karabiner")
            || name.localizedCaseInsensitiveContains("Virtual")
        // 「Karabiner DriverKit VirtualHIDKeyboard 1.8.0」のような名前は長いので言い換える
        if name.hasPrefix("Karabiner") {
            if name.contains("VirtualHIDKeyboard") { name = "Karabiner 仮想キーボード" }
            if name.contains("VirtualHIDPointing") { name = "Karabiner 仮想マウス" }
        }
        let kind: KnownSource.Kind = isVirtual ? .virtual : isPointer ? .mouse : isKeyboard ? .keyboard : .other
        let ids = String(format: "%04X:%04X", vendorID, productID)
        let detail = transport.isEmpty ? ids : "\(transport) \(ids)"
        return EventSource(
            origin: .hid,
            key: SourceKey.hid(vendorID: vendorID, productID: productID, product: product),
            name: name,
            detail: detail,
            kind: kind
        )
    }

    private static let friendlyAppNames: [String: String] = [
        "com.logi.ghub": "Logitech G HUB",
        "com.hegenberg.BetterTouchTool": "BetterTouchTool",
    ]

    /// 実行ファイルのパスから、入力を送ったアプリを割り出す。
    public static func process(executablePath: String, pid: pid_t) -> EventSource {
        let executableName = (executablePath as NSString).lastPathComponent
        let components = (executablePath as NSString).pathComponents
        // ヘルパーアプリが入れ子になっていても、いちばん外側の .app を採用する
        if let index = components.firstIndex(where: { $0.hasSuffix(".app") }) {
            let appPath = NSString.path(withComponents: Array(components[0...index]))
            let bundle = Bundle(path: appPath)
            let folderName = (components[index] as NSString).deletingPathExtension
            if let bundleID = bundle?.bundleIdentifier {
                let name = friendlyAppNames[bundleID]
                    ?? (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? folderName
                return EventSource(
                    origin: .process,
                    key: SourceKey.app(bundleID: bundleID),
                    name: name,
                    detail: "アプリが送った入力",
                    kind: .app
                )
            }
            return EventSource(
                origin: .process,
                key: SourceKey.process(name: folderName),
                name: folderName,
                detail: "アプリが送った入力",
                kind: .app
            )
        }
        let name = executableName.isEmpty ? "プロセス \(pid)" : executableName
        return EventSource(
            origin: .process,
            key: SourceKey.process(name: name),
            name: name,
            detail: "プログラムが送った入力",
            kind: .app
        )
    }
}

/// CGEvent から入力元を割り出す。イベントタップのスレッド専用（スレッドセーフではない）。
///
/// 1. 別プロセスがソフトウェア的に送ったイベントなら、そのプロセスを入力元とする
///    （こうしたイベントにも「直近に使われたキーボード」の HID 情報が付くので、先に見分ける）
/// 2. それ以外は、イベントに付いている IOHIDEvent の送信元 ID から HID デバイスを引く
///    （非公開 API。この macOS に無ければ飛ばす）
public final class SourceResolver {
    private typealias CopyHIDEventFunction = @convention(c) (UnsafeRawPointer) -> UnsafeRawPointer?
    private typealias SenderIDFunction = @convention(c) (UnsafeRawPointer) -> UInt64

    private let copyHIDEvent: CopyHIDEventFunction?
    private let senderID: SenderIDFunction?

    private var senderCache: [UInt64: EventSource] = [:]
    private var failedSenders: [UInt64: CFAbsoluteTime] = [:]
    private var processCache: [pid_t: (source: EventSource, at: CFAbsoluteTime)] = [:]

    public init() {
        let defaultHandle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        if let symbol = dlsym(defaultHandle, "CGEventCopyIOHIDEvent") {
            copyHIDEvent = unsafeBitCast(symbol, to: CopyHIDEventFunction.self)
        } else {
            copyHIDEvent = nil
        }
        if let symbol = dlsym(defaultHandle, "IOHIDEventGetSenderID") {
            senderID = unsafeBitCast(symbol, to: SenderIDFunction.self)
        } else {
            senderID = nil
        }
    }

    /// 物理デバイスの判定に使う API がこの macOS にあるか
    public var isDeviceAttributionAvailable: Bool { copyHIDEvent != nil && senderID != nil }

    public func resolve(_ event: CGEvent) -> EventSource {
        let pid = pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventSourceUnixProcessID))
        if pid > 0 { return processSource(pid) }
        return hidSource(of: event) ?? .unknown
    }

    /// イベントに付いている HID イベントの送信元レジストリ ID（診断用）
    public func senderRegistryID(of event: CGEvent) -> UInt64? {
        guard let copyHIDEvent, let senderID else { return nil }
        let pointer = UnsafeRawPointer(Unmanaged.passUnretained(event).toOpaque())
        guard let hidEvent = copyHIDEvent(pointer) else { return nil }
        let id = senderID(hidEvent)
        Unmanaged<AnyObject>.fromOpaque(hidEvent).release()
        return id == 0 ? nil : id
    }

    private func hidSource(of event: CGEvent) -> EventSource? {
        guard let id = senderRegistryID(of: event) else { return nil }
        if let cached = senderCache[id] { return cached }
        let now = CFAbsoluteTimeGetCurrent()
        if let failedAt = failedSenders[id], now - failedAt < 5 { return nil }
        if let found = Self.lookUpService(registryID: id) {
            senderCache[id] = found
            failedSenders[id] = nil
            return found
        }
        failedSenders[id] = now
        if failedSenders.count > 128 { failedSenders.removeAll() }
        return nil
    }

    /// レジストリ ID から HID サービスを探し、そのデバイスの素性を読む。
    static func lookUpService(registryID: UInt64) -> EventSource? {
        guard let matching = IORegistryEntryIDMatching(registryID) else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        // サービス自身か、その親（IOHIDInterface → IOHIDDevice）がデバイスの情報を持っている
        func property(_ key: String) -> Any? {
            IORegistryEntrySearchCFProperty(
                service,
                kIOServicePlane,
                key as CFString,
                kCFAllocatorDefault,
                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
            )
        }

        let vendorID = (property("VendorID") as? NSNumber)?.intValue ?? 0
        let productID = (property("ProductID") as? NSNumber)?.intValue ?? 0
        let product = (property("Product") as? String) ?? ""
        if vendorID == 0 && productID == 0 && product.isEmpty { return nil }
        let transport = (property("Transport") as? String) ?? ""
        let usagePage = (property("PrimaryUsagePage") as? NSNumber)?.intValue ?? 0
        let usage = (property("PrimaryUsage") as? NSNumber)?.intValue ?? 0
        return EventSource.hid(
            vendorID: vendorID,
            productID: productID,
            product: product,
            transport: transport,
            isPointer: usagePage == 1 && (usage == 1 || usage == 2),
            isKeyboard: usagePage == 1 && (usage == 6 || usage == 7)
        )
    }

    private func processSource(_ pid: pid_t) -> EventSource {
        let now = CFAbsoluteTimeGetCurrent()
        if let cached = processCache[pid], now - cached.at < 30 { return cached.source }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(cString: buffer) : ""
        let source = EventSource.process(executablePath: path, pid: pid)
        if processCache.count > 64 { processCache.removeAll() }
        processCache[pid] = (source, now)
        return source
    }
}
