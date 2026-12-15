import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// 修飾キーを押したままマウスを動かすと、カーソルの下のウィンドウが付いてくる機能。
//
//   WindowMoveLogic   いつ動かし始め、いつやめるかの判断（時計もカーソルも外から渡す。テストしやすくするため）
//   WindowMover       判断を実際の時計・カーソル・タイマーにつなぐ
//   AXWindowLocator   カーソルの下のウィンドウを探して動かす。ほかのアプリのウィンドウはアクセシビリティ API で、
//                     自分のプロセスのウィンドウはメインスレッドの AppKit で動かす（理由は OwnWindow を参照）

// MARK: - 動かす対象

/// 動かせるウィンドウ 1 つ。アクセシビリティ API を使う本物と、テスト用の偽物がある。
public protocol MovableWindow: AnyObject {
    /// つかみ直したときにも同じウィンドウだと見分けるための値
    var identity: AnyHashable { get }
    /// 画面上の範囲（画面全体の左上が原点）。読めなければ nil。
    func frame() -> CGRect?
    /// 位置を変える。変えられなければ false。
    func move(to origin: CGPoint) -> Bool
    /// 位置と大きさを変える。変えられなければ false。
    func setFrame(_ frame: CGRect) -> Bool
    /// 大きさを変えられるか
    var isResizable: Bool { get }
    /// 手前に出す。このウィンドウを持つアプリを前面にして、このウィンドウを一番上にする。
    func bringToFront()
}

/// 画面上の点から、その下にあるウィンドウを探す。
public protocol WindowLocator {
    func window(at point: CGPoint) -> MovableWindow?
}

// MARK: - 判断

public struct WindowMoveLogic {
    /// 修飾キーを押してから、ウィンドウを動かし始めるまでの時間。
    /// 英数／かなの切り替えのような短い単押しで、ウィンドウが動いてしまわないようにする。
    public static let holdDelay: TimeInterval = 0.15
    /// 動かし始めるのに必要なカーソルの移動量（ポイント）。手の小さな揺れでは動かさない。
    public static let startDistance: CGFloat = 3
    /// 続けてこの回数だけ動かせなかったら、ウィンドウが無くなったとみなしてやめる
    private static let failureLimit = 3
    /// 端に並べたウィンドウを覚えておく数の上限
    private static let snappedLimit = 64

    /// ある時点の様子
    public struct Sample {
        public var time: TimeInterval
        public var cursor: CGPoint
        /// その時点で実際に押されている修飾キー（調べられなければ nil）。
        /// 修飾キーを離したイベントを取りこぼしても、ウィンドウがカーソルに付いたままにならないようにする保険。
        public var heldModifiers: Modifiers?
        public var mouseButtonDown: Bool

        public init(time: TimeInterval, cursor: CGPoint, heldModifiers: Modifiers? = nil, mouseButtonDown: Bool = false) {
            self.time = time
            self.cursor = cursor
            self.heldModifiers = heldModifiers
            self.mouseButtonDown = mouseButtonDown
        }
    }

    /// つかんでいるウィンドウ 1 枚分の状態
    private struct Session {
        let window: MovableWindow
        /// つかんだ時点のウィンドウの位置と、そのときのカーソルの位置
        let windowStart: CGPoint
        let cursorStart: CGPoint
        /// つかんだ時点の大きさ。端に並べたあとでつかみ直したときに、この大きさへ戻す
        let size: CGSize
        /// 端に寄せて並べることができるか（機能がオンで、大きさを変えられるウィンドウ）
        let canSnap: Bool
        /// カーソルが最後に「ほかの画面と接している端」から離れていたときの位置。
        /// 接している端へ寄せて隣の画面へ少し入り込んだときに、寄せてきた側の画面に並べるために使う
        var interior: CGPoint?
        var last: CGPoint
        var failures = 0
        /// カーソルがいまいる端の候補と、そこに入った時刻
        var zone: SnapTarget?
        var zoneSince: TimeInterval = 0
        /// 候補が有効になっていて、修飾キーを離すとその位置に並ぶ状態か（プレビューを出している状態）
        var isSnapArmed = false
    }

    private enum State {
        case idle
        /// 修飾キーが一致した。動かし始める条件（押している時間とカーソルの移動量）がそろうのを待っている
        case armed(since: TimeInterval, anchor: CGPoint)
        case moving(Session)
        /// 修飾キーは押されたままだが、この回はもう動かさない（キーやクリックが入った、動かせるウィンドウが無かった）
        case spent
    }

    public private(set) var settings = WindowMoveSettings()
    private var state = State.idle
    /// 画面の構成と、並べたウィンドウのまわりに空ける余白
    private var screens: [SnapScreen] = []
    private var margin: CGFloat = 0
    /// 端に並べたウィンドウの、並べた範囲と元の大きさ
    private var snapped: [AnyHashable: (frame: CGRect, originalSize: CGSize)] = [:]

    /// つかんだ・つかめなかった・終わった、といった出来事を知らせる（動作の記録用。1 回の操作につき数行）
    public var onEvent: ((String) -> Void)?
    /// 並べる位置のプレビューを出す（nil なら消す）
    public var onSnapPreview: ((SnapTarget?) -> Void)?

    public init() {}

    /// 修飾キーが一致していて、カーソルを見張る必要があるか
    public var isEngaged: Bool {
        switch state {
        case .armed, .moving: return true
        case .idle, .spent: return false
        }
    }

    public var isMoving: Bool {
        if case .moving = state { return true }
        return false
    }

    public mutating func update(settings: WindowMoveSettings) {
        guard settings != self.settings else { return }
        self.settings = settings
        reset()
    }

    public mutating func update(screens: [SnapScreen], margin: CGFloat) {
        self.screens = screens
        self.margin = margin
    }

    public mutating func reset() {
        if case .moving(let session) = state, session.isSnapArmed { onSnapPreview?(nil) }
        state = .idle
    }

    /// 修飾キーの状態が変わった。held は、いま押されている修飾キー。
    public mutating func modifiersChanged(_ held: Modifiers, time: TimeInterval, cursor: CGPoint) {
        let matches = settings.isActive && held.matchesExactly(settings.modifiers)
        switch state {
        case .idle:
            if matches { state = .armed(since: time, anchor: cursor) }
        case .armed, .spent:
            if !matches { state = .idle }
        case .moving(let session):
            if !matches {
                finish(session, snaps: true, reason: "修飾キーが離されたので、移動を終了")
                state = .idle
            }
        }
    }

    /// キーかマウスのボタンが押された。修飾キーがショートカットに使われたので、この回は動かさない。
    public mutating func inputPressed() {
        switch state {
        case .idle:
            return
        case .moving(let session):
            finish(session, snaps: false, reason: "キーかクリックが入ったので、この回の移動を終了")
        case .armed, .spent:
            break
        }
        state = .spent
    }

    /// カーソルの位置を見て、必要ならウィンドウを動かす。この呼び出しで動かし始めたら true。
    public mutating func poll(_ sample: Sample, locator: WindowLocator) -> Bool {
        guard isEngaged else { return false }
        if let held = sample.heldModifiers, held.withoutSides != settings.modifiers.collapsed {
            // 修飾キーを離したイベントを取りこぼしていた。離したものとして扱う
            let reason = "実際に押されている修飾キー（\(held.withoutSides.symbols.joined())）が指定と違うので終了"
            if case .moving(let session) = state {
                finish(session, snaps: true, reason: reason)
            } else {
                onEvent?(reason)
            }
            state = .idle
            return false
        }

        switch state {
        case .armed(let since, let anchor):
            // ファイルなどをドラッグしている最中に修飾キーを押した場合は、ウィンドウを動かさない
            if sample.mouseButtonDown {
                onEvent?("マウスのボタンが押されているので、この回は動かさない")
                state = .spent
                return false
            }
            // 押してすぐの間は待つ。基準点を更新しておき、動かし始めた瞬間にウィンドウが飛ばないようにする
            guard sample.time - since >= Self.holdDelay else {
                state = .armed(since: since, anchor: sample.cursor)
                return false
            }
            guard hypot(sample.cursor.x - anchor.x, sample.cursor.y - anchor.y) >= Self.startDistance else {
                return false
            }
            guard let window = locator.window(at: sample.cursor), var frame = window.frame() else {
                onEvent?("カーソルの下に動かせるウィンドウが無いので、この回は動かさない")
                state = .spent
                return false
            }
            onEvent?("ウィンドウをつかんだ（位置 \(Int(frame.minX)), \(Int(frame.minY))・手前に出す: \(settings.raisesWindow ? "する" : "しない")）")
            if settings.raisesWindow { window.bringToFront() }
            // 端に並べてあったウィンドウなら、元の大きさに戻してから動かす
            if let entry = snapped.removeValue(forKey: window.identity), Self.isClose(frame, entry.frame) {
                let restored = SnapGeometry.restoredFrame(originalSize: entry.originalSize, snapped: frame, cursor: sample.cursor)
                if window.setFrame(restored) {
                    frame = restored
                    onEvent?("並べる前の大きさ（\(Int(restored.width))×\(Int(restored.height))）に戻した")
                }
            }
            state = .moving(Session(
                window: window,
                windowStart: frame.origin,
                cursorStart: sample.cursor,
                size: frame.size,
                canSnap: settings.snapsToEdges && window.isResizable,
                interior: SnapGeometry.isNearSharedEdge(sample.cursor, screens: screens) ? nil : sample.cursor,
                last: frame.origin
            ))
            return true

        case .moving(var session):
            let target = CGPoint(
                x: (session.windowStart.x + sample.cursor.x - session.cursorStart.x).rounded(),
                y: (session.windowStart.y + sample.cursor.y - session.cursorStart.y).rounded()
            )
            if target != session.last {
                if session.window.move(to: target) {
                    session.last = target
                    session.failures = 0
                } else {
                    session.failures += 1
                    if session.failures >= Self.failureLimit {
                        finish(session, snaps: false, reason: "ウィンドウを動かせなくなったので終了")
                        state = .spent
                        return false
                    }
                }
            }
            updateZone(&session, sample)
            state = .moving(session)
            return false

        case .idle, .spent:
            return false
        }
    }

    /// カーソルが画面の端にあるかを見て、並べる候補とプレビューを更新する
    private func updateZone(_ session: inout Session, _ sample: Sample) {
        guard session.canSnap else { return }
        if !SnapGeometry.isNearSharedEdge(sample.cursor, screens: screens) { session.interior = sample.cursor }
        let zone = SnapGeometry.target(at: sample.cursor, cameFrom: session.interior, screens: screens, margin: margin)
        if zone != session.zone {
            if session.isSnapArmed { onSnapPreview?(nil) }
            session.zone = zone
            session.zoneSince = sample.time
            session.isSnapArmed = false
        }
        guard let zone, !session.isSnapArmed else { return }
        // ほかの画面と接している端では、カーソルが少し留まってから候補にする
        if !zone.isOnSharedEdge || sample.time - session.zoneSince >= SnapGeometry.sharedEdgeDwell {
            session.isSnapArmed = true
            onSnapPreview?(zone)
        }
    }

    /// 移動を終える。snaps が true（修飾キーを離して終えた）で、端の候補が有効なら、その位置に並べる
    private mutating func finish(_ session: Session, snaps: Bool, reason: String) {
        onEvent?(reason)
        guard session.isSnapArmed, let zone = session.zone else { return }
        onSnapPreview?(nil)
        guard snaps else { return }
        if session.window.setFrame(zone.frame) {
            if snapped.count >= Self.snappedLimit { snapped.removeAll() }
            snapped[session.window.identity] = (zone.frame, session.size)
            onEvent?("「\(zone.kind.displayName)」に並べた（\(Int(zone.frame.minX)), \(Int(zone.frame.minY))・\(Int(zone.frame.width))×\(Int(zone.frame.height))）")
        } else {
            onEvent?("「\(zone.kind.displayName)」に並べられなかった")
        }
    }

    private static func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 3 && abs(a.minY - b.minY) <= 3
            && abs(a.width - b.width) <= 3 && abs(a.height - b.height) <= 3
    }
}

// MARK: - 実際の時計・カーソルとつなぐ

/// 修飾キーの押し離しを受け取り、押されている間だけカーソルを見張ってウィンドウを動かす。
/// どのメソッドも、どのスレッドから呼んでもよい。
public final class WindowMover {
    /// ウィンドウを動かし始めたとき（内部のキューから呼ばれる）。使い始める前に設定する。
    /// 並べる位置のプレビュー（snapPreview）と記録（log）も、内部のキューから呼ばれる。
    public var onMoveStarted: (() -> Void)?

    /// カーソルを見る間隔。修飾キーが一致している間だけ動く
    public static let pollInterval: DispatchTimeInterval = .milliseconds(8)

    private let queue = DispatchQueue(label: "InputHub.WindowMover", qos: .userInteractive)
    private let locator: WindowLocator
    private let cursor: () -> CGPoint
    private let clock: () -> TimeInterval
    private let heldModifiers: () -> Modifiers?
    private let mouseButtonDown: () -> Bool

    // ここから下は queue の上でだけ触る
    private var logic = WindowMoveLogic()
    private var timer: DispatchSourceTimer?

    // イベントタップのスレッドが、キーを押すたびにキューを起こさなくて済むようにするための写し
    private let flagLock = NSLock()
    private var isActive = false
    private var isEngaged = false

    public init(
        locator: WindowLocator = AXWindowLocator(),
        cursor: @escaping () -> CGPoint = WindowMover.systemCursor,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        heldModifiers: @escaping () -> Modifiers? = WindowMover.systemModifiers,
        mouseButtonDown: @escaping () -> Bool = WindowMover.systemMouseButtonDown,
        log: ((String) -> Void)? = nil,
        snapPreview: ((SnapTarget?) -> Void)? = nil
    ) {
        self.locator = locator
        self.cursor = cursor
        self.clock = clock
        self.heldModifiers = heldModifiers
        self.mouseButtonDown = mouseButtonDown
        logic.onEvent = log
        logic.onSnapPreview = snapPreview
    }

    deinit {
        timer?.cancel()
    }

    public func update(settings: WindowMoveSettings) {
        flagLock.lock()
        isActive = settings.isActive
        flagLock.unlock()
        queue.async { [self] in
            logic.update(settings: settings)
            syncTimer()
        }
    }

    /// 画面の構成と、並べたウィンドウのまわりに空ける余白を伝える（端に寄せて並べるために使う）
    public func update(screens: [SnapScreen], margin: CGFloat) {
        queue.async { [self] in
            logic.update(screens: screens, margin: margin)
        }
    }

    /// 修飾キーの状態が変わった。held は、いま押されている修飾キー。
    public func modifiersChanged(_ held: Modifiers) {
        flagLock.lock()
        let active = isActive
        flagLock.unlock()
        guard active else { return }
        queue.async { [self] in
            logic.modifiersChanged(held, time: clock(), cursor: cursor())
            syncTimer()
        }
    }

    /// キーかマウスのボタンが押された。
    public func inputPressed() {
        flagLock.lock()
        let engaged = isEngaged
        flagLock.unlock()
        guard engaged else { return }
        queue.async { [self] in
            logic.inputPressed()
            syncTimer()
        }
    }

    /// 進行中の移動をやめる（入力の監視が止まったときなど）。
    public func reset() {
        queue.async { [self] in
            logic.reset()
            syncTimer()
        }
    }

    /// いまウィンドウを動かしている最中か
    public var isMoving: Bool { queue.sync { logic.isMoving } }

    /// ここまでに渡した通知の処理が終わるまで待つ（テスト用）
    public func flush() { queue.sync {} }

    private func syncTimer() {
        let engaged = logic.isEngaged
        flagLock.lock()
        isEngaged = engaged
        flagLock.unlock()

        if engaged, timer == nil {
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now() + Self.pollInterval, repeating: Self.pollInterval, leeway: .milliseconds(1))
            source.setEventHandler { [weak self] in self?.tick() }
            source.resume()
            timer = source
        } else if !engaged, let source = timer {
            source.cancel()
            timer = nil
        }
    }

    private func tick() {
        let sample = WindowMoveLogic.Sample(
            time: clock(),
            cursor: cursor(),
            heldModifiers: heldModifiers(),
            mouseButtonDown: mouseButtonDown()
        )
        if logic.poll(sample, locator: locator) { onMoveStarted?() }
        syncTimer()
    }

    // MARK: システムから読む値

    public static func systemCursor() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    public static func systemModifiers() -> Modifiers? {
        Modifiers(cgFlags: CGEventSource.flagsState(.combinedSessionState))
    }

    public static func systemMouseButtonDown() -> Bool {
        [CGMouseButton.left, .right, .center].contains {
            CGEventSource.buttonState(.combinedSessionState, button: $0)
        }
    }
}

// MARK: - アクセシビリティ API

/// 画面上の点の下にあるウィンドウを探す。ほかのアプリのウィンドウにはアクセシビリティ API を使うので、その許可が必要。
public final class AXWindowLocator: WindowLocator {
    private let systemWide = AXUIElementCreateSystemWide()
    private let ownPID = getpid()
    private let log: ((String) -> Void)?

    /// log には、カーソルの下のウィンドウをどう判断したかが渡される（動作の記録用）
    public init(log: ((String) -> Void)? = nil) {
        self.log = log
        // 応答しないアプリに引きずられないよう、問い合わせの待ち時間を短くする（既定は 6 秒）。
        // システム全体の要素に設定すると、このプロセスからの問い合わせすべてに効く。
        AXUIElementSetMessagingTimeout(systemWide, 0.25)
    }

    public func window(at point: CGPoint) -> MovableWindow? {
        // 自分のプロセスのウィンドウには、アクセシビリティ API を一切使わない（OwnWindow を参照）
        let target = Self.clickTarget(at: point)
        if let log {
            let description = target.map { "番号 \($0.number)・pid \($0.ownerPID)・層 \($0.layer)" } ?? "なし"
            log("カーソルの位置（\(Int(point.x)), \(Int(point.y))）でクリックを受け取るウィンドウ: \(description)")
        }
        // ふつうのウィンドウの層（「常に手前」のウィンドウを含む）だけを対象にする。メニューバーとそのアイコン、
        // Dock、メニュー、デスクトップは、どのアプリのものでもつかまない。これらの上では、その奥にある要素を
        // アクセシビリティ API でたどると、メニューバーのアイコンのウィンドウなどを動かせてしまうことがある
        if let target, !Self.isOrdinaryWindowLayer(target.layer) {
            log?("ふつうのウィンドウの層ではない（層 \(target.layer)）ので、何もしない")
            return nil
        }
        if let target, target.ownerPID == ownPID {
            return OwnWindow(number: target.number, frame: target.bounds)
        }
        // ウィンドウサーバーから答えが得られなかったときは、自分のウィンドウの上では何もしない。
        // この先のアクセシビリティ API の問い合わせが、自分のプロセスに向かうのを避けるため
        if target == nil, isInsideOwnWindow(point) { return nil }

        var hit: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit)
        let window: AXUIElement?
        if result == .success, let hit {
            // 念のため: 上の判定をすり抜けて自分のプロセスの要素が返ってきても、それ以上は触らない
            if AX.pid(hit) == ownPID {
                log?("アクセシビリティ API が自分のプロセスの要素を返したので、何もしない")
                return nil
            }
            // メニューバーや Dock、デスクトップのようにウィンドウでない場所なら nil になる
            window = AXWindow.containingWindow(of: hit)
            if window == nil { log?("その位置の要素（pid \(AX.pid(hit) ?? -1)）は、ウィンドウの中に無い") }
        } else {
            // アクセシビリティに対応していないアプリなど。ウィンドウの一覧から、位置と大きさで探す
            log?("アクセシビリティ API でその位置の要素を取得できない（エラー \(result.rawValue)）ので、ウィンドウの一覧から探す")
            window = windowFromWindowList(at: point)
        }
        guard let window else { return nil }
        guard AXWindow.isMovable(window) else {
            log?("そのウィンドウ（pid \(AX.pid(window) ?? -1)）は動かせない（位置を変えられない、またはフルスクリーン）")
            return nil
        }
        return AXWindow(window)
    }

    private static let dockLevel = Int(CGWindowLevelForKey(.dockWindow))

    /// ふつうのウィンドウの層か（「常に手前」のウィンドウやパネルを含み、デスクトップ・Dock・メニューバー・メニューは含まない）
    public static func isOrdinaryWindowLayer(_ layer: Int) -> Bool {
        (0..<dockLevel).contains(layer)
    }

    /// その点が、画面に出ている自分のウィンドウのどれかの中にあるか
    private func isInsideOwnWindow(_ point: CGPoint) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        return list.contains { info in
            guard (info[kCGWindowOwnerPID as String] as? Int32) == ownPID,
                  let boundsValue = info[kCGWindowBounds as String],
                  let bounds = CGRect(dictionaryRepresentation: boundsValue as! CFDictionary) else { return false }
            return bounds.contains(point)
        }
    }

    /// その位置でクリックを受け取るウィンドウ（どのアプリのものでも）を、ウィンドウサーバーに尋ねる。
    public static func clickTarget(at point: CGPoint) -> (number: Int, ownerPID: pid_t, layer: Int, bounds: CGRect)? {
        // NSWindow は、メニューバーのある画面の左下を原点にした座標を使う
        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
        let number = NSWindow.windowNumber(
            at: NSPoint(x: point.x, y: mainHeight - point.y),
            belowWindowWithWindowNumber: 0
        )
        guard number > 0,
              let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(number)) as? [[String: Any]],
              let info = list.first,
              let pid = info[kCGWindowOwnerPID as String] as? Int32,
              let layer = info[kCGWindowLayer as String] as? Int,
              let boundsValue = info[kCGWindowBounds as String],
              let bounds = CGRect(dictionaryRepresentation: boundsValue as! CFDictionary)
        else { return nil }
        return (number, pid, layer, bounds)
    }

    private func windowFromWindowList(at point: CGPoint) -> AXUIElement? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list {
            // 一覧は手前から順。ふつうのウィンドウ（レイヤー 0）で、その点を含む最初のものだけを見る
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  ((info[kCGWindowAlpha as String] as? Double) ?? 1) > 0.01,
                  let boundsValue = info[kCGWindowBounds as String],
                  let bounds = CGRect(dictionaryRepresentation: boundsValue as! CFDictionary),
                  bounds.contains(point),
                  let pid = info[kCGWindowOwnerPID as String] as? Int32
            else { continue }
            // 自分のプロセスにはアクセシビリティ API を使わない
            if pid == ownPID { return nil }
            // 照合できなければあきらめる。その下に隠れているウィンドウを動かすことはしない
            let application = AXUIElementCreateApplication(pid)
            guard let windows = AX.copy(application, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
            return windows.first { candidate in
                guard let origin = AX.point(candidate, kAXPositionAttribute),
                      let size = AX.size(candidate, kAXSizeAttribute) else { return false }
                return abs(origin.x - bounds.minX) <= 2 && abs(origin.y - bounds.minY) <= 2
                    && abs(size.width - bounds.width) <= 2 && abs(size.height - bounds.height) <= 2
            }
        }
        return nil
    }
}

/// 自分のプロセスのウィンドウ（InputHub なら設定のウィンドウ）。
///
/// アクセシビリティ API を自分のプロセスの要素に向けて呼ぶと、その処理はプロセス間の通信を通らず、
/// 呼び出したスレッドの上で AppKit の処理として直接実行される。見張り用のスレッドからウィンドウの位置を
/// 書き換えると、メインスレッドがそのウィンドウの上のマウス移動を処理している最中に互いを待ち合って、
/// アプリ全体が固まる（実際に起きた不具合）。そのため自分のウィンドウは、メインスレッドに処理を渡して
/// AppKit で動かす。位置はウィンドウサーバーの情報から読むので、ここでもアクセシビリティ API は使わない。
final class OwnWindow: MovableWindow {
    private let number: Int
    /// つかんだ時点の範囲（ウィンドウサーバーから読んだもの）
    private let startFrame: CGRect

    private let lock = NSLock()
    private var pendingOrigin: CGPoint?
    private var pendingFrame: CGRect?
    private var isScheduled = false

    /// 実際に動かすウィンドウと、つかんだウィンドウとの位置の差。メインスレッドだけが触る
    private var base: (window: NSWindow, offset: CGSize)?

    init(number: Int, frame: CGRect) {
        self.number = number
        startFrame = frame
    }

    var identity: AnyHashable { "own-window-\(number)" }

    /// 実際に変えられるかは、メインスレッドで適用するときに確かめる
    var isResizable: Bool { true }

    func frame() -> CGRect? { startFrame }

    func move(to origin: CGPoint) -> Bool {
        schedule { $0.pendingOrigin = origin }
        return true
    }

    func setFrame(_ frame: CGRect) -> Bool {
        schedule {
            $0.pendingFrame = frame
            $0.pendingOrigin = nil
        }
        return true
    }

    func bringToFront() {
        DispatchQueue.main.async { [self] in
            guard let window = resolveBase()?.window, window.isVisible else { return }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            // アプリを前面にできなかった場合でも、ウィンドウだけは手前に出す
            window.orderFrontRegardless()
        }
    }

    /// メインスレッドを待たずに頼む。追いつかないときは、最新の位置だけを反映する
    private func schedule(_ change: (OwnWindow) -> Void) {
        lock.lock()
        change(self)
        let needsSchedule = !isScheduled
        isScheduled = true
        lock.unlock()
        if needsSchedule {
            DispatchQueue.main.async { [self] in applyPending() }
        }
    }

    /// 画面全体の左上が原点の座標と、AppKit の座標（メニューバーのある画面の左下が原点）を行き来するための高さ
    private var mainDisplayHeight: CGFloat { CGDisplayBounds(CGMainDisplayID()).height }

    /// 実際に動かすウィンドウを決める。メインスレッドで呼ぶ
    private func resolveBase() -> (window: NSWindow, offset: CGSize)? {
        if base == nil {
            guard var window = NSApp?.window(withWindowNumber: number) else { return nil }
            // シートは単独では動かさず、付いている先のウィンドウごと動かす
            while let parent = window.sheetParent { window = parent }
            let topLeft = CGPoint(x: window.frame.minX, y: mainDisplayHeight - window.frame.maxY)
            base = (window, CGSize(width: topLeft.x - startFrame.minX, height: topLeft.y - startFrame.minY))
        }
        return base
    }

    /// メインスレッドで呼ばれる
    private func applyPending() {
        lock.lock()
        let frame = pendingFrame
        let origin = pendingOrigin
        pendingFrame = nil
        pendingOrigin = nil
        isScheduled = false
        lock.unlock()
        guard let base = resolveBase(), base.window.isVisible, !base.window.styleMask.contains(.fullScreen) else { return }
        let height = mainDisplayHeight
        if let frame {
            if base.window.styleMask.contains(.resizable) {
                base.window.setFrame(
                    NSRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height),
                    display: true
                )
            } else if base.window.isMovable {
                base.window.setFrameTopLeftPoint(NSPoint(x: frame.minX, y: height - frame.minY))
            }
        }
        if let origin, base.window.isMovable {
            base.window.setFrameTopLeftPoint(NSPoint(
                x: origin.x + base.offset.width,
                y: height - (origin.y + base.offset.height)
            ))
        }
    }
}

/// ほかのアプリのウィンドウ。アクセシビリティ API で動かす。
final class AXWindow: MovableWindow {
    private let element: AXUIElement

    init(_ element: AXUIElement) {
        self.element = element
    }

    var identity: AnyHashable { AXElementIdentity(element: element) }

    var isResizable: Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &settable) == .success
            && settable.boolValue
    }

    func frame() -> CGRect? {
        guard let origin = AX.point(element, kAXPositionAttribute),
              let size = AX.size(element, kAXSizeAttribute) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    func move(to origin: CGPoint) -> Bool {
        var point = origin
        guard let value = AXValueCreate(.cgPoint, &point) else { return false }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value) == .success
    }

    func setFrame(_ frame: CGRect) -> Bool {
        // アプリによっては、いまの位置で画面に収まる大きさまでしか広がらない。
        // 大きさ → 位置 → 大きさ の順に設定すると、広げる場合も縮める場合も目的の範囲になる
        let resizedFirst = setSize(frame.size)
        let moved = move(to: frame.origin)
        let resizedAgain = setSize(frame.size)
        return moved && (resizedFirst || resizedAgain)
    }

    private func setSize(_ size: CGSize) -> Bool {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value) == .success
    }

    func bringToFront() {
        // そのアプリの中で一番上の、メインのウィンドウにする
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        // そのうえで、アプリ自身に前面へ出てもらう。前面にいない InputHub からだと、ウィンドウを上げるだけでは
        // ほかのアプリのウィンドウより手前に来ず、NSRunningApplication.activate も macOS に無視される（実機で確認）。
        // アプリが前面に出るので、同じアプリのほかのウィンドウも一緒に手前に来る
        guard let pid = AX.pid(element) else { return }
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    /// ボタンや文字などの要素から、それを含むウィンドウをたどる。
    static func containingWindow(of element: AXUIElement) -> AXUIElement? {
        var current = element
        for _ in 0..<40 {
            let role = AX.copy(current, kAXRoleAttribute) as? String
            if role == kAXWindowRole { return current }
            // シートや引き出しは単独では動かせないので、付いている先のウィンドウごと動かす
            if role != kAXSheetRole, role != kAXDrawerRole,
               let window = AX.element(current, kAXWindowAttribute), !CFEqual(window, current) {
                current = window
                continue
            }
            guard let parent = AX.element(current, kAXParentAttribute) else { return nil }
            current = parent
        }
        return nil
    }

    static func isMovable(_ window: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &settable) == .success,
              settable.boolValue else { return false }
        // フルスクリーンのウィンドウは動かさない
        if (AX.copy(window, "AXFullScreen") as? Bool) == true { return false }
        return true
    }
}

/// アクセシビリティ API の要素を、同じウィンドウかどうかで比べられるようにしたもの
private struct AXElementIdentity: Hashable {
    let element: AXUIElement

    static func == (lhs: AXElementIdentity, rhs: AXElementIdentity) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(element))
    }
}

/// アクセシビリティ API の値を Swift の型で読むための小さな道具
private enum AX {
    /// 要素が属するプロセス（通信はしない）
    static func pid(_ element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    static func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = copy(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func point(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        guard let value = copy(element, attribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
    }

    static func size(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        guard let value = copy(element, attribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
    }
}
