import Foundation
import IOKit
import IOKit.hidsystem

/// キーの入れ替えを、macOS 標準の機構（HID サービスの UserKeyMapping）でデバイスごとに適用する。
///
/// `hidutil property --set` と同じ仕組みで、ドライバに近い層で入れ替わるため、
/// 修飾キーも含めて「最初からそのキーだった」ように振る舞う。再起動やつなぎ直しで消えるので、
/// 起動時・設定変更時・デバイスの接続時に呼び直す。メインスレッドで使う。
public final class KeyMapper {
    private static let propertyKey = "UserKeyMapping" as CFString
    private static let sourceField = "HIDKeyboardModifierMappingSrc"
    private static let destinationField = "HIDKeyboardModifierMappingDst"

    /// このアプリが入れ替えを設定したサービス（レジストリ ID）。ほかで設定されたものには触らない。
    private var applied: Set<UInt64> = []

    public init() {}

    public struct Result: Sendable {
        /// 入れ替えを適用中のデバイス（SourceKey）
        public var activeSourceKeys: Set<String> = []
        public var failures = 0
    }

    private struct Service {
        let client: IOHIDServiceClient
        let registryID: UInt64
        let sourceKey: String
        let isVirtual: Bool
    }

    /// 接続中のキーボードのサービスを列挙して `body` に渡す。
    /// サービスは親（イベントシステムのクライアント）が生きている間しか使えないので、この中だけで触る。
    private func withKeyboardServices<T>(_ body: ([Service]) -> T) -> T {
        let system = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        let clients = (IOHIDEventSystemClientCopyServices(system) as? [IOHIDServiceClient]) ?? []
        let services: [Service] = clients.compactMap { client in
            guard IOHIDServiceClientConformsTo(client, 0x01, 0x06) != 0 else { return nil }
            func number(_ key: String) -> Int {
                (IOHIDServiceClientCopyProperty(client, key as CFString) as? NSNumber)?.intValue ?? 0
            }
            let product = (IOHIDServiceClientCopyProperty(client, "Product" as CFString) as? String) ?? ""
            let vendorID = number("VendorID"), productID = number("ProductID")
            if vendorID == 0 && productID == 0 && product.isEmpty { return nil }
            let registryID = (IOHIDServiceClientGetRegistryID(client) as? NSNumber)?.uint64Value ?? 0
            return Service(
                client: client,
                registryID: registryID,
                sourceKey: SourceKey.hid(vendorID: vendorID, productID: productID, product: product),
                // ほかのリマッパー（Karabiner など）の仮想キーボードには重ねて設定しない
                isVirtual: product.localizedCaseInsensitiveContains("Karabiner")
                    || product.localizedCaseInsensitiveContains("Virtual")
            )
        }
        return withExtendedLifetime(system) { body(services) }
    }

    private static func mapping(of client: IOHIDServiceClient) -> [UInt64: UInt64] {
        guard let list = IOHIDServiceClientCopyProperty(client, propertyKey) as? [[String: Any]] else { return [:] }
        var result: [UInt64: UInt64] = [:]
        for item in list {
            if let source = (item[sourceField] as? NSNumber)?.uint64Value,
               let destination = (item[destinationField] as? NSNumber)?.uint64Value {
                result[source] = destination
            }
        }
        return result
    }

    /// 設定どおりになるよう、接続中のキーボードの入れ替えを更新する。
    @discardableResult
    public func apply(config: Config) -> Result {
        withKeyboardServices { services in
            apply(config: config, to: services)
        }
    }

    private func apply(config: Config, to services: [Service]) -> Result {
        var result = Result()
        for service in services where !service.isVirtual {
            let swaps = config.isEnabled ? config.effectiveKeySwaps(for: service.sourceKey) : []
            var desired: [UInt64: UInt64] = [:]
            for swap in swaps { desired[swap.from.mappingValue] = swap.to.mappingValue }

            // 入れ替えの指定が無く、これまで自分で設定したこともないデバイスには触らない
            if desired.isEmpty && !applied.contains(service.registryID) { continue }

            if Self.mapping(of: service.client) != desired {
                let list: [[String: NSNumber]] = desired.map {
                    [Self.sourceField: NSNumber(value: $0.key), Self.destinationField: NSNumber(value: $0.value)]
                }
                if !IOHIDServiceClientSetProperty(service.client, Self.propertyKey, list as CFArray) {
                    result.failures += 1
                    continue
                }
            }
            if desired.isEmpty {
                applied.remove(service.registryID)
            } else {
                applied.insert(service.registryID)
                result.activeSourceKeys.insert(service.sourceKey)
            }
        }
        return result
    }

    /// このアプリが設定した入れ替えをすべて外す（終了時や一時停止時）。
    public func clear() {
        withKeyboardServices { services in
            for service in services where applied.contains(service.registryID) {
                _ = IOHIDServiceClientSetProperty(service.client, Self.propertyKey, [] as CFArray)
            }
        }
        applied.removeAll()
    }

    /// 診断用: 接続中のキーボードに現在かかっている入れ替えを読む。
    public func currentMappings() -> [(sourceKey: String, mapping: [UInt64: UInt64])] {
        withKeyboardServices { services in
            services.map { ($0.sourceKey, Self.mapping(of: $0.client)) }
        }
    }
}
