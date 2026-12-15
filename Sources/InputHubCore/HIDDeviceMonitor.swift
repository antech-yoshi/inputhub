import Foundation
import IOKit
import IOKit.hid

private let hidDeviceCallback: IOHIDDeviceCallback = { context, _, _, _ in
    guard let context else { return }
    Unmanaged<HIDDeviceMonitor>.fromOpaque(context).takeUnretainedValue().scheduleRefresh()
}

/// 接続中のキーボードとマウスの一覧を保つ。
///
/// デバイスを開かずに列挙だけするので、「入力監視」の許可は要らない。メインスレッドで使う。
public final class HIDDeviceMonitor {
    private let manager: IOHIDManager
    private var refreshScheduled = false
    private var started = false

    public private(set) var devices: [EventSource] = []
    public var onChange: (([EventSource]) -> Void)?

    public init() {
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    public func start() {
        guard !started else { return }
        started = true
        let genericDesktop = 0x01
        let usages = [0x01, 0x02, 0x06, 0x07] // Pointer, Mouse, Keyboard, Keypad
        let matching: [[String: Any]] = usages.map {
            [kIOHIDDeviceUsagePageKey: genericDesktop, kIOHIDDeviceUsageKey: $0]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, hidDeviceCallback, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, hidDeviceCallback, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        refresh()
    }

    fileprivate func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.refreshScheduled = false
            self?.refresh()
        }
    }

    /// 一覧を読み直し、変化があれば `onChange` を呼ぶ。
    public func refresh() {
        let current = Self.aggregate(IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? [])
        if current != devices {
            devices = current
            onChange?(current)
        }
    }

    /// 1 台のデバイスが複数の HID インターフェース（マウス用・キーボード用など）を持つので、1 行にまとめる。
    private static func aggregate(_ set: Set<IOHIDDevice>) -> [EventSource] {
        struct Info {
            var vendorID: Int
            var productID: Int
            var product: String
            var transport: String
            var isPointer = false
            var isKeyboard = false
        }

        var byKey: [String: Info] = [:]
        for device in set {
            func int(_ key: String) -> Int {
                (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue ?? 0
            }
            func string(_ key: String) -> String {
                (IOHIDDeviceGetProperty(device, key as CFString) as? String) ?? ""
            }

            let vendorID = int(kIOHIDVendorIDKey)
            let productID = int(kIOHIDProductIDKey)
            let product = string(kIOHIDProductKey)
            if vendorID == 0 && productID == 0 && product.isEmpty { continue }

            var pairs: [(page: Int, usage: Int)] = [(int(kIOHIDPrimaryUsagePageKey), int(kIOHIDPrimaryUsageKey))]
            if let list = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Any]] {
                for item in list {
                    let page = (item[kIOHIDDeviceUsagePageKey] as? NSNumber)?.intValue ?? 0
                    let usage = (item[kIOHIDDeviceUsageKey] as? NSNumber)?.intValue ?? 0
                    pairs.append((page, usage))
                }
            }

            let key = SourceKey.hid(vendorID: vendorID, productID: productID, product: product)
            var info = byKey[key] ?? Info(
                vendorID: vendorID,
                productID: productID,
                product: product,
                transport: string(kIOHIDTransportKey)
            )
            if info.transport.isEmpty { info.transport = string(kIOHIDTransportKey) }
            for pair in pairs where pair.page == 0x01 {
                if pair.usage == 0x01 || pair.usage == 0x02 { info.isPointer = true }
                if pair.usage == 0x06 || pair.usage == 0x07 { info.isKeyboard = true }
            }
            byKey[key] = info
        }

        let sources = byKey.values.map {
            EventSource.hid(
                vendorID: $0.vendorID,
                productID: $0.productID,
                product: $0.product,
                transport: $0.transport,
                isPointer: $0.isPointer,
                isKeyboard: $0.isKeyboard
            )
        }
        func rank(_ kind: KnownSource.Kind) -> Int {
            switch kind {
            case .mouse: return 0
            case .keyboard: return 1
            case .other: return 2
            case .app: return 3
            case .virtual: return 4
            }
        }
        return sources.sorted {
            let (a, b) = (rank($0.kind), rank($1.kind))
            return a != b ? a < b : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
