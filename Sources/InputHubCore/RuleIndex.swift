import Foundation

/// 有効なルールを入力ごとに引けるようにしたもの。イベントタップのスレッドから読む。
public struct RuleIndex: Sendable {
    private let byInput: [Input: [Rule]]

    public init(rules: [Rule]) {
        var map: [Input: [Rule]] = [:]
        for rule in rules where rule.isEnabled && rule.input.isSet && rule.action.isComplete {
            map[rule.input, default: []].append(rule)
        }
        byInput = map
    }

    public var isEmpty: Bool { byInput.isEmpty }

    public func candidates(for input: Input) -> [Rule] { byInput[input] ?? [] }

    /// この入力のルールに、デバイスを限定したものがあるか（あれば入力元の判定が必要）
    public func needsSource(for input: Input) -> Bool {
        candidates(for: input).contains { !$0.sourceKeys.isEmpty }
    }

    /// 条件に合うルールのうち、いちばん限定的なものを返す。
    /// 優先順位: アプリ限定 > デバイス限定 > 修飾キーの数。同点なら上にあるルール。
    public func match(input: Input, modifiers: Modifiers, sourceKey: String?, appBundleID: String?) -> Rule? {
        var best: Rule?
        var bestScore = -1
        for rule in candidates(for: input) {
            guard modifiers.isSuperset(of: rule.modifiers) else { continue }
            if !rule.sourceKeys.isEmpty {
                guard let sourceKey, rule.sourceKeys.contains(sourceKey) else { continue }
            }
            if !rule.appBundleIDs.isEmpty {
                guard let appBundleID, rule.appBundleIDs.contains(appBundleID) else { continue }
            }
            let score = (rule.appBundleIDs.isEmpty ? 0 : 100)
                + (rule.sourceKeys.isEmpty ? 0 : 10)
                + rule.modifiers.count
            if score > bestScore {
                best = rule
                bestScore = score
            }
        }
        return best
    }
}
