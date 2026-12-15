import CoreGraphics
import Foundation

// MARK: - 出力イベントの送信

/// 変換後のキーイベントを作って送る。
public final class EventPoster {
    /// InputHub 自身が送ったイベントの目印。イベントタップで二重に処理しないために使う。
    public static let marker: Int64 = 0x494E_5055_5448_5542 // "INPUTHUB"

    private let source: CGEventSource?

    /// テスト用。設定すると、イベントを実際には送らずここへ渡す。
    public var sink: ((CGEvent) -> Void)?

    public init() {
        source = CGEventSource(stateID: .hidSystemState)
        source?.localEventsSuppressionInterval = 0
    }

    public func postKey(_ keyCode: Int, modifiers: Modifiers, down: Bool, isRepeat: Bool = false) {
        guard (0...0xFFFF).contains(keyCode),
              let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: down)
        else { return }
        event.flags = KeyCodes.eventFlags(keyCode: keyCode, modifiers: modifiers)
        event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
        if isRepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        if let sink {
            sink(event)
        } else {
            event.post(tap: .cghidEventTap)
        }
    }
}

// MARK: - エンジンが外へ渡す値

public struct CapturedInput: Sendable {
    public let input: Input
    public let modifiers: Modifiers
    public let source: EventSource
}

public enum CaptureMode: Sendable {
    /// ルールの入力を記録する（キーとマウスボタンの両方）
    case trigger
    /// 出力のショートカットを記録する（キーのみ）
    case shortcut
}

public struct MonitorEntry: Identifiable, Sendable {
    public enum Outcome: Sendable, Equatable {
        case passed
        case remapped(ruleID: UUID, action: Action)
        case captured
        case engineDisabled
    }

    public let id: UInt64
    public let date: Date
    public let input: Input
    public let modifiers: Modifiers
    public let source: EventSource
    public let appBundleID: String?
    public let outcome: Outcome

    public init(
        id: UInt64,
        date: Date,
        input: Input,
        modifiers: Modifiers,
        source: EventSource,
        appBundleID: String?,
        outcome: Outcome
    ) {
        self.id = id
        self.date = date
        self.input = input
        self.modifiers = modifiers
        self.source = source
        self.appBundleID = appBundleID
        self.outcome = outcome
    }
}

/// 置き換え以外の機能（ウィンドウの移動など）が、入力の様子を知るための通知
public enum InputActivity: Sendable, Equatable {
    /// 修飾キーの状態が変わった。値は、いま押されている修飾キー
    case modifiers(Modifiers)
    /// キーまたはマウスのボタンが押された
    case press
}

// MARK: - エンジン

private let eventTapCallback: CGEventTapCallBack = { _, type, event, refcon in
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let engine = Unmanaged<RemapEngine>.fromOpaque(refcon).takeUnretainedValue()
    if engine.process(type: type, event: event) { return nil }
    return Unmanaged.passUnretained(event)
}

/// キーとマウスボタンのイベントを横取りし、ルールに合えば別のショートカットに置き換える。
public final class RemapEngine {
    public let poster: EventPoster

    /// ルールが発火したとき（イベントタップのスレッドから呼ばれる）
    public var onRuleFired: ((UUID) -> Void)?
    /// 修飾キーの状態が変わったときと、キーやボタンが押されたとき（イベントタップのスレッドから呼ばれる）。
    /// InputHub 自身が送ったイベントでは呼ばれない。start() の前に設定する。
    public var onInputActivity: ((InputActivity) -> Void)?
    public var keyRepeatDelay: TimeInterval = 0.4
    public var keyRepeatInterval: TimeInterval = 0.05

    private let resolver = SourceResolver()

    private struct Shared {
        var enabled = true
        var index = RuleIndex(rules: [])
        var frontApp: String?
        var captureMode: CaptureMode?
        var captureHandler: ((CapturedInput) -> Void)?
        var tapsSuppressed = false
        /// いま押されている修飾キーは、キー以外の操作に使われたので「単押し」にしない
        var tapCancelled = false
        var monitor: ((MonitorEntry) -> Void)?
    }

    private let lock = NSLock()
    private var shared = Shared()
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?

    /// 押下中の入力。離したときに、対応する出力キーも離す。
    private struct Held {
        var keyCode: Int?
        var modifiers: Modifiers
        /// 押しっぱなしのリピートを出力にも反映するか
        var repeats = false
        /// 他の修飾キーを出力に引き継ぐルールのとき、その計算に使う情報
        var passThrough: (required: Modifiers, action: Modifiers)?
    }

    // ここから下はイベントタップのスレッドだけが触る
    private var held: [Input: Held] = [:]
    /// 押されたまま、まだ他のキーと組み合わされていない修飾キー（単押しの候補）
    private var tapCandidate: Int?
    private var repeatTimer: CFRunLoopTimer?
    private var repeatInput: Input?
    private var entryCounter: UInt64 = 0

    public init(poster: EventPoster = EventPoster()) {
        self.poster = poster
    }

    public var isDeviceAttributionAvailable: Bool { resolver.isDeviceAttributionAvailable }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return tap != nil
    }

    // MARK: 起動と停止

    /// イベントタップを作って専用スレッドで回す。アクセシビリティの許可が無いと false。
    @discardableResult
    public func start() -> Bool {
        if isRunning { return true }
        // 左右クリックは置き換えの対象ではなく、「修飾キーの単押し」を取り消すためだけに見る
        let types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged,
            .leftMouseDown, .rightMouseDown,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged,
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        lock.lock()
        tap = port
        lock.unlock()

        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            let current = CFRunLoopGetCurrent()
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
            CFRunLoopAddSource(current, source, .commonModes)
            lock.lock()
            runLoop = current
            lock.unlock()
            CGEvent.tapEnable(tap: port, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "InputHub.EventTap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    public func stop() {
        lock.lock()
        let port = tap
        let loop = runLoop
        tap = nil
        runLoop = nil
        lock.unlock()
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        if let loop {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [self] in
                releaseAllHeld()
                CFRunLoopStop(loop)
            }
            CFRunLoopWakeUp(loop)
        }
        CFMachPortInvalidate(port)
    }

    /// システムがタップを止めていたら再開する（定期的に呼ぶ）
    public func ensureEnabled() {
        lock.lock()
        let port = tap
        lock.unlock()
        if let port, !CGEvent.tapIsEnabled(tap: port) {
            CGEvent.tapEnable(tap: port, enable: true)
        }
    }

    // MARK: 設定の反映

    public func update(rules: [Rule], enabled: Bool) {
        let index = RuleIndex(rules: rules)
        lock.lock()
        shared.index = index
        shared.enabled = enabled
        lock.unlock()
    }

    public func setFrontApp(_ bundleID: String?) {
        lock.lock()
        shared.frontApp = bundleID
        lock.unlock()
    }

    /// 修飾キーの単押しルールを一時的に止める。
    /// 同じ役割のアプリ（⌘英かな など）が動いている間、英数／かなが二重に送られるのを防ぐために使う。
    public func setModifierTapsSuppressed(_ suppressed: Bool) {
        lock.lock()
        shared.tapsSuppressed = suppressed
        lock.unlock()
    }

    /// いま押されている修飾キーを「単押し」として扱わないようにする。
    /// 修飾キーを押したままウィンドウを動かしたときのように、キー以外の操作に使われた場合に呼ぶ。
    /// どのスレッドからでも呼べる。次に修飾キーが押されるまで有効。
    public func cancelPendingModifierTap() {
        lock.lock()
        shared.tapCancelled = true
        lock.unlock()
    }

    /// 次に押されたボタン／キーを 1 回だけ横取りして知らせる。ハンドラはイベントタップのスレッドで呼ばれる。
    public func beginCapture(_ mode: CaptureMode, handler: @escaping (CapturedInput) -> Void) {
        lock.lock()
        shared.captureMode = mode
        shared.captureHandler = handler
        lock.unlock()
    }

    public func cancelCapture() {
        lock.lock()
        shared.captureMode = nil
        shared.captureHandler = nil
        lock.unlock()
    }

    /// 入力の記録を受け取るハンドラ（nil で停止）。イベントタップのスレッドで呼ばれる。
    public func setMonitor(_ handler: ((MonitorEntry) -> Void)?) {
        lock.lock()
        shared.monitor = handler
        lock.unlock()
    }

    // MARK: イベント処理

    /// 1 つのイベントを処理する。true を返したらそのイベントは握りつぶす。
    public func process(type: CGEventType, event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // 止められていた間に「離した」イベントを取りこぼした可能性があるので、押下状態を捨てる
            releaseAllHeld()
            lock.lock()
            let port = tap
            lock.unlock()
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        case .keyDown, .otherMouseDown:
            return handleDown(type: type, event: event)
        case .keyUp, .otherMouseUp:
            return handleUp(type: type, event: event)
        case .flagsChanged:
            handleFlagsChanged(event)
            return false
        case .leftMouseDown, .rightMouseDown:
            tapCandidate = nil
            onInputActivity?(.press)
            return false
        case .otherMouseDragged:
            // 置き換え済みのボタンを押したままのドラッグは、ただのマウス移動として流す
            let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            if held[.mouseButton(button)] != nil { event.type = .mouseMoved }
            return false
        default:
            return false
        }
    }

    private func input(of type: CGEventType, event: CGEvent) -> Input {
        if type == .keyDown || type == .keyUp {
            return .key(Int(event.getIntegerValueField(.keyboardEventKeycode)))
        }
        return .mouseButton(Int(event.getIntegerValueField(.mouseEventButtonNumber)))
    }

    private func handleDown(type: CGEventType, event: CGEvent) -> Bool {
        if event.getIntegerValueField(.eventSourceUserData) == EventPoster.marker { return false }
        // 修飾キーを押したまま別のキーやボタンを押したら、それは「単押し」ではない
        tapCandidate = nil
        onInputActivity?(.press)
        let input = input(of: type, event: event)

        if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            // 置き換え中のキーを押しっぱなしにしたときのリピート。元のキーは捨て、必要なら出力側を繰り返す
            guard let entry = held[input] else { return false }
            if let keyCode = entry.keyCode, entry.repeats {
                var modifiers = entry.modifiers
                if let pass = entry.passThrough {
                    modifiers = pass.action.union(Modifiers(cgFlags: event.flags).passingThrough(required: pass.required))
                }
                poster.postKey(keyCode, modifiers: modifiers, down: true, isRepeat: true)
            }
            return true
        }

        lock.lock()
        let state = shared
        lock.unlock()
        let modifiers = Modifiers(cgFlags: event.flags)

        // 記録モード: 次の入力を 1 回だけ横取りする
        if let mode = state.captureMode, mode == .trigger || input.kind == .key {
            let source = resolver.resolve(event)
            held[input] = Held(keyCode: nil, modifiers: [])
            finishCapture(CapturedInput(input: input, modifiers: modifiers.withoutSides, source: source))
            report(state, input: input, modifiers: modifiers, source: source, outcome: .captured)
            return true
        }

        let needsSource = state.monitor != nil || (state.enabled && state.index.needsSource(for: input))
        let source = needsSource ? resolver.resolve(event) : EventSource.unknown

        if state.enabled,
           let rule = state.index.match(
               input: input,
               modifiers: modifiers,
               sourceKey: source.key,
               appBundleID: state.frontApp
           ) {
            switch rule.action.kind {
            case .shortcut:
                var output = rule.action.modifiers
                var passThrough: (required: Modifiers, action: Modifiers)?
                if rule.passesModifiers {
                    output.formUnion(modifiers.passingThrough(required: rule.modifiers))
                    passThrough = (rule.modifiers, rule.action.modifiers)
                }
                poster.postKey(rule.action.keyCode, modifiers: output, down: true)
                held[input] = Held(keyCode: rule.action.keyCode, modifiers: output, repeats: rule.repeats, passThrough: passThrough)
                // キーは OS のリピートに合わせて出す。マウスのボタンにはリピートが無いので自前のタイマーで出す
                if rule.repeats, input.kind == .mouseButton {
                    startRepeat(input: input, keyCode: rule.action.keyCode, modifiers: output)
                }
            case .block:
                held[input] = Held(keyCode: nil, modifiers: [])
            }
            onRuleFired?(rule.id)
            report(state, input: input, modifiers: modifiers, source: source,
                   outcome: .remapped(ruleID: rule.id, action: rule.action))
            return true
        }

        held[input] = nil
        report(state, input: input, modifiers: modifiers, source: source,
               outcome: state.enabled ? .passed : .engineDisabled)
        return false
    }

    /// 修飾キーの押し離し。イベント自体は必ずそのまま通し、「単独で押して離した」ときだけルールを見る。
    private func handleFlagsChanged(_ event: CGEvent) {
        if event.getIntegerValueField(.eventSourceUserData) == EventPoster.marker { return }
        onInputActivity?(.modifiers(Modifiers(cgFlags: event.flags)))
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        guard let isDown = KeyCodes.modifierIsDown(keyCode: keyCode, flags: event.flags) else { return }
        if isDown {
            tapCandidate = keyCode
            lock.lock()
            shared.tapCancelled = false
            lock.unlock()
            return
        }
        let isTap = tapCandidate == keyCode
        tapCandidate = nil
        guard isTap else { return }

        let input = Input.modifierTap(keyCode)
        lock.lock()
        let state = shared
        lock.unlock()
        // 押している間にウィンドウの移動などに使われた場合は、単押しにしない
        if state.tapCancelled { return }
        let modifiers = Modifiers(cgFlags: event.flags)

        if state.captureMode == .trigger {
            let source = resolver.resolve(event)
            finishCapture(CapturedInput(input: input, modifiers: [], source: source))
            report(state, input: input, modifiers: [], source: source, outcome: .captured)
            return
        }

        if state.tapsSuppressed { return }
        guard !state.index.candidates(for: input).isEmpty || state.monitor != nil else { return }
        let needsSource = state.monitor != nil || (state.enabled && state.index.needsSource(for: input))
        let source = needsSource ? resolver.resolve(event) : EventSource.unknown

        if state.enabled,
           let rule = state.index.match(
               input: input,
               modifiers: modifiers,
               sourceKey: source.key,
               appBundleID: state.frontApp
           ) {
            if rule.action.kind == .shortcut {
                poster.postKey(rule.action.keyCode, modifiers: rule.action.modifiers, down: true)
                poster.postKey(rule.action.keyCode, modifiers: rule.action.modifiers, down: false)
            }
            onRuleFired?(rule.id)
            report(state, input: input, modifiers: modifiers, source: source,
                   outcome: .remapped(ruleID: rule.id, action: rule.action))
        } else {
            report(state, input: input, modifiers: modifiers, source: source,
                   outcome: state.enabled ? .passed : .engineDisabled)
        }
    }

    private func finishCapture(_ captured: CapturedInput) {
        lock.lock()
        let handler = shared.captureHandler
        shared.captureMode = nil
        shared.captureHandler = nil
        lock.unlock()
        handler?(captured)
    }

    private func handleUp(type: CGEventType, event: CGEvent) -> Bool {
        if event.getIntegerValueField(.eventSourceUserData) == EventPoster.marker { return false }
        let input = input(of: type, event: event)
        guard let entry = held.removeValue(forKey: input) else { return false }
        if repeatInput == input { stopRepeat() }
        if let keyCode = entry.keyCode {
            poster.postKey(keyCode, modifiers: entry.modifiers, down: false)
        }
        return true
    }

    private func report(_ state: Shared, input: Input, modifiers: Modifiers, source: EventSource, outcome: MonitorEntry.Outcome) {
        guard let monitor = state.monitor else { return }
        entryCounter += 1
        monitor(MonitorEntry(
            id: entryCounter,
            date: Date(),
            input: input,
            modifiers: modifiers.withoutSides,
            source: source,
            appBundleID: state.frontApp,
            outcome: outcome
        ))
    }

    private func releaseAllHeld() {
        stopRepeat()
        for entry in held.values {
            if let keyCode = entry.keyCode {
                poster.postKey(keyCode, modifiers: entry.modifiers, down: false)
            }
        }
        held.removeAll()
    }

    // MARK: キーリピート

    private func startRepeat(input: Input, keyCode: Int, modifiers: Modifiers) {
        stopRepeat()
        let poster = self.poster
        let interval = max(0.015, keyRepeatInterval)
        // 「離した」イベントを取りこぼしても暴走しないよう、最長 20 秒で打ち切る
        var remaining = Int(20 / interval)
        let timer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault,
            CFAbsoluteTimeGetCurrent() + max(0.15, keyRepeatDelay),
            interval,
            0,
            0
        ) { timer in
            remaining -= 1
            if remaining <= 0 {
                CFRunLoopTimerInvalidate(timer)
                return
            }
            poster.postKey(keyCode, modifiers: modifiers, down: true, isRepeat: true)
        }
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
        repeatTimer = timer
        repeatInput = input
    }

    private func stopRepeat() {
        if let timer = repeatTimer { CFRunLoopTimerInvalidate(timer) }
        repeatTimer = nil
        repeatInput = nil
    }
}
