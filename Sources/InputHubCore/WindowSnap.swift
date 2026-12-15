import CoreGraphics
import Foundation

// ウィンドウを画面の端に寄せたときに、最大化や左右半分に並べるための判定。
// macOS 標準の同じ機能は、タイトルバーをマウスでドラッグしたときにしか働かないので、
// 修飾キーとマウスの移動で動かすときのために、同じ並べ方をここで決める。
// 座標はすべて、画面全体の左上が原点（CoreGraphics の座標）。

/// 画面 1 枚の範囲
public struct SnapScreen: Equatable, Sendable {
    public var frame: CGRect
    /// メニューバーと Dock を除いた、ウィンドウを置ける範囲
    public var visibleFrame: CGRect

    public init(frame: CGRect, visibleFrame: CGRect) {
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

/// 並べ方
public enum SnapKind: String, CaseIterable, Sendable {
    case fill, leftHalf, rightHalf, topLeft, topRight, bottomLeft, bottomRight

    public var displayName: String {
        switch self {
        case .fill: return "最大化"
        case .leftHalf: return "左半分"
        case .rightHalf: return "右半分"
        case .topLeft: return "左上"
        case .topRight: return "右上"
        case .bottomLeft: return "左下"
        case .bottomRight: return "右下"
        }
    }
}

/// カーソルの位置から決まった、並べる候補
public struct SnapTarget: Equatable, Sendable {
    public var kind: SnapKind
    /// 並べたあとのウィンドウの範囲
    public var frame: CGRect
    /// ほかの画面と接している端か。カーソルが隣の画面へ通り過ぎるだけの場面と区別するため、
    /// この端では少し止まってから候補にする
    public var isOnSharedEdge: Bool

    public init(kind: SnapKind, frame: CGRect, isOnSharedEdge: Bool) {
        self.kind = kind
        self.frame = frame
        self.isOnSharedEdge = isOnSharedEdge
    }
}

public enum SnapGeometry {
    /// 画面の端とみなす幅（ポイント）
    public static let edgeBand: CGFloat = 6
    /// ほかの画面と接している端で、端とみなす幅。カーソルが止まらずに通り過ぎやすいので広めにする
    public static let sharedEdgeBand: CGFloat = 14
    /// 角（4 分の 1）とみなす、端に沿った長さ
    public static let cornerSpan: CGFloat = 110
    /// ほかの画面と接している端で、候補にするまでにカーソルが留まっている時間
    public static let sharedEdgeDwell: TimeInterval = 0.3
    /// macOS の「並べたウィンドウの余白」がオンのときの余白
    public static let tiledWindowMargin: CGFloat = 8

    /// カーソルが画面の端にあれば、並べる候補を返す。
    ///
    /// origin は、カーソルが最後に「ほかの画面と接している端」から離れていたときの位置。
    /// 画面どうしが接している端には壁が無いので、端へ寄せるとカーソルが隣の画面へ少し入り込む。
    /// そのときは、入り込んだ先の画面ではなく、寄せてきた側の画面の端にいるものとして扱う。
    public static func target(at cursor: CGPoint, cameFrom origin: CGPoint?, screens: [SnapScreen], margin: CGFloat) -> SnapTarget? {
        if let origin,
           let home = screens.first(where: { $0.frame.contains(origin) }),
           !home.frame.contains(cursor) {
            let clamped = CGPoint(
                x: min(max(cursor.x, home.frame.minX), home.frame.maxX - 1),
                y: min(max(cursor.y, home.frame.minY), home.frame.maxY - 1)
            )
            if hypot(cursor.x - clamped.x, cursor.y - clamped.y) <= sharedEdgeBand {
                return target(at: clamped, screens: screens, margin: margin)
            }
        }
        return target(at: cursor, screens: screens, margin: margin)
    }

    /// カーソルが、ほかの画面と接している端の近くにあるか
    public static func isNearSharedEdge(_ cursor: CGPoint, screens: [SnapScreen]) -> Bool {
        guard let screen = screens.first(where: { $0.frame.contains(cursor) }) else { return false }
        let frame = screen.frame
        func isShared(_ probe: CGPoint) -> Bool {
            screens.contains { $0.frame != frame && $0.frame.contains(probe) }
        }
        return (cursor.x - frame.minX < sharedEdgeBand && isShared(CGPoint(x: frame.minX - 1, y: cursor.y)))
            || (frame.maxX - cursor.x < sharedEdgeBand && isShared(CGPoint(x: frame.maxX + 1, y: cursor.y)))
            || (cursor.y - frame.minY < sharedEdgeBand && isShared(CGPoint(x: cursor.x, y: frame.minY - 1)))
            || (frame.maxY - cursor.y < sharedEdgeBand && isShared(CGPoint(x: cursor.x, y: frame.maxY + 1)))
    }

    /// カーソルが画面の端にあれば、並べる候補を返す（カーソルのある画面だけを見る）。
    public static func target(at cursor: CGPoint, screens: [SnapScreen], margin: CGFloat) -> SnapTarget? {
        guard let screen = screens.first(where: { $0.frame.contains(cursor) }) else { return nil }
        let frame = screen.frame
        func isShared(_ probe: CGPoint) -> Bool {
            screens.contains { $0.frame != frame && $0.frame.contains(probe) }
        }
        let sharedLeft = isShared(CGPoint(x: frame.minX - 1, y: cursor.y))
        let sharedRight = isShared(CGPoint(x: frame.maxX + 1, y: cursor.y))
        let sharedTop = isShared(CGPoint(x: cursor.x, y: frame.minY - 1))
        let sharedBottom = isShared(CGPoint(x: cursor.x, y: frame.maxY + 1))
        func isNear(_ distance: CGFloat, shared: Bool) -> Bool {
            distance < (shared ? sharedEdgeBand : edgeBand)
        }
        let atLeft = isNear(cursor.x - frame.minX, shared: sharedLeft)
        let atRight = isNear(frame.maxX - cursor.x, shared: sharedRight)
        let atTop = isNear(cursor.y - frame.minY, shared: sharedTop)
        let atBottom = isNear(frame.maxY - cursor.y, shared: sharedBottom)
        // 端に沿って見たとき、角に近いか
        let towardTop = cursor.y - frame.minY < cornerSpan
        let towardBottom = frame.maxY - cursor.y < cornerSpan
        let towardLeft = cursor.x - frame.minX < cornerSpan
        let towardRight = frame.maxX - cursor.x < cornerSpan

        let kind: SnapKind
        let shared: Bool
        if atLeft {
            kind = towardTop ? .topLeft : towardBottom ? .bottomLeft : .leftHalf
            shared = sharedLeft
        } else if atRight {
            kind = towardTop ? .topRight : towardBottom ? .bottomRight : .rightHalf
            shared = sharedRight
        } else if atTop {
            kind = towardLeft ? .topLeft : towardRight ? .topRight : .fill
            shared = sharedTop
        } else if atBottom, towardLeft || towardRight {
            // 下端の中央には Dock があるので、角だけを対象にする
            kind = towardLeft ? .bottomLeft : .bottomRight
            shared = sharedBottom
        } else {
            return nil
        }
        return SnapTarget(
            kind: kind,
            frame: self.frame(for: kind, in: screen.visibleFrame, margin: margin),
            isOnSharedEdge: shared
        )
    }

    /// ウィンドウを置ける範囲の中で、その並べ方が占める範囲
    public static func frame(for kind: SnapKind, in visibleFrame: CGRect, margin: CGFloat) -> CGRect {
        let area = visibleFrame.insetBy(dx: margin, dy: margin)
        let halfWidth = ((area.width - margin) / 2).rounded(.down)
        let halfHeight = ((area.height - margin) / 2).rounded(.down)
        let left = area.minX, right = area.maxX - halfWidth
        let top = area.minY, bottom = area.maxY - halfHeight
        switch kind {
        case .fill: return area
        case .leftHalf: return CGRect(x: left, y: top, width: halfWidth, height: area.height)
        case .rightHalf: return CGRect(x: right, y: top, width: halfWidth, height: area.height)
        case .topLeft: return CGRect(x: left, y: top, width: halfWidth, height: halfHeight)
        case .topRight: return CGRect(x: right, y: top, width: halfWidth, height: halfHeight)
        case .bottomLeft: return CGRect(x: left, y: bottom, width: halfWidth, height: halfHeight)
        case .bottomRight: return CGRect(x: right, y: bottom, width: halfWidth, height: halfHeight)
        }
    }

    /// 並べてあるウィンドウをつかみ直したときに、元の大きさへ戻す範囲。
    /// 横は、並べていたときと同じ割合の位置にカーソルが来るようにし、縦は、カーソルがウィンドウの外に出ないようにする。
    public static func restoredFrame(originalSize: CGSize, snapped: CGRect, cursor: CGPoint) -> CGRect {
        let fraction = snapped.width > 0 ? min(max((cursor.x - snapped.minX) / snapped.width, 0), 1) : 0.5
        let x = cursor.x - originalSize.width * fraction
        let offsetFromTop = min(max(cursor.y - snapped.minY, 0), originalSize.height / 2)
        return CGRect(x: x.rounded(), y: (cursor.y - offsetFromTop).rounded(), width: originalSize.width, height: originalSize.height)
    }
}
