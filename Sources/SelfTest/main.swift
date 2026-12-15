// InputHub の自己テスト兼診断ツール。
//
//   inputhub-selftest                     ロジックのテスト（権限不要・実際の入力は送らない）
//   inputhub-selftest --probe             この Mac でデバイス判定 API と権限が使えるか表示
//   inputhub-selftest --devices           接続中のキーボード／マウスを表示
//   inputhub-selftest --probe-pointer 8   8 秒間、マウス移動イベントの送信元デバイスを表示（権限がある場合のみ）
//   inputhub-selftest --tap-test          本物のイベントタップ経由でエンジンを確認（F20 を 1 回送る）
//   inputhub-selftest --observe-remap     起動中の InputHub 本体が F20 → F19 を置き換えるか外から確認
//   inputhub-selftest --watch 30          30 秒間、マウスの追加ボタンと G604 が出すキーを観測して表示
//   inputhub-selftest --event-taps        入力イベントを受け取っているアプリの一覧（InputHub の監視が動いているか）
//   inputhub-selftest --window-move-test  テスト用のウィンドウを 1 つ出し、アクセシビリティ API で見つけて動かせるか確認
//   inputhub-selftest --window-move-own-window-test
//                                         自分のウィンドウを動かしても固まらないか確認（カーソルが数秒動く）
//   inputhub-selftest --window-move-e2e [left-option | raise [control] | own-window]
//                                         起動中の InputHub 本体が、修飾キーとマウスの移動でウィンドウを動かすか外から確認。
//                                         合成した修飾キーとカーソルの移動を使うので、数秒のあいだ利用者の画面に触れる
//   inputhub-selftest --validate-config <config.json>

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import InputHubCore

// MARK: - 小さなテスト用の道具

var checks = 0
var failures = 0

func check(_ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line) {
    checks += 1
    if condition() {
        print("  ok    \(message)")
    } else {
        failures += 1
        print("  FAIL  \(message)   (main.swift:\(line))")
    }
}

func section(_ title: String) { print("\n\(title)") }

func describe(_ rule: Rule) -> String {
    let device = rule.sourceKeys.isEmpty ? "すべてのデバイス" : rule.sourceKeys.joined(separator: ", ")
    let apps = rule.appBundleIDs.isEmpty ? "すべてのアプリ" : rule.appBundleIDs.joined(separator: ", ")
    let trigger = (rule.modifiers.symbols + [rule.input.displayName]).joined()
    let note = rule.note.isEmpty ? "" : "  // \(rule.note)"
    return "\(rule.isEnabled ? "●" : "○") [\(device)] \(trigger) → \(rule.action.displayString)  (\(apps))\(note)"
}

/// 別のスレッドからも読み書きする値を入れておく箱
final class Locked<Value> {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

/// ウィンドウの移動のテストで使う、偽のウィンドウ
final class FakeWindow: MovableWindow {
    private let state: Locked<(frame: CGRect, moves: [CGPoint], frames: [CGRect], refusesMoves: Bool)>
    private let raises = Locked(0)
    private let resizable: Bool

    init(at position: CGPoint, size: CGSize = CGSize(width: 400, height: 300), resizable: Bool = true) {
        state = Locked((CGRect(origin: position, size: size), [], [], false))
        self.resizable = resizable
    }

    var identity: AnyHashable { ObjectIdentifier(self) }
    var isResizable: Bool { resizable }
    var position: CGPoint { state.value.frame.origin }
    var size: CGSize { state.value.frame.size }
    /// 位置だけを変えた履歴
    var moves: [CGPoint] { state.value.moves }
    /// 位置と大きさを変えた履歴
    var frames: [CGRect] { state.value.frames }
    var refusesMoves: Bool {
        get { state.value.refusesMoves }
        set { state.value.refusesMoves = newValue }
    }
    /// 手前に出すよう頼まれた回数
    var raiseCount: Int { raises.value }

    func frame() -> CGRect? { state.value.frame }

    func bringToFront() { raises.value += 1 }

    func move(to origin: CGPoint) -> Bool {
        var current = state.value
        if current.refusesMoves { return false }
        current.frame.origin = origin
        current.moves.append(origin)
        state.value = current
        return true
    }

    func setFrame(_ frame: CGRect) -> Bool {
        var current = state.value
        current.frame = frame
        current.frames.append(frame)
        state.value = current
        return true
    }
}

final class FakeLocator: WindowLocator {
    private let frames: [(frame: CGRect, window: FakeWindow)]
    private let seen = Locked<[CGPoint]>([])

    init(_ frames: [(frame: CGRect, window: FakeWindow)]) { self.frames = frames }

    /// 探しに来た位置
    var lookups: [CGPoint] { seen.value }

    func window(at point: CGPoint) -> MovableWindow? {
        seen.value += [point]
        return frames.first { $0.frame.contains(point) }?.window
    }
}

/// 実際のウィンドウを使う確認で、テスト用のウィンドウを 1 つ出す
func makeTestWindow(center: CGPoint? = nil, level: NSWindow.Level = .floating, resizable: Bool = false) -> NSWindow {
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    application.finishLaunching()

    let size = NSSize(width: 280, height: 160)
    let primary = NSScreen.screens[0]
    var origin = NSPoint(x: primary.visibleFrame.maxX - size.width - 120, y: primary.visibleFrame.minY + 120)
    if let center {
        // center は画面全体の左上が原点。Cocoa の座標（左下が原点）に直す
        origin = NSPoint(x: center.x - size.width / 2, y: primary.frame.height - center.y - size.height / 2)
    }
    let window = NSWindow(
        contentRect: NSRect(origin: origin, size: size),
        styleMask: resizable ? [.titled, .resizable] : [.titled],
        backing: .buffered,
        defer: false
    )
    window.title = "InputHub 動作テスト"
    // 作成時に、macOS がウィンドウをメインの画面へ置き直すことがある（別の画面の位置を指定した場合）。
    // 作ったあとで、あらためて位置を指定する
    window.setFrame(window.frameRect(forContentRect: NSRect(origin: origin, size: size)), display: false)
    window.isReleasedWhenClosed = false
    // 既定では、ほかのウィンドウに隠れないよう手前の層に出す
    window.level = level
    let label = NSTextField(labelWithString: "ウィンドウの移動を確認しています。\n数秒で閉じます。")
    label.alignment = .center
    label.frame = NSRect(x: 0, y: 50, width: size.width, height: 44)
    window.contentView?.addSubview(label)
    window.orderFrontRegardless()
    return window
}

/// メインスレッドのイベント処理を回しながら待つ（アクセシビリティ API の問い合わせに応えるために必要）
func pump(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

/// ウィンドウの位置を、画面全体の左上を原点にした座標で返す
func topLeft(of window: NSWindow) -> CGPoint {
    CGPoint(x: window.frame.minX, y: NSScreen.screens[0].frame.height - window.frame.maxY)
}

/// これから合成の入力で操作する位置にあるのが、意図したウィンドウかを確かめる。
/// 違っていれば、利用者のウィンドウをつかんで動かしてしまうので、理由を表示して何もせずに終了する。
func requireClickTarget(at point: CGPoint, windowNumber: Int? = nil, pid: pid_t? = nil, cleanup: () -> Void = {}) {
    // ウィンドウサーバーへの問い合わせは、AppKit の準備が済んでいないと答えが返らない
    _ = NSApplication.shared
    let target = AXWindowLocator.clickTarget(at: point)
    var problem: String?
    if let target {
        if let windowNumber, target.number != windowNumber {
            problem = "別のウィンドウ（番号 \(target.number)・pid \(target.ownerPID)・層 \(target.layer)）が手前にあります"
        } else if let pid, target.ownerPID != pid {
            problem = "別のアプリ（pid \(target.ownerPID)・層 \(target.layer)）のウィンドウが手前にあります"
        }
    } else {
        problem = "その位置にウィンドウがありません"
    }
    guard let problem else { return }
    cleanup()
    print("SKIP: 操作する位置（\(Int(point.x)), \(Int(point.y))）にあるのがテスト用のウィンドウではないため、何もせずに終了します。\(problem)。")
    exit(2)
}

/// 画面に出ているウィンドウの一覧（手前から順）
func onScreenWindows() -> [[String: Any]] {
    CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
}

/// 重なり順（小さいほど手前）。見つからなければ nil
func zOrder(ofWindowNumber number: Int) -> Int? {
    onScreenWindows().firstIndex { ($0[kCGWindowNumber as String] as? Int) == number }
}

/// そのプロセスの、ふつうの層にあるウィンドウのうち一番手前のものの重なり順
func zOrder(ofWindowOwnedBy pid: pid_t) -> Int? {
    onScreenWindows().firstIndex {
        ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int ?? 99) < 20
    }
}

/// 重なり順の確認に使う「覆い」のウィンドウを、別のプロセスで出す（別のアプリのウィンドウとして扱われる）
func spawnCoverWindow(topLeft: CGPoint, seconds: Double = 12) -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    // テスト用のウィンドウはすべて「手前の層」に出す。利用者が常に手前に表示しているウィンドウの下に隠れないようにするため
    process.arguments = ["--helper-cover-window", "\(topLeft.x)", "\(topLeft.y)", "\(seconds)"]
    try? process.run()
    return process
}

/// ウィンドウの範囲を、画面全体の左上を原点にした座標で返す
func cgFrame(of window: NSWindow) -> CGRect {
    CGRect(x: window.frame.minX, y: NSScreen.screens[0].frame.height - window.frame.maxY,
           width: window.frame.width, height: window.frame.height)
}

/// 2 つの範囲がほぼ同じか
func isClose(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 2) -> Bool {
    abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
        && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
}

/// アプリ本体と同じように、マウスの移動などのイベントをウィンドウへ配りながら待つ
func pumpEvents(_ seconds: TimeInterval) {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if let event = NSApp.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
    }
}

/// カーソルを実際に動かす
func postMouseMove(to point: CGPoint, source: CGEventSource? = nil) {
    CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
        .post(tap: .cghidEventTap)
}

// MARK: - 診断モード

final class PointerProbe {
    let resolver = SourceResolver()
    var counts: [String: Int] = [:]
    var withSender = 0
    var total = 0
}

let arguments = Array(CommandLine.arguments.dropFirst())

if arguments.first == "--probe" {
    let resolver = SourceResolver()
    print("デバイス判定 API (CGEventCopyIOHIDEvent / IOHIDEventGetSenderID): \(resolver.isDeviceAttributionAvailable ? "利用可" : "利用不可")")
    print("アクセシビリティ (このプロセス): \(AXIsProcessTrusted() ? "許可済み" : "未許可")")
    print("入力の監視 preflight: \(CGPreflightListenEventAccess())")
    print("入力の送信 preflight: \(CGPreflightPostEventAccess())")
    exit(0)
}

if arguments.first == "--devices" {
    let monitor = HIDDeviceMonitor()
    monitor.start()
    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    monitor.refresh()
    for device in monitor.devices {
        print("\(device.kind.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0)) \(device.key ?? "-")  \(device.name)  [\(device.detail)]")
    }
    if monitor.devices.isEmpty { print("(デバイスが見つかりません)") }
    exit(0)
}

if arguments.first == "--probe-pointer" {
    let seconds = Double(arguments.dropFirst().first ?? "") ?? 8
    guard AXIsProcessTrusted() || CGPreflightListenEventAccess() else {
        print("SKIP: このプロセスには入力を監視する権限がないため、実機イベントでの確認はできません。")
        exit(0)
    }
    let probe = PointerProbe()
    let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .scrollWheel]
    let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
    let callback: CGEventTapCallBack = { _, _, event, refcon in
        if let refcon {
            let probe = Unmanaged<PointerProbe>.fromOpaque(refcon).takeUnretainedValue()
            probe.total += 1
            if probe.resolver.senderRegistryID(of: event) != nil { probe.withSender += 1 }
            let source = probe.resolver.resolve(event)
            probe.counts["\(source.name)  [\(source.key ?? "-")]", default: 0] += 1
        }
        return Unmanaged.passUnretained(event)
    }
    guard let tap = CGEvent.tapCreate(
        tap: .cgSessionEventTap,
        place: .tailAppendEventTap,
        options: .listenOnly,
        eventsOfInterest: mask,
        callback: callback,
        userInfo: Unmanaged.passUnretained(probe).toOpaque()
    ) else {
        print("SKIP: イベントタップを作成できませんでした。")
        exit(0)
    }
    let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    print("\(Int(seconds)) 秒間、マウスの移動／スクロールを観測します…")
    CFRunLoopRunInMode(.defaultMode, seconds, false)
    CGEvent.tapEnable(tap: tap, enable: false)
    print("観測したイベント: \(probe.total) 件（HID 送信元 ID 付き: \(probe.withSender) 件）")
    for (name, count) in probe.counts.sorted(by: { $0.value > $1.value }) {
        print("  \(count) 件  \(name)")
    }
    if probe.total == 0 { print("  (この間マウスは動いていませんでした)") }
    exit(0)
}

if arguments.first == "--tap-test" {
    // 本物のイベントタップを通す確認。ほぼ使われない F20 を 1 回だけ送り、
    // エンジンがそれを握りつぶして F19 に置き換えるかを見る（F19 は実際には送らず sink で受ける）。
    guard AXIsProcessTrusted() else {
        print("SKIP: このプロセスにはアクセシビリティの許可がないため、実タップの確認はできません。")
        exit(0)
    }
    let keyF19 = 0x50, keyF20 = 0x5A
    final class TapTestState {
        var leaked = 0
        var posted: [(keyCode: Int, down: Bool)] = []
        var entries: [MonitorEntry] = []
        let lock = NSLock()
    }
    let state = TapTestState()
    let poster = EventPoster()
    poster.sink = { event in
        state.lock.lock()
        state.posted.append((Int(event.getIntegerValueField(.keyboardEventKeycode)), event.type == .keyDown))
        state.lock.unlock()
    }
    let engine = RemapEngine(poster: poster)
    engine.update(rules: [Rule(input: .key(keyF20), action: .shortcut(keyF19))], enabled: true)
    engine.setMonitor { entry in
        state.lock.lock()
        state.entries.append(entry)
        state.lock.unlock()
    }

    // エンジンの後ろに置く監視タップ。F20 がここまで届いたら握りつぶせていない。
    let leakCallback: CGEventTapCallBack = { _, _, event, refcon in
        if let refcon, event.getIntegerValueField(.keyboardEventKeycode) == 0x5A {
            Unmanaged<TapTestState>.fromOpaque(refcon).takeUnretainedValue().leaked += 1
        }
        return Unmanaged.passUnretained(event)
    }
    let keyMask = (CGEventMask(1) << CGEventMask(CGEventType.keyDown.rawValue)) | (CGEventMask(1) << CGEventMask(CGEventType.keyUp.rawValue))
    guard let leakTap = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
        eventsOfInterest: keyMask, callback: leakCallback,
        userInfo: Unmanaged.passUnretained(state).toOpaque()
    ) else {
        print("SKIP: 監視用のイベントタップを作成できませんでした。")
        exit(0)
    }
    CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(kCFAllocatorDefault, leakTap, 0), .commonModes)
    CGEvent.tapEnable(tap: leakTap, enable: true)

    check(engine.start(), "イベントタップを作成して開始できる")
    CFRunLoopRunInMode(.defaultMode, 0.3, false)
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyF20), keyDown: down)!
        event.flags = []
        event.post(tap: .cghidEventTap)
        CFRunLoopRunInMode(.defaultMode, 0.25, false)
    }
    CFRunLoopRunInMode(.defaultMode, 0.4, false)
    engine.stop()
    CGEvent.tapEnable(tap: leakTap, enable: false)

    state.lock.lock()
    let posted = state.posted
    let entries = state.entries
    state.lock.unlock()
    check(posted.count == 2 && posted[0].keyCode == keyF19 && posted[0].down && posted[1].keyCode == keyF19 && !posted[1].down,
          "実タップ経由で F20 → F19（押下と解放）に置き換わる: \(posted)")
    check(state.leaked == 0, "元の F20 は後段へ漏れない（漏れた数: \(state.leaked)）")
    // この間に利用者が実際に打ったキーも記録に混ざるので、テスト用の F20 だけを見る
    if let entry = entries.first(where: { $0.input == .key(keyF20) }) {
        print("  info  送信した F20 の入力元: \(entry.source.name) [\(entry.source.key ?? "判定不可")]")
        check(entry.source.origin == .process, "ソフトウェアが送ったイベントは「アプリが送った入力」と判定される")
    } else {
        check(false, "モニタに F20 の記録が届く")
    }
    let hardware = Set(entries.filter { $0.input != .key(keyF20) }.map { "\($0.source.name) [\($0.source.key ?? "判定不可")]" })
    if !hardware.isEmpty { print("  info  同じ時間帯に実機から届いたキーの入力元: \(hardware.sorted().joined(separator: ", "))") }
    print("\n\(checks) 件中 \(checks - failures) 件成功、\(failures) 件失敗")
    exit(failures == 0 ? 0 : 1)
}

if arguments.first == "--observe-remap" {
    // 起動中の InputHub 本体を外から確かめる。F20 を 1 回送り、後段に届くイベントを観測する。
    // 「F20 → F19」のルールを読み込ませた InputHub が動いていれば、F20 は消えて F19（目印付き）が届く。
    guard AXIsProcessTrusted() else {
        print("SKIP: このプロセスにはアクセシビリティの許可がないため確認できません。")
        exit(0)
    }
    final class Observation {
        var leakedF20 = 0
        var leakedButton25 = 0
        var markedF19: [Bool] = []
        var flagsOfF19: [UInt64] = []
        var flagsOfF18: [UInt64] = []
    }
    let observation = Observation()
    let callback: CGEventTapCallBack = { _, type, event, refcon in
        if let refcon, type == .otherMouseDown || type == .otherMouseUp {
            if event.getIntegerValueField(.mouseEventButtonNumber) == 25 {
                Unmanaged<Observation>.fromOpaque(refcon).takeUnretainedValue().leakedButton25 += 1
            }
        }
        if let refcon, type == .keyDown || type == .keyUp {
            let observation = Unmanaged<Observation>.fromOpaque(refcon).takeUnretainedValue()
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if code == 0x5A { observation.leakedF20 += 1 }
            if code == 0x50, event.getIntegerValueField(.eventSourceUserData) == EventPoster.marker {
                observation.markedF19.append(type == .keyDown)
                observation.flagsOfF19.append(event.flags.rawValue)
            }
            if code == 0x4F, type == .keyDown, event.getIntegerValueField(.eventSourceUserData) == EventPoster.marker {
                observation.flagsOfF18.append(event.flags.rawValue)
            }
        }
        return Unmanaged.passUnretained(event)
    }
    let observed: [CGEventType] = [.keyDown, .keyUp, .otherMouseDown, .otherMouseUp]
    let mask = observed.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
    guard let tap = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
        eventsOfInterest: mask, callback: callback,
        userInfo: Unmanaged.passUnretained(observation).toOpaque()
    ) else {
        print("SKIP: 観測用のイベントタップを作成できませんでした。")
        exit(0)
    }
    CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0), .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    CFRunLoopRunInMode(.defaultMode, 0.3, false)
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 0x5A, keyDown: down)!
        event.flags = []
        event.post(tap: .cghidEventTap)
        CFRunLoopRunInMode(.defaultMode, 0.4, false)
    }
    CFRunLoopRunInMode(.defaultMode, 0.6, false)
    CGEvent.tapEnable(tap: tap, enable: false)
    check(observation.leakedF20 == 0, "InputHub 本体が F20 を握りつぶす（後段に届いた数: \(observation.leakedF20)）")
    check(observation.markedF19 == [true, false], "InputHub 本体が F19 の押下と解放を実際に送る: \(observation.markedF19)")
    if let flags = observation.flagsOfF19.first {
        check(flags & CGEventFlags.maskSecondaryFn.rawValue != 0, "送られた F19 に fn フラグが付いている")
    }
    observation.leakedF20 = 0

    // マウスボタン（実在しないボタン 25）でも同じことを確かめる。カーソルは動かさない。
    observation.markedF19 = []
    CGEvent.tapEnable(tap: tap, enable: true)
    let location = CGEvent(source: nil)?.location ?? .zero
    for type in [CGEventType.otherMouseDown, .otherMouseUp] {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location, mouseButton: .center)!
        event.setIntegerValueField(.mouseEventButtonNumber, value: 25)
        event.flags = []
        event.post(tap: .cghidEventTap)
        CFRunLoopRunInMode(.defaultMode, 0.4, false)
    }
    CFRunLoopRunInMode(.defaultMode, 0.6, false)
    CGEvent.tapEnable(tap: tap, enable: false)
    // 左右を区別した修飾キーの組み合わせ（「右⌃ + F20 → F18、ほかの修飾キーは引き継ぐ」というルール）。
    // 修飾キー自体は送らず、キーイベントのフラグだけで表すので、利用者の入力には影響しない。
    CGEvent.tapEnable(tap: tap, enable: true)
    let rightControlAndLeftShift = CGEventFlags(rawValue:
        CGEventFlags.maskControl.rawValue | 0x2000 | CGEventFlags.maskShift.rawValue | 0x02 | 0x100)
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 0x5A, keyDown: down)!
        event.flags = rightControlAndLeftShift
        event.post(tap: .cghidEventTap)
        CFRunLoopRunInMode(.defaultMode, 0.4, false)
    }
    CFRunLoopRunInMode(.defaultMode, 0.4, false)
    CGEvent.tapEnable(tap: tap, enable: false)
    if let flags = observation.flagsOfF18.first {
        check(flags & CGEventFlags.maskShift.rawValue != 0 && flags & CGEventFlags.maskControl.rawValue == 0,
              "右⌃ + ⇧ + F20 → ⇧F18（右⌃ は消費し、⇧ は引き継ぐ）")
    } else {
        check(false, "右⌃ + F20 のルールで F18 が送られる")
    }

    check(observation.leakedButton25 == 0, "InputHub 本体がマウスのボタン 25 を握りつぶす（後段に届いた数: \(observation.leakedButton25)）")
    check(observation.markedF19 == [true, false], "マウスのボタン → キーの置き換えで F19 の押下と解放を送る: \(observation.markedF19)")
    check(observation.leakedF20 == 0, "修飾キー付きの F20 も後段へ漏れない（漏れた数: \(observation.leakedF20)）")
    print("\n\(checks) 件中 \(checks - failures) 件成功、\(failures) 件失敗")
    exit(failures == 0 ? 0 : 1)
}

if arguments.first == "--watch" {
    // 指定した秒数だけ、マウスの追加ボタンと「マウスが出すキー」を観測して表示する（何も変更しない）。
    // 入口（HID）と出口（セッション末尾）の 2 か所で見るので、途中のアプリが何をしたかが分かる。
    // 個人の入力を記録しないよう、それ以外のキーは件数だけ数える。
    let seconds = Double(arguments.dropFirst().first ?? "") ?? 30
    guard AXIsProcessTrusted() else {
        print("SKIP: このプロセスにはアクセシビリティの許可がないため観測できません。")
        exit(0)
    }
    final class Watch {
        let resolver = SourceResolver()
        let start = CFAbsoluteTimeGetCurrent()
        var otherKeys = 0
        var shown = 0
        var lastShown = CFAbsoluteTimeGetCurrent()
        // G604 のボタンに割り当ててあるキー: 4 5 6 7 8 9 - テンキー+
        let mouseKeys: Set<Int64> = [0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19, 0x1B, 0x45]
        func handle(level: String, type: CGEventType, event: CGEvent) {
            let isMouse = type == .otherMouseDown || type == .otherMouseUp
            let isKey = type == .keyDown || type == .keyUp
            guard isMouse || isKey else { return }
            let marked = event.getIntegerValueField(.eventSourceUserData) == EventPoster.marker
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if isKey, !marked, !mouseKeys.contains(code) {
                if level == "入口" && type == .keyDown { otherKeys += 1 }
                return
            }
            let name: String
            if isMouse {
                name = MouseButtons.name(Int(event.getIntegerValueField(.mouseEventButtonNumber)))
            } else {
                name = (Modifiers(cgFlags: event.flags).symbols + [KeyCodes.ansiNames[Int(code)] ?? KeyCodes.specialNames[Int(code)] ?? "key \(code)"]).joined()
            }
            let action = (type == .otherMouseDown || type == .keyDown) ? "押す" : "離す"
            let source = resolver.resolve(event)
            let time = String(format: "%5.2f", CFAbsoluteTimeGetCurrent() - start)
            let origin = marked ? "InputHub が送信" : "\(source.name) [\(source.key ?? "-")]"
            print("\(time)s \(level) \(isMouse ? "マウス" : "キー  ") \(action) \(name.padding(toLength: 10, withPad: " ", startingAt: 0)) ← \(origin)")
            fflush(stdout)
            shown += 1
            lastShown = CFAbsoluteTimeGetCurrent()
        }
    }
    let watch = Watch()
    let types: [CGEventType] = [.keyDown, .keyUp, .otherMouseDown, .otherMouseUp]
    let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
    let entryCallback: CGEventTapCallBack = { _, type, event, refcon in
        if let refcon { Unmanaged<Watch>.fromOpaque(refcon).takeUnretainedValue().handle(level: "入口", type: type, event: event) }
        return Unmanaged.passUnretained(event)
    }
    let exitCallback: CGEventTapCallBack = { _, type, event, refcon in
        if let refcon { Unmanaged<Watch>.fromOpaque(refcon).takeUnretainedValue().handle(level: "出口", type: type, event: event) }
        return Unmanaged.passUnretained(event)
    }
    let context = Unmanaged.passUnretained(watch).toOpaque()
    guard let entryTap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly,
                                           eventsOfInterest: mask, callback: entryCallback, userInfo: context),
          let exitTap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                          eventsOfInterest: mask, callback: exitCallback, userInfo: context)
    else {
        print("SKIP: 観測用のイベントタップを作成できませんでした。")
        exit(0)
    }
    for tap in [entryTap, exitTap] {
        CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }
    print("\(Int(seconds)) 秒間観測します（入口 = macOS に届いた直後、出口 = 各アプリの処理が終わったあと）")
    fflush(stdout)
    // 2 つ目の引数があれば、最後の入力からその秒数たったところで早めに終える
    let idleLimit = Double(arguments.dropFirst(2).first ?? "") ?? 0
    let deadline = CFAbsoluteTimeGetCurrent() + seconds
    while CFAbsoluteTimeGetCurrent() < deadline {
        CFRunLoopRunInMode(.defaultMode, 0.5, false)
        if idleLimit > 0, watch.shown > 0, CFAbsoluteTimeGetCurrent() - watch.lastShown > idleLimit { break }
    }
    for tap in [entryTap, exitTap] { CGEvent.tapEnable(tap: tap, enable: false) }
    print("観測終了（この間のそれ以外のキー入力: \(watch.otherKeys) 回、内容は記録していません）")
    exit(0)
}

if arguments.first == "--watch-modifiers" {
    // 修飾キーの押し離しと、英数／かなキーだけを表示する（それ以外のキーは「・」とだけ出し、内容は記録しない）。
    let seconds = Double(arguments.dropFirst().first ?? "") ?? 20
    guard AXIsProcessTrusted() else {
        print("SKIP: このプロセスにはアクセシビリティの許可がないため観測できません。")
        exit(0)
    }
    final class ModifierWatch {
        let resolver = SourceResolver()
        let start = CFAbsoluteTimeGetCurrent()
        var lines = 0
        func handle(type: CGEventType, event: CGEvent) {
            let time = String(format: "%5.2f", CFAbsoluteTimeGetCurrent() - start)
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            if type == .flagsChanged {
                let raw = event.flags.rawValue
                let state = KeyCodes.modifierIsDown(keyCode: code, flags: event.flags)
                let source = resolver.resolve(event)
                print("\(time)s 修飾キー \(KeyCodes.name(for: code).padding(toLength: 4, withPad: " ", startingAt: 0)) \(state == true ? "押す" : state == false ? "離す" : "?  ") flags=0x\(String(raw, radix: 16)) → \(Modifiers(cgFlags: event.flags).symbols.joined())  ← \(source.name)")
                lines += 1
            } else if type == .keyDown, code == 0x66 || code == 0x68 {
                let marked = event.getIntegerValueField(.eventSourceUserData) == EventPoster.marker
                let source = resolver.resolve(event)
                print("\(time)s キー     \(KeyCodes.name(for: code)) 押す  ← \(marked ? "InputHub が送信" : source.name)")
                lines += 1
            } else if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                print("\(time)s ・")
            }
            fflush(stdout)
        }
    }
    let watch = ModifierWatch()
    let types: [CGEventType] = [.keyDown, .flagsChanged]
    let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
    let callback: CGEventTapCallBack = { _, type, event, refcon in
        if let refcon { Unmanaged<ModifierWatch>.fromOpaque(refcon).takeUnretainedValue().handle(type: type, event: event) }
        return Unmanaged.passUnretained(event)
    }
    guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                      eventsOfInterest: mask, callback: callback,
                                      userInfo: Unmanaged.passUnretained(watch).toOpaque()) else {
        print("SKIP: 観測用のイベントタップを作成できませんでした。")
        exit(0)
    }
    CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0), .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    CFRunLoopRunInMode(.defaultMode, seconds, false)
    CGEvent.tapEnable(tap: tap, enable: false)
    print("観測終了（修飾キー関連 \(watch.lines) 行）")
    exit(0)
}

if arguments.first == "--keymap-status" {
    // 接続中のキーボードに、いま実際にかかっているキーの入れ替えを表示する（読み取りのみ）
    for item in KeyMapper().currentMappings() {
        let pairs = item.mapping.sorted { $0.key < $1.key }.map { source, destination -> String in
            func name(_ value: UInt64) -> String { HIDKey(page: Int(value >> 32), usage: Int(value & 0xFFFF_FFFF)).displayName }
            return "\(name(source))→\(name(destination))"
        }
        print("\(item.sourceKey)  \(pairs.isEmpty ? "(入れ替えなし)" : pairs.joined(separator: "  "))")
    }
    exit(0)
}

if arguments.first == "--keymap-test" {
    // キーの入れ替えを実際の API で「設定 → 読み戻し → 解除」できるか確かめる。
    // ふつうのキーボードには存在しない F19 → F20 を使うので、入力には影響しない。
    let mapper = KeyMapper()
    let before = mapper.currentMappings()
    guard let target = before.first(where: { !$0.sourceKey.hasPrefix("hid:05ac:024f") && $0.mapping.isEmpty })?.sourceKey else {
        print("SKIP: 入れ替えが空のキーボードが見つかりません")
        exit(0)
    }
    var config = Config()
    config.keyMaps[target] = [KeySwap(from: .keyboard(0x6E), to: .keyboard(0x6F))]
    let result = mapper.apply(config: config)
    check(result.failures == 0 && result.activeSourceKeys == [target], "\(target) に入れ替えを設定できる")
    let during = mapper.currentMappings().filter { $0.sourceKey == target }
    check(!during.isEmpty && during.allSatisfy { $0.mapping == [0x7_0000_006E: 0x7_0000_006F] }, "設定した入れ替えを読み戻せる")
    config.isEnabled = false
    _ = mapper.apply(config: config)
    check(mapper.currentMappings().filter { $0.sourceKey == target }.allSatisfy { $0.mapping.isEmpty }, "全体をオフにすると入れ替えが外れる")
    config.isEnabled = true
    _ = mapper.apply(config: config)
    mapper.clear()
    check(mapper.currentMappings().filter { $0.sourceKey == target }.allSatisfy { $0.mapping.isEmpty }, "終了時の解除で入れ替えが外れる")
    print("\n\(checks) 件中 \(checks - failures) 件成功、\(failures) 件失敗")
    exit(failures == 0 ? 0 : 1)
}

if arguments.first == "--validate-config" {
    guard let path = arguments.dropFirst().first else {
        print("使い方: inputhub-selftest --validate-config <config.json>")
        exit(2)
    }
    do {
        let config = try Config.decode(from: Data(contentsOf: URL(fileURLWithPath: path)))
        print("version \(config.version) / 全体: \(config.isEnabled ? "有効" : "無効") / ルール \(config.rules.count) 件")
        for rule in config.rules { print("  " + describe(rule)) }
        for (key, alias) in config.aliases.sorted(by: { $0.key < $1.key }) { print("  別名: \(key) = \(alias)") }
        exit(0)
    } catch {
        print("読み込めません: \(error)")
        exit(1)
    }
}

if arguments.first == "--helper-cover-window" {
    // ほかのモードから起動される補助。指定の位置にふつうのウィンドウを 1 枚出し、指定の秒数で終了する
    let x = Double(arguments.dropFirst().first ?? "") ?? 100
    let y = Double(arguments.dropFirst(2).first ?? "") ?? 100
    let seconds = Double(arguments.dropFirst(3).first ?? "") ?? 10
    let window = makeTestWindow(center: CGPoint(x: x + 140, y: y + 94))
    window.title = "InputHub 動作テスト（覆い）"
    pump(seconds)
    exit(0)
}

if arguments.first == "--event-taps" {
    // 入力イベントを受け取っているアプリの一覧。InputHub の監視が動いているかを外から確かめるのに使う
    var count: UInt32 = 0
    CGGetEventTapList(0, nil, &count)
    var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
    CGGetEventTapList(count, &taps, &count)
    var byProcess: [String: Int] = [:]
    for tap in taps.prefix(Int(count)) where tap.enabled {
        let name = NSRunningApplication(processIdentifier: tap.tappingProcess)?.localizedName ?? "pid \(tap.tappingProcess)"
        byProcess[name, default: 0] += 1
    }
    print("入力イベントを受け取っているアプリ（有効なタップ数）:")
    for (name, number) in byProcess.sorted(by: { $0.key < $1.key }) {
        print("  \(name): \(number)")
    }
    exit(0)
}

if arguments.first == "--window-move-test" {
    // 実際のウィンドウを 1 つ出し、アクセシビリティ API で見つけて動かせるかを確かめる。
    // 修飾キーとカーソルは模擬の値を使うので、利用者の入力やカーソルには触れない。
    guard AXIsProcessTrusted() else {
        print("SKIP: このプロセスにはアクセシビリティの許可がないため確認できません。")
        exit(0)
    }
    let window = makeTestWindow()
    pump(0.5)
    let start = topLeft(of: window)
    let center = CGPoint(x: start.x + window.frame.width / 2, y: start.y + window.frame.height / 2)

    // このプロセスのウィンドウへの問い合わせにはメインスレッドが応えるので、探すのは別のスレッドで行う
    let locator = AXWindowLocator()
    let lookup = Locked<(done: Bool, found: Bool, origin: CGPoint?)>((false, false, nil))
    DispatchQueue.global().async {
        let found = locator.window(at: center)
        lookup.value = (true, found != nil, found?.frame()?.origin)
    }
    for _ in 0..<60 where !lookup.value.done { pump(0.05) }
    check(lookup.value.found, "カーソルの下にあるウィンドウを見つけられる")
    if let origin = lookup.value.origin {
        check(abs(origin.x - start.x) <= 1 && abs(origin.y - start.y) <= 1,
              "見つけたのはテスト用のウィンドウ（位置 \(origin) / 実際 \(start)）")
    } else {
        check(false, "見つけたウィンドウの位置を読める")
    }

    // 判断とタイマーは本物、カーソルと修飾キーは模擬
    let cursor = Locked(center)
    let started = Locked(0)
    let mover = WindowMover(locator: locator, cursor: { cursor.value }, heldModifiers: { nil }, mouseButtonDown: { false })
    mover.onMoveStarted = { started.value += 1 }
    // この確認は位置だけを見る。操作中のアプリからフォーカスを奪わないよう、手前には出さない設定にする
    mover.update(settings: WindowMoveSettings(isEnabled: true, modifiers: [.control, .option], raisesWindow: false))
    let held: Modifiers = [.control, .leftControl, .option, .leftOption]

    mover.modifiersChanged(held)
    pump(0.3)
    cursor.value = CGPoint(x: center.x - 6, y: center.y)
    pump(0.15)
    check(mover.isMoving && started.value == 1, "修飾キーを押したままカーソルを動かすと、ウィンドウをつかむ")
    for step in 1...10 {
        cursor.value = CGPoint(x: center.x - 6 - CGFloat(step) * 12, y: center.y - CGFloat(step) * 8)
        pump(0.03)
    }
    pump(0.25)
    let moved = topLeft(of: window)
    check(abs(moved.x - (start.x - 120)) <= 1 && abs(moved.y - (start.y - 80)) <= 1,
          "カーソルが動いた分（左へ 120、上へ 80）だけ、実際のウィンドウが動く（\(start) → \(moved)）")

    mover.modifiersChanged([])
    pump(0.1)
    cursor.value = CGPoint(x: center.x + 200, y: center.y + 100)
    pump(0.2)
    check(topLeft(of: window) == moved && !mover.isMoving, "修飾キーを離したあとは、カーソルが動いてもウィンドウは動かない")

    // キーを押した回は動かさない
    cursor.value = CGPoint(x: moved.x + 140, y: moved.y + 80)
    mover.modifiersChanged(held)
    pump(0.3)
    cursor.value = CGPoint(x: moved.x + 150, y: moved.y + 80)
    pump(0.15)
    mover.inputPressed()
    pump(0.1)
    let beforePress = topLeft(of: window)
    cursor.value = CGPoint(x: moved.x + 250, y: moved.y + 180)
    pump(0.2)
    check(topLeft(of: window) == beforePress && !mover.isMoving, "キーを押した回は、そこで移動をやめる")
    mover.modifiersChanged([])
    pump(0.1)

    window.orderOut(nil)
    print("\n\(checks) 件中 \(checks - failures) 件成功、\(failures) 件失敗")
    exit(failures == 0 ? 0 : 1)
}

if arguments.first == "--window-move-own-window-test" {
    // 自分のプロセスのウィンドウを動かす場面の確認。
    // カーソルがそのウィンドウの上で動いていて、メインスレッドがマウスの移動を処理している最中に
    // ウィンドウを動かしても、メインスレッドが止まらない（デッドロックしない）こと。
    //
    // カーソルの位置にテスト用のウィンドウを出し、2 秒ほどカーソルを小さく動かして、最後に元の位置へ戻す。
    // 修飾キーは模擬の値を使うので、キー入力には触れない。
    guard AXIsProcessTrusted() else {
        print("SKIP: このプロセスにはアクセシビリティの許可がないため確認できません。")
        exit(0)
    }
    let origin = CGEvent(source: nil)?.location ?? .zero
    let window = makeTestWindow(center: origin)
    // アプリ本体のウィンドウと同じように、マウスの移動を受け取るようにする
    window.acceptsMouseMovedEvents = true
    if let content = window.contentView {
        content.addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: content,
            userInfo: nil
        ))
    }
    pumpEvents(0.5)
    let start = topLeft(of: window)
    requireClickTarget(at: origin, windowNumber: window.windowNumber)

    // メインスレッドが動き続けているかを、別のスレッドから見張る
    let heartbeat = Locked(Date())
    let beat = Timer(timeInterval: 0.05, repeats: true) { _ in heartbeat.value = Date() }
    RunLoop.current.add(beat, forMode: .common)
    let finished = Locked(false)
    Thread.detachNewThread {
        while !finished.value {
            Thread.sleep(forTimeInterval: 0.25)
            if Date().timeIntervalSince(heartbeat.value) > 2.5 {
                postMouseMove(to: origin)
                print("  FAIL  自分のウィンドウを動かしている最中に、メインスレッドが止まった（デッドロック）")
                print("\n1 件中 0 件成功、1 件失敗")
                fflush(stdout)
                _exit(1)
            }
        }
    }

    /// つかもうとした瞬間の状況を残しておく（うまくいかなかったときの手がかり）
    final class RecordingLocator: WindowLocator {
        let base = AXWindowLocator()
        let log = Locked<[String]>([])

        func window(at point: CGPoint) -> MovableWindow? {
            let target = AXWindowLocator.clickTarget(at: point)
            let found = base.window(at: point)
            let description = target.map { "番号 \($0.number)・pid \($0.ownerPID)・層 \($0.layer)・\($0.bounds)" } ?? "なし"
            log.value += ["位置 \(point) でクリックを受け取るウィンドウ: \(description) → \(found == nil ? "つかめない" : "つかんだ")"]
            return found
        }
    }
    let recorder = RecordingLocator()
    let windowNumber = window.windowNumber

    // ウィンドウサーバーへの問い合わせは見張り用のスレッドから行う。メインスレッドがイベントを処理している
    // 最中に別のスレッドから何度尋ねても、同じ答え（このウィンドウ）が返ること
    let probe = Locked<(done: Bool, other: Int, none: Int)>((false, 0, 0))
    let centerOfWindow = CGPoint(x: start.x + window.frame.width / 2, y: start.y + window.frame.height / 2)
    DispatchQueue.global().async {
        var other = 0, none = 0
        for _ in 0..<2000 {
            if let target = AXWindowLocator.clickTarget(at: centerOfWindow) {
                if target.number != windowNumber || target.ownerPID != getpid() { other += 1 }
            } else {
                none += 1
            }
        }
        probe.value = (true, other, none)
    }
    for _ in 0..<200 where !probe.value.done { pumpEvents(0.05) }
    check(probe.value.done && probe.value.other == 0 && probe.value.none == 0,
          "ウィンドウサーバーへの問い合わせは、別のスレッドから 2000 回尋ねても同じ答えを返す（別のウィンドウ: \(probe.value.other) 回、答えなし: \(probe.value.none) 回）")

    // 判断・タイマー・カーソルは本物、修飾キーは模擬
    let mover = WindowMover(locator: recorder, heldModifiers: { nil }, mouseButtonDown: { false })
    mover.update(settings: WindowMoveSettings(isEnabled: true, modifiers: [.option]))
    mover.modifiersChanged([.option, .leftOption])

    // カーソルを実際に動かす。円を描きながら、全体として右下へ少しずつ流れる。
    // メインスレッドが止まっても続くよう、別のスレッドから送る
    let lastCursor = Locked(origin)
    Thread.detachNewThread {
        let source = CGEventSource(stateID: .hidSystemState)
        Thread.sleep(forTimeInterval: 0.35)
        for step in 0..<220 {
            let angle = Double(step) / 12
            let point = CGPoint(
                x: origin.x + 30 * cos(angle) - 30 + Double(step) * 0.2,
                y: origin.y + 30 * sin(angle) + Double(step) * 0.15
            )
            postMouseMove(to: point, source: source)
            lastCursor.value = point
            Thread.sleep(forTimeInterval: 0.008)
        }
    }
    pumpEvents(2.6)
    let followed = topLeft(of: window)
    let wasMoving = mover.isMoving

    mover.modifiersChanged([])
    pumpEvents(0.2)
    postMouseMove(to: CGPoint(x: lastCursor.value.x + 40, y: lastCursor.value.y + 30))
    pumpEvents(0.3)
    let afterRelease = topLeft(of: window)
    finished.value = true
    postMouseMove(to: origin)
    pumpEvents(0.1)
    window.orderOut(nil)

    check(Date().timeIntervalSince(heartbeat.value) < 1, "カーソルが自分のウィンドウの上で動いている最中に動かしても、メインスレッドは止まらない")
    check(wasMoving, "自分のウィンドウもつかめる")
    if !wasMoving {
        print("        テスト用のウィンドウ: 番号 \(windowNumber)・pid \(getpid())・位置 \(start)、カーソルの初期位置 \(origin)")
        for line in recorder.log.value { print("        \(line)") }
    }
    let dx = followed.x - start.x, dy = followed.y - start.y
    check(abs(dx) + abs(dy) > 20, "自分のウィンドウが、カーソルに付いて動く（動いた量: \(dx), \(dy)）")
    check(afterRelease == followed, "修飾キーを離したあとは動かない")
    print("\n\(checks) 件中 \(checks - failures) 件成功、\(failures) 件失敗")
    exit(failures == 0 ? 0 : 1)
}

if arguments.first == "--window-move-e2e", arguments.dropFirst().first == "snap" {
    // 起動中の InputHub 本体が、ウィンドウを画面の端に寄せたときに並べることを外から確かめる。
    // 「ウィンドウの移動」を ⌥（「--window-move-e2e snap control」なら ⌃）でオンにした InputHub が動いていること。
    //
    // この確認は 10 秒ほど利用者の画面に触れる: カーソルの位置にテスト用のウィンドウを出し、修飾キーを合成して押したまま
    // カーソルを画面の上端と右端まで動かす。テスト用のウィンドウが一時的に画面いっぱい・右半分になる。最後にカーソルを戻す。
    guard AXIsProcessTrusted() else {
        print("SKIP: このプロセスにはアクセシビリティの許可がないため確認できません。")
        exit(0)
    }
    guard let inputHub = NSRunningApplication.runningApplications(withBundleIdentifier: "local.inputhub").first else {
        print("SKIP: InputHub が起動していません。")
        exit(0)
    }
    var waited = 0.0
    while CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 1.5 {
        Thread.sleep(forTimeInterval: 0.25)
        waited += 0.25
        if waited > 20 {
            print("SKIP: キー入力が続いているため、確認を見送りました。")
            exit(0)
        }
    }
    let cursorBefore = CGEvent(source: nil)?.location ?? .zero
    // 「--window-move-e2e snap control main」なら、メニューバーのある画面の中央で確かめる
    // （右端が隣の画面と接している配置で、端への入り込みを確かめるため）
    var origin = cursorBefore
    if arguments.dropFirst(3).first == "main" {
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        origin = CGPoint(x: mainBounds.midX, y: mainBounds.midY)
        postMouseMove(to: origin)
        Thread.sleep(forTimeInterval: 0.3)
    }
    let inputSource = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
    let window = makeTestWindow(center: origin, resizable: true)
    pumpEvents(0.5)
    let start = cgFrame(of: window)
    requireClickTarget(at: origin, windowNumber: window.windowNumber) { postMouseMove(to: cursorBefore) }

    // 期待する範囲は、InputHub と同じ計算で求める
    let primaryHeight = NSScreen.screens[0].frame.height
    let screens = NSScreen.screens.map { screen -> SnapScreen in
        func flipped(_ rect: NSRect) -> CGRect {
            CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
        }
        return SnapScreen(frame: flipped(screen.frame), visibleFrame: flipped(screen.visibleFrame))
    }
    let marginsEnabled = UserDefaults(suiteName: "com.apple.WindowManager")?
        .object(forKey: "EnableTiledWindowMargins") as? Bool ?? true
    let margin = marginsEnabled ? SnapGeometry.tiledWindowMargin : 0
    guard let screen = screens.first(where: { $0.frame.contains(origin) }) else {
        print("SKIP: カーソルのある画面を特定できません。")
        exit(0)
    }
    let expectedFill = SnapGeometry.frame(for: .fill, in: screen.visibleFrame, margin: margin)
    let expectedRight = SnapGeometry.frame(for: .rightHalf, in: screen.visibleFrame, margin: margin)

    let source = CGEventSource(stateID: .hidSystemState)
    let usesControl = arguments.dropFirst(2).first == "control"
    let modifierKey: CGKeyCode = usesControl ? 0x3B : 0x3A
    let modifierFlags: UInt64 = usesControl ? CGEventFlags.maskControl.rawValue | 0x01 : CGEventFlags.maskAlternate.rawValue | 0x20
    func postModifier(down: Bool) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: modifierKey, keyDown: true) else { return }
        event.type = .flagsChanged
        event.flags = CGEventFlags(rawValue: down ? modifierFlags | 0x100 : 0x100)
        event.post(tap: .cghidEventTap)
    }
    /// カーソルを、いまの位置から目的の位置まで少しずつ動かす
    func glide(to destination: CGPoint, steps: Int = 14) {
        let from = CGEvent(source: nil)?.location ?? destination
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            postMouseMove(to: CGPoint(x: from.x + (destination.x - from.x) * t, y: from.y + (destination.y - from.y) * t), source: source)
            pumpEvents(0.02)
        }
    }
    /// InputHub が出している、並ぶ範囲を示す枠（手前の層にある InputHub のウィンドウ）
    func previewFrame() -> CGRect? {
        for info in onScreenWindows() {
            guard (info[kCGWindowOwnerPID as String] as? Int32) == inputHub.processIdentifier,
                  (info[kCGWindowLayer as String] as? Int ?? 0) >= 100,
                  let value = info[kCGWindowBounds as String],
                  let bounds = CGRect(dictionaryRepresentation: value as! CFDictionary),
                  bounds.width > 200 else { continue }
            return bounds
        }
        return nil
    }

    // 1. 上端へ寄せて離す → 最大化
    postModifier(down: true)
    pumpEvents(0.35)
    glide(to: CGPoint(x: origin.x, y: screen.frame.minY + 1))
    pumpEvents(0.5)
    let previewAtTop = previewFrame()
    postModifier(down: false)
    pumpEvents(0.7)
    let afterTop = cgFrame(of: window)
    let previewAfterRelease = previewFrame()

    // 2. つかみ直して下へ動かす → 元の大きさに戻る。
    //    上端はメニューバーなので、先にカーソルを最大化したウィンドウの上まで下ろし、相手を確かめてからつかむ
    let regrabPoint = CGPoint(x: origin.x, y: screen.visibleFrame.minY + 60)
    glide(to: regrabPoint, steps: 6)
    pumpEvents(0.2)
    requireClickTarget(at: regrabPoint, windowNumber: window.windowNumber) { postMouseMove(to: origin, source: source) }
    postModifier(down: true)
    pumpEvents(0.35)
    glide(to: CGPoint(x: origin.x, y: screen.visibleFrame.minY + 260))
    pumpEvents(0.4)
    let afterRegrab = cgFrame(of: window)
    postModifier(down: false)
    pumpEvents(0.4)

    // 3. 右端へ寄せて、少し止めてから離す → 右半分
    let current = CGEvent(source: nil)?.location ?? regrabPoint
    requireClickTarget(at: current, windowNumber: window.windowNumber) { postMouseMove(to: origin, source: source) }
    postModifier(down: true)
    pumpEvents(0.35)
    // 右隣に別の画面があるなら、端を 6 ポイント越えて隣の画面へ入り込んだところで止める
    let rightIsShared = screens.contains { $0.frame != screen.frame && $0.frame.contains(CGPoint(x: screen.frame.maxX + 1, y: screen.frame.midY)) }
    glide(to: CGPoint(x: screen.frame.maxX + (rightIsShared ? 6 : -3), y: screen.frame.midY), steps: 20)
    pumpEvents(0.7)
    let previewAtRight = previewFrame()
    postModifier(down: false)
    pumpEvents(0.7)
    let afterRight = cgFrame(of: window)

    postMouseMove(to: cursorBefore, source: source)
    if let inputSource { TISSelectInputSource(inputSource) }
    pumpEvents(0.1)
    window.orderOut(nil)
    if rightIsShared { print("  （右端は隣の画面と接しているので、端を越えて入り込んだ位置で確かめた）") }

    check(previewAtTop.map { isClose($0, expectedFill.insetBy(dx: 5, dy: 5)) } == true,
          "上端へ寄せると、並ぶ範囲（最大化）が枠で表示される（枠: \(previewAtTop.map { "\($0)" } ?? "なし")）")
    check(isClose(afterTop, expectedFill), "そこで修飾キーを離すと、最大化される（\(afterTop) / 期待 \(expectedFill)）")
    check(previewAfterRelease == nil, "離したあとは、枠が消える")
    check(isClose(CGRect(origin: .zero, size: afterRegrab.size), CGRect(origin: .zero, size: start.size)),
          "つかみ直して動かすと、元の大きさ（\(Int(start.width))×\(Int(start.height))）に戻る（\(Int(afterRegrab.width))×\(Int(afterRegrab.height))）")
    check(previewAtRight.map { isClose($0, expectedRight.insetBy(dx: 5, dy: 5)) } == true,
          "右端へ寄せて少し止めると、並ぶ範囲（右半分）が枠で表示される（枠: \(previewAtRight.map { "\($0)" } ?? "なし")）")
    check(isClose(afterRight, expectedRight), "そこで修飾キーを離すと、右半分になる（\(afterRight) / 期待 \(expectedRight)）")
    print("\n\(checks) 件中 \(checks - failures) 件成功、\(failures) 件失敗")
    exit(failures == 0 ? 0 : 1)
}

if arguments.first == "--window-move-e2e", arguments.dropFirst().first == "raise" {
    // 起動中の InputHub 本体が、つかんだウィンドウ（ほかのアプリのもの）を手前に出すことを外から確かめる。
    // 「ウィンドウの移動」を ⌥ でオンにした InputHub が動いていること。
    //
    // カーソルの位置にテスト用のウィンドウを出し、その一部を別のプロセスの「覆い」のウィンドウで隠しておく。
    // 左⌥ を合成して押したままカーソルを少し動かすと、テスト用のウィンドウが覆いより手前に出るはず。
    guard AXIsProcessTrusted() else {
        print("SKIP: このプロセスにはアクセシビリティの許可がないため確認できません。")
        exit(0)
    }
    var waited = 0.0
    while CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 1.5 {
        Thread.sleep(forTimeInterval: 0.25)
        waited += 0.25
        if waited > 20 {
            print("SKIP: キー入力が続いているため、確認を見送りました。")
            exit(0)
        }
    }
    let origin = CGEvent(source: nil)?.location ?? .zero
    let inputSource = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
    let window = makeTestWindow(center: origin)
    pumpEvents(0.5)
    let start = topLeft(of: window)
    // ウィンドウの右側を覆う。カーソルのある中央付近は隠さない
    let cover = spawnCoverWindow(topLeft: CGPoint(x: start.x + 190, y: start.y + 40))
    pumpEvents(1.2)
    requireClickTarget(at: origin, windowNumber: window.windowNumber) { cover.terminate() }
    func targetIsInFront() -> Bool {
        (zOrder(ofWindowNumber: window.windowNumber) ?? 99) < (zOrder(ofWindowOwnedBy: cover.processIdentifier) ?? -1)
    }
    let inFrontBefore = targetIsInFront()
    let activeBefore = NSApp.isActive

    let source = CGEventSource(stateID: .hidSystemState)
    // 既定は左⌥。「--window-move-e2e raise control」なら左⌃ を押す
    let usesControl = arguments.dropFirst(2).first == "control"
    let modifierKey: CGKeyCode = usesControl ? 0x3B : 0x3A
    let modifierFlags: UInt64 = usesControl ? CGEventFlags.maskControl.rawValue | 0x01 : CGEventFlags.maskAlternate.rawValue | 0x20
    func postLeftOption(down: Bool) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: modifierKey, keyDown: true) else { return }
        event.type = .flagsChanged
        event.flags = CGEventFlags(rawValue: down ? modifierFlags | 0x100 : 0x100)
        event.post(tap: .cghidEventTap)
    }
    postLeftOption(down: true)
    pumpEvents(0.35)
    for step in 1...8 {
        postMouseMove(to: CGPoint(x: origin.x - CGFloat(step) * 4, y: origin.y + CGFloat(step) * 3), source: source)
        pumpEvents(0.025)
    }
    pumpEvents(0.6)
    let inFrontAfter = targetIsInFront()
    let activeAfter = NSApp.isActive
    let moved = topLeft(of: window)

    // 修飾キーを離す（ここまでに失敗があっても必ず実行する）
    postLeftOption(down: false)
    pumpEvents(0.5)
    postMouseMove(to: origin, source: source)
    if let inputSource { TISSelectInputSource(inputSource) }
    cover.terminate()
    window.orderOut(nil)

    let dx = moved.x - start.x, dy = moved.y - start.y
    check(!inFrontBefore, "（準備）別のアプリのウィンドウが、テスト用のウィンドウの手前に重なっている")
    check(inFrontAfter, "つかんだウィンドウが、重なっていたウィンドウより手前に出る")
    check(!activeBefore && activeAfter, "つかんだウィンドウのアプリが前面になる（前: \(activeBefore) → 後: \(activeAfter)）")
    check((-32 ... -16).contains(dx) && (12...24).contains(dy), "手前に出たうえで、カーソルに付いて動く（動いた量: \(dx), \(dy)）")
    print("\n\(checks) 件中 \(checks - failures) 件成功、\(failures) 件失敗")
    exit(failures == 0 ? 0 : 1)
}

if arguments.first == "--window-move-e2e", arguments.dropFirst().first == "own-window" {
    // 起動中の InputHub 本体が、InputHub 自身のウィンドウを動かしても固まらないことを外から確かめる。
    // 「ウィンドウの移動」を ⌥ でオンにし、設定のウィンドウを開いた InputHub が動いていること。
    //
    // この確認は数秒のあいだ利用者の画面に触れる: カーソルを InputHub のウィンドウの上へ動かし、
    // 左⌥ を合成して押したままカーソルを小さく動かして、最後に元の位置へ戻す。
    guard AXIsProcessTrusted() else {
        print("SKIP: このプロセスにはアクセシビリティの許可がないため確認できません。")
        exit(0)
    }
    guard let application = NSRunningApplication.runningApplications(withBundleIdentifier: "local.inputhub").first else {
        print("SKIP: InputHub が起動していません。")
        exit(0)
    }
    let pid = application.processIdentifier
    func inputHubWindow() -> (number: Int, bounds: CGRect)? {
        for info in onScreenWindows() {
            // 確認用に「手前の層」に出している場合もあるので、Dock より下の層ならよい
            guard (info[kCGWindowOwnerPID as String] as? Int32) == pid,
                  (info[kCGWindowLayer as String] as? Int ?? 99) < 20,
                  let number = info[kCGWindowNumber as String] as? Int,
                  let value = info[kCGWindowBounds as String],
                  let bounds = CGRect(dictionaryRepresentation: value as! CFDictionary),
                  bounds.width > 300 else { continue }
            return (number, bounds)
        }
        return nil
    }
    /// InputHub のメインスレッドが応答するか（アクセシビリティ API の問い合わせはメインスレッドが処理する）
    func isResponsive() -> Bool {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 1.5)
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success
    }
    guard let found = inputHubWindow() else {
        print("SKIP: InputHub のウィンドウが開いていません。")
        exit(0)
    }
    let before = found.bounds
    // InputHub のウィンドウの右上あたりを、別のプロセスのウィンドウで覆っておく（つかむと手前に出ることを見るため）
    let cover = spawnCoverWindow(topLeft: CGPoint(x: before.maxX - 260, y: before.minY + 70))
    Thread.sleep(forTimeInterval: 1.2)
    let coverWasInFront = (zOrder(ofWindowOwnedBy: cover.processIdentifier) ?? 99) < (zOrder(ofWindowNumber: found.number) ?? -1)
    var waited = 0.0
    while CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 1.5 {
        Thread.sleep(forTimeInterval: 0.25)
        waited += 0.25
        if waited > 20 {
            print("SKIP: キー入力が続いているため、確認を見送りました。")
            exit(0)
        }
    }

    let origin = CGEvent(source: nil)?.location ?? .zero
    let inputSource = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
    let source = CGEventSource(stateID: .hidSystemState)
    func postLeftOption(down: Bool) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0x3A, keyDown: true) else { return }
        event.type = .flagsChanged
        event.flags = CGEventFlags(rawValue: down ? CGEventFlags.maskAlternate.rawValue | 0x20 | 0x100 : 0x100)
        event.post(tap: .cghidEventTap)
    }

    let center = CGPoint(x: before.midX, y: before.midY)
    requireClickTarget(at: center, pid: pid) { cover.terminate() }
    postMouseMove(to: center, source: source)
    Thread.sleep(forTimeInterval: 0.3)
    let aliveBefore = isResponsive()

    postLeftOption(down: true)
    Thread.sleep(forTimeInterval: 0.35)
    // ウィンドウの上で円を描きながら、全体として右下へ少しずつ流れる
    for step in 0..<220 {
        let angle = Double(step) / 12
        postMouseMove(to: CGPoint(
            x: center.x + 30 * cos(angle) - 30 + Double(step) * 0.2,
            y: center.y + 30 * sin(angle) + Double(step) * 0.15
        ), source: source)
        Thread.sleep(forTimeInterval: 0.008)
    }
    Thread.sleep(forTimeInterval: 0.2)
    let during = inputHubWindow()?.bounds
    let aliveWhileHeld = isResponsive()
    let raisedAboveCover = (zOrder(ofWindowNumber: found.number) ?? 99) < (zOrder(ofWindowOwnedBy: cover.processIdentifier) ?? -1)

    // 修飾キーを離す（ここまでに失敗があっても必ず実行する）
    postLeftOption(down: false)
    Thread.sleep(forTimeInterval: 0.6)
    let after = inputHubWindow()?.bounds
    let aliveAfter = isResponsive()
    postMouseMove(to: origin, source: source)
    if let inputSource { TISSelectInputSource(inputSource) }
    cover.terminate()
    Thread.sleep(forTimeInterval: 0.1)

    check(aliveBefore, "（準備）InputHub が応答している")
    check(aliveWhileHeld, "⌥ を押したまま InputHub 自身のウィンドウの上でカーソルを動かしても、InputHub は応答し続ける")
    if let during {
        let dx = during.minX - before.minX, dy = during.minY - before.minY
        check(abs(dx) + abs(dy) > 20, "InputHub 自身のウィンドウが、カーソルに付いて動く（動いた量: \(dx), \(dy)）")
    } else {
        check(false, "InputHub のウィンドウの位置を読める")
    }
    check(aliveAfter, "⌥ を離したあとも、InputHub は応答している")
    check(after == during, "⌥ を離したあとは、ウィンドウは動かない")
    check(coverWasInFront, "（準備）別のアプリのウィンドウが、InputHub のウィンドウの手前に重なっている")
    check(raisedAboveCover, "つかんだ InputHub のウィンドウが、重なっていたウィンドウより手前に出る")
    print("\n\(checks) 件中 \(checks - failures) 件成功、\(failures) 件失敗")
    exit(failures == 0 ? 0 : 1)
}

if arguments.first == "--window-move-e2e" {
    // 起動中の InputHub 本体を外から確かめる。「ウィンドウの移動」を 右⌃ + 右⇧ でオンにした InputHub が
    // 動いていれば、その 2 つを押したままカーソルを動かすと、カーソルの下のウィンドウが付いてくる。
    //
    // この確認は数秒のあいだ利用者の画面に触れる: カーソルの位置にテスト用の小さなウィンドウを出し、
    // 右⌃ と 右⇧ を合成して押し、カーソルを 50 ポイントほど動かして、最後に元の位置へ戻す。
    guard AXIsProcessTrusted() else {
        print("SKIP: このプロセスにはアクセシビリティの許可がないため確認できません。")
        exit(0)
    }
    // 利用者がキーを打っている最中は、合成した修飾キーが混ざらないように待つ
    var waited = 0.0
    while CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 1.5 {
        Thread.sleep(forTimeInterval: 0.25)
        waited += 0.25
        if waited > 20 {
            print("SKIP: キー入力が続いているため、確認を見送りました。")
            exit(0)
        }
    }

    // 「--window-move-e2e left-option」は、左⌥ だけでオンにした InputHub を相手にする。
    // 左⌥ の単押し → 英数 のルールがある設定で、ウィンドウを動かした回には英数が送られないことも確かめる。
    let usesLeftOption = arguments.dropFirst().first == "left-option"
    let leftOptionKey: (keyCode: CGKeyCode, bits: UInt64) = (0x3A, CGEventFlags.maskAlternate.rawValue | 0x20)
    let rightControlKey: (keyCode: CGKeyCode, bits: UInt64) = (0x3E, CGEventFlags.maskControl.rawValue | 0x2000)
    let rightShiftKey: (keyCode: CGKeyCode, bits: UInt64) = (0x3C, CGEventFlags.maskShift.rawValue | 0x04)
    let keys = usesLeftOption ? [leftOptionKey] : [rightControlKey, rightShiftKey]
    let expected: Modifiers = usesLeftOption ? [.option] : [.control, .shift]
    let label = usesLeftOption ? "左⌥" : "右⌃ + 右⇧"

    let origin = CGEvent(source: nil)?.location ?? .zero
    let window = makeTestWindow(center: origin)
    pump(0.5)
    let start = topLeft(of: window)
    requireClickTarget(at: origin, windowNumber: window.windowNumber)

    let source = CGEventSource(stateID: .hidSystemState)
    let noncoalesced: UInt64 = 0x100
    func postModifier(_ keyCode: CGKeyCode, flags: UInt64) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true) else { return }
        event.type = .flagsChanged
        event.flags = CGEventFlags(rawValue: flags)
        event.post(tap: .cghidEventTap)
    }
    func pressModifiers() {
        var flags = noncoalesced
        for key in keys {
            flags |= key.bits
            postModifier(key.keyCode, flags: flags)
        }
    }
    func releaseModifiers() {
        var flags = keys.reduce(noncoalesced) { $0 | $1.bits }
        for key in keys.reversed() {
            flags &= ~key.bits
            postModifier(key.keyCode, flags: flags)
        }
    }
    func moveCursor(to point: CGPoint) {
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }

    // InputHub が送る 英数（単押しのルールの出力）を数える。入力ソースは最後に元へ戻す
    final class EisuCounter { var count = 0 }
    let eisu = EisuCounter()
    let inputSource = usesLeftOption ? TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() : nil
    var eisuAfterTap: Int?
    if usesLeftOption {
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            if let refcon, type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 0x66,
               event.getIntegerValueField(.eventSourceUserData) == EventPoster.marker {
                Unmanaged<EisuCounter>.fromOpaque(refcon).takeUnretainedValue().count += 1
            }
            return Unmanaged.passUnretained(event)
        }
        if let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: CGEventMask(1) << CGEventMask(CGEventType.keyDown.rawValue), callback: callback,
            userInfo: Unmanaged.passUnretained(eisu).toOpaque()
        ) {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0), .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            pump(0.2)
            // 対照: 短く押して離しただけなら、単押しのルールが働いて英数が送られる
            pressModifiers()
            pump(0.06)
            releaseModifiers()
            pump(0.5)
            eisuAfterTap = eisu.count
        }
    }

    pressModifiers()
    pump(0.35)
    let seenByPoll = Modifiers(cgFlags: CGEventSource.flagsState(.combinedSessionState)).withoutSides
    for step in 1...8 {
        moveCursor(to: CGPoint(x: origin.x + CGFloat(step) * 6, y: origin.y + CGFloat(step) * 4))
        pump(0.025)
    }
    pump(0.25)
    let during = topLeft(of: window)

    // 修飾キーを離す（ここまでに失敗があっても必ず実行する）
    releaseModifiers()
    pump(usesLeftOption ? 0.5 : 0.15)
    let eisuAfterMove = eisu.count
    moveCursor(to: CGPoint(x: origin.x + 70, y: origin.y + 50))
    pump(0.2)
    let after = topLeft(of: window)
    moveCursor(to: origin)
    pump(0.1)
    if let inputSource { TISSelectInputSource(inputSource) }
    window.orderOut(nil)

    let dx = during.x - start.x, dy = during.y - start.y
    check(seenByPoll == expected, "合成した修飾キーが、システムの状態として読める（\(seenByPoll.symbols.joined())）")
    check((24...48).contains(dx) && (16...32).contains(dy),
          "InputHub 本体が、\(label) とカーソルの移動でウィンドウを動かす（動いた量: \(dx), \(dy)）")
    check(after == during, "修飾キーを離したあとは、カーソルが動いてもウィンドウは動かない（\(during) → \(after)）")
    if usesLeftOption {
        check(eisuAfterTap == 1, "対照: 左⌥ を短く押して離すと、InputHub 本体が英数を送る（送られた数: \(eisuAfterTap.map(String.init) ?? "観測できず")）")
        check(eisuAfterMove == eisuAfterTap, "左⌥ を押したままウィンドウを動かした回は、英数を送らない（増えた数: \(eisuAfterMove - (eisuAfterTap ?? 0))）")
    }
    print("\n\(checks) 件中 \(checks - failures) 件成功、\(failures) 件失敗")
    exit(failures == 0 ? 0 : 1)
}

// MARK: - ロジックのテスト

let keyW = 0x0D, keyT = 0x11, keyLeft = 0x7B, keyF11 = 0x67, keyF12 = 0x6F, keyF19 = 0x50, key5 = 0x17
let chrome = "com.google.Chrome"
let brave = "com.brave.Browser"

section("設定ファイルの読み書き")
do {
    let rules = [
        Rule(note: "閉じる", input: .mouseButton(6), action: .shortcut(keyW, .command)),
        Rule(note: "閉じたタブを開く", input: .mouseButton(4), action: .shortcut(keyT, [.shift, .command]),
             appBundleIDs: [chrome, brave]),
        Rule(sourceKeys: ["hid:046d:c539"], input: .key(key5), action: .block),
    ]
    let config = Config(rules: rules, aliases: ["hid:046d:c539": "G604"])
    let data = try config.encoded()
    let decoded = try Config.decode(from: data)
    check(decoded == config, "保存して読み直すと同じ内容になる")

    let partial = """
    {"rules":[
      {"input":{"kind":"mouseButton","code":8},"action":{"kind":"shortcut","keyCode":123,"modifiers":8}},
      {"input":{"kind":"mouseButton","code":9},"action":{"kind":"未来の種類"}},
      {"input":{"kind":"key","code":80},"action":{"kind":"block"}}
    ]}
    """
    let lenient = try Config.decode(from: Data(partial.utf8))
    check(lenient.rules.count == 2, "読めないルールが 1 件あっても残りは読み込む")
    check(lenient.rules.first?.isEnabled == true && lenient.rules.first?.sourceKeys.isEmpty == true,
          "省略された項目は既定値になる")
    check(lenient.rules.first?.action == .shortcut(keyLeft, .command), "修飾キーの数値表現（8 = ⌘）を読める")
} catch {
    check(false, "設定の読み書きで例外: \(error)")
}

section("ルールの照合と優先順位")
do {
    let global = Rule(note: "global", input: .mouseButton(4), action: .block)
    let app = Rule(note: "app", input: .mouseButton(4), action: .shortcut(keyT, [.shift, .command]), appBundleIDs: [chrome, brave])
    let device = Rule(note: "device", sourceKeys: ["hid:046d:c539"], input: .key(key5), action: .shortcut(keyW, .command))
    let anyDevice = Rule(note: "any", input: .key(key5), action: .block)
    let shifted = Rule(note: "shift", input: .mouseButton(6), modifiers: .shift, action: .shortcut(keyT, .command))
    let plain = Rule(note: "plain", input: .mouseButton(6), action: .shortcut(keyW, .command))
    let disabled = Rule(isEnabled: false, note: "off", input: .mouseButton(9), action: .block)
    let index = RuleIndex(rules: [global, app, device, anyDevice, shifted, plain, disabled])

    func note(_ input: Input, _ mods: Modifiers = [], source: String? = nil, app: String? = nil) -> String? {
        index.match(input: input, modifiers: mods, sourceKey: source, appBundleID: app)?.note
    }
    check(note(.mouseButton(4), app: chrome) == "app", "アプリ限定のルールが共通ルールより優先される")
    check(note(.mouseButton(4), app: "com.apple.finder") == "global", "対象外のアプリでは共通ルールが使われる")
    check(note(.key(key5), source: "hid:046d:c539") == "device", "デバイス限定のルールが優先される")
    check(note(.key(key5), source: "hid:04fe:0021") == "any", "別のデバイスからの同じキーはデバイス限定ルールに当たらない")
    check(note(.key(key5), source: nil) == "any", "入力元が不明ならデバイス限定ルールには当たらない")
    check(note(.mouseButton(6), .shift) == "shift", "修飾キー付きのルールが優先される")
    check(note(.mouseButton(6), .option) == "plain", "ルールに無い修飾キーを押していても一致する")
    check(note(.mouseButton(9)) == nil, "オフにしたルールは一致しない")
    check(note(.mouseButton(7)) == nil, "ルールの無い入力は一致しない")
    check(index.needsSource(for: .key(key5)) && !index.needsSource(for: .mouseButton(6)),
          "デバイス判定が必要な入力だけを見分けられる")
}

section("キーの名前とフラグ")
do {
    check(KeyCodes.name(for: keyF11) == "F11" && KeyCodes.name(for: keyLeft) == "←", "特殊キーの名前")
    check(KeyCodes.name(for: keyW) == "W", "文字キーの名前（現在の配列: \(KeyCodes.name(for: keyW))）")
    check(Input.mouseButton(6).displayName == "ボタン 6" && Input.mouseButton(2).displayName == "中ボタン", "マウスボタンの名前")
    check(Action.shortcut(keyT, [.shift, .command]).displayString == "⇧⌘T", "ショートカットの表示（\(Action.shortcut(keyT, [.shift, .command]).displayString)）")
    let f11 = KeyCodes.eventFlags(keyCode: keyF11, modifiers: [])
    check(f11.contains(.maskSecondaryFn) && !f11.contains(.maskCommand), "F11 には fn フラグが付く（デスクトップ表示のホットキーに必要）")
    let closeTab = KeyCodes.eventFlags(keyCode: keyW, modifiers: .command)
    check(closeTab.contains(.maskCommand) && !closeTab.contains(.maskSecondaryFn) && !closeTab.contains(.maskShift), "⌘W のフラグ")
    let back = KeyCodes.eventFlags(keyCode: keyLeft, modifiers: .command)
    check(back.contains([.maskCommand, .maskSecondaryFn, .maskNumericPad]), "⌘← には矢印キー用のフラグも付く")
    check(Modifiers(cgFlags: [.maskShift, .maskCommand, .maskNumericPad]) == [.shift, .command], "イベントのフラグから修飾キーを読める")
}

section("エンジン（合成イベントを直接流す。実際の入力は送らない）")
do {
    struct Posted { let keyCode: Int; let down: Bool; let flags: CGEventFlags; let marked: Bool; let isRepeat: Bool }
    var posted: [Posted] = []
    let poster = EventPoster()
    poster.sink = { event in
        posted.append(Posted(
            keyCode: Int(event.getIntegerValueField(.keyboardEventKeycode)),
            down: event.type == .keyDown,
            flags: event.flags,
            marked: event.getIntegerValueField(.eventSourceUserData) == EventPoster.marker,
            isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        ))
    }
    let engine = RemapEngine(poster: poster)
    var fired: [UUID] = []
    engine.onRuleFired = { fired.append($0) }

    func mouse(_ type: CGEventType, _ button: Int, flags: CGEventFlags = []) -> CGEvent {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .center)!
        event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
        event.flags = flags
        return event
    }
    func key(_ code: Int, down: Bool, flags: CGEventFlags = [], isRepeat: Bool = false) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)!
        event.flags = flags
        if isRepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        return event
    }

    let close = Rule(note: "閉じる", input: .mouseButton(6), action: .shortcut(keyW, .command))
    let desktop = Rule(note: "デスクトップ", input: .mouseButton(11), action: .shortcut(keyF11))
    let reopen = Rule(note: "閉じたタブ", input: .mouseButton(4), action: .shortcut(keyT, [.shift, .command]), appBundleIDs: [chrome, brave])
    let devtools = Rule(note: "DevTools", input: .mouseButton(10), action: .shortcut(keyF12), appBundleIDs: [chrome, brave])
    let blockKey = Rule(note: "無効化", input: .key(keyF19), action: .block)
    engine.update(rules: [close, desktop, reopen, devtools, blockKey], enabled: true)
    engine.setFrontApp("com.apple.finder")

    // ボタン 6 → ⌘W
    check(engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, 6)), "ボタン 6 の押下を握りつぶす")
    check(posted.count == 1 && posted[0].keyCode == keyW && posted[0].down && posted[0].flags.contains(.maskCommand) && posted[0].marked,
          "⌘W の押下を目印付きで送る")
    let drag = mouse(.otherMouseDragged, 6)
    check(!engine.process(type: .otherMouseDragged, event: drag) && drag.type == .mouseMoved, "押したままのドラッグはマウス移動に変える")
    check(engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, 6)), "ボタン 6 を離すイベントも握りつぶす")
    check(posted.count == 2 && posted[1].keyCode == keyW && !posted[1].down, "⌘W を離すイベントを送る")
    check(fired == [close.id], "発火したルールを通知する")

    // ルールの無いボタン
    posted.removeAll()
    check(!engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, 7)) && posted.isEmpty, "ルールの無いボタン 7 はそのまま通す")
    check(!engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, 7)), "ボタン 7 を離すイベントも通す")

    // アプリ限定
    check(!engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, 4)), "Finder ではボタン 4 を通す")
    _ = engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, 4))
    engine.setFrontApp(brave)
    check(engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, 4)), "Brave ではボタン 4 を置き換える")
    check(posted.last?.keyCode == keyT && posted.last?.flags.contains([.maskShift, .maskCommand]) == true, "⇧⌘T を送る")
    _ = engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, 4))

    // 押している間にアプリが切り替わっても、離すイベントは正しく対応させる
    posted.removeAll()
    _ = engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, 10))
    engine.setFrontApp("com.apple.finder")
    check(engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, 10)) && posted.count == 2 && posted[1].keyCode == keyF12 && !posted[1].down,
          "押下中にアプリが切り替わっても F12 を離す")

    // F11（fn フラグ）
    posted.removeAll()
    _ = engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, 11))
    _ = engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, 11))
    check(posted.count == 2 && posted[0].keyCode == keyF11 && posted[0].flags.contains(.maskSecondaryFn), "ボタン 11 → F11（fn フラグ付き）")

    // キーの無効化とハードウェアリピート
    posted.removeAll()
    check(engine.process(type: .keyDown, event: key(keyF19, down: true)), "無効化ルールのキーを握りつぶす")
    check(engine.process(type: .keyDown, event: key(keyF19, down: true, isRepeat: true)), "押しっぱなしのリピートも握りつぶす")
    check(engine.process(type: .keyUp, event: key(keyF19, down: false)) && posted.isEmpty, "離すイベントも握りつぶし、何も送らない")
    check(!engine.process(type: .keyDown, event: key(keyW, down: true)), "ルールの無いキーは通す")
    _ = engine.process(type: .keyUp, event: key(keyW, down: false))

    // 自分が送ったイベントは処理しない
    let own = mouse(.otherMouseDown, 6)
    own.setIntegerValueField(.eventSourceUserData, value: EventPoster.marker)
    check(!engine.process(type: .otherMouseDown, event: own), "InputHub 自身が送ったイベントは再処理しない")

    // 全体オフ
    engine.update(rules: [close], enabled: false)
    check(!engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, 6)), "全体をオフにすると通す")
    _ = engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, 6))
    engine.update(rules: [close, desktop, reopen, devtools, blockKey], enabled: true)

    // 記録モード
    var captured: [CapturedInput] = []
    engine.beginCapture(.trigger) { captured.append($0) }
    check(engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, 8, flags: .maskShift)), "記録中は入力を握りつぶす")
    check(captured.count == 1 && captured[0].input == .mouseButton(8) && captured[0].modifiers == .shift, "記録した入力と修飾キーを知らせる")
    check(engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, 8)), "記録した入力を離すイベントも握りつぶす")
    check(!engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, 8)), "記録は 1 回で終わる")
    _ = engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, 8))

    engine.beginCapture(.shortcut) { captured.append($0) }
    check(!engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, 7)), "ショートカットの記録中、マウスボタンは対象外")
    _ = engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, 7))
    check(engine.process(type: .keyDown, event: key(keyW, down: true, flags: .maskCommand)), "ショートカットの記録でキーを握りつぶす")
    check(captured.last?.input == .key(keyW) && captured.last?.modifiers == .command, "⌘W を記録する")
    _ = engine.process(type: .keyUp, event: key(keyW, down: false))

    // モニタ
    var entries: [MonitorEntry] = []
    engine.setMonitor { entries.append($0) }
    _ = engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, 6))
    _ = engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, 6))
    _ = engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, 7))
    _ = engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, 7))
    engine.setMonitor(nil)
    check(entries.count == 2, "モニタには押下だけが記録される")
    check(entries.first?.outcome == .remapped(ruleID: close.id, action: close.action) && entries.last?.outcome == .passed,
          "モニタに結果（置き換え／通過）が記録される")

    // デバイス限定ルール（このプロセスが作った合成イベントの入力元で確認）
    let selfSource = SourceResolver().resolve(key(keyF19, down: true))
    print("  info  合成イベントの入力元: \(selfSource.name) [\(selfSource.key ?? "判定不可")]")
    if let selfKey = selfSource.key {
        let mine = Rule(sourceKeys: [selfKey], input: .key(key5), action: .shortcut(keyW, .command))
        let other = Rule(sourceKeys: ["hid:046d:c539"], input: .key(keyLeft), action: .block)
        engine.update(rules: [mine, other], enabled: true)
        posted.removeAll()
        check(engine.process(type: .keyDown, event: key(key5, down: true)), "入力元が一致するデバイス限定ルールは発火する")
        _ = engine.process(type: .keyUp, event: key(key5, down: false))
        check(!engine.process(type: .keyDown, event: key(keyLeft, down: true)), "入力元が違うデバイス限定ルールは発火しない")
        _ = engine.process(type: .keyUp, event: key(keyLeft, down: false))
    } else {
        print("  skip  合成イベントの入力元を判定できないため、デバイス限定ルールの実イベント確認は省略")
    }
}

section("修飾キーの左右と、キーの入れ替え")
do {
    let rightShift: CGEventFlags = [.maskShift, CGEventFlags(rawValue: 0x04)]
    check(Modifiers(cgFlags: rightShift) == [.shift, .rightShift], "イベントから左右を読み取れる")
    check(Modifiers(cgFlags: rightShift).withoutSides == .shift, "記録用には左右の区別を落とせる")
    let held: Modifiers = [.shift, .rightShift, .command, .leftCommand]
    check(held.passingThrough(required: .rightShift) == .command, "右⇧ を要求するルールでは、右⇧ を消費して ⌘ だけ引き継ぐ")
    check(([.shift, .leftShift, .rightShift] as Modifiers).passingThrough(required: .rightShift) == .shift,
          "左⇧ も押していれば ⇧ は引き継ぐ")
    check(([.shift, .leftShift] as Modifiers).passingThrough(required: .shift) == [], "左右を問わない指定は両側を消費する")
    check(([.rightShift] as Modifiers).symbols == ["右⇧"] && Input.modifierTap(0x37).displayName == "左⌘ 単押し",
          "左右指定と単押しの表示名（\(Input.modifierTap(0x37).displayName)）")
    check(KeyCodes.modifierIsDown(keyCode: 0x37, flags: [.maskCommand, CGEventFlags(rawValue: 0x08)]) == true
          && KeyCodes.modifierIsDown(keyCode: 0x37, flags: [.maskCommand, CGEventFlags(rawValue: 0x10)]) == false
          && KeyCodes.modifierIsDown(keyCode: 0x37, flags: []) == false
          && KeyCodes.modifierIsDown(keyCode: 0x0D, flags: .maskCommand) == nil,
          "修飾キーの押し離しを左右別に判定できる")

    check(HIDKey.keyboard(0x39).displayName == "Caps Lock" && HIDKey.keyboard(0xE3).displayName == "左⌘" && HIDKey.fn.displayName == "fn",
          "HID キーの名前")
    check(HIDKey.keyboard(0xE3).mappingValue == 0x7_0000_00E3 && HIDKey.fn.mappingValue == 0xFF_0000_0003, "macOS に渡す入れ替えの値")
    let hhkb = "hid:04fe:0021"
    var config = Config()
    config.keyMaps[Config.allKeyboards] = [KeySwap(from: .keyboard(0x39), to: .keyboard(0xE3))]
    config.keyMaps[hhkb] = [
        KeySwap(from: .keyboard(0xE3), to: .keyboard(0xE2)),
        KeySwap(from: .keyboard(0xE0), to: .keyboard(0xE3)),
    ]
    check(config.effectiveKeySwaps(for: hhkb).count == 3, "デバイス専用の入れ替えに、全キーボード共通の入れ替えが加わる")
    check(config.effectiveKeySwaps(for: "hid:1111:2222").map(\.to) == [.keyboard(0xE3)], "専用の指定が無いキーボードには共通の入れ替えだけがかかる")
    config.keyMaps[hhkb]?.append(KeySwap(from: .keyboard(0x39), to: .keyboard(0xE0)))
    check(config.effectiveKeySwaps(for: hhkb).filter { $0.from == .keyboard(0x39) }.map(\.to) == [.keyboard(0xE0)],
          "同じキーの指定は、デバイス専用のほうが優先される")
    config.rules = [Rule(input: .modifierTap(0x37), action: .shortcut(0x66)),
                    Rule(input: .key(0x29), modifiers: .rightShift, action: .shortcut(0x7B), repeats: true, passesModifiers: true)]
    if let data = try? config.encoded(), let decoded = try? Config.decode(from: data) {
        check(decoded == config, "新しい項目（入れ替え・単押し・左右指定）も保存して読み直せる")
    } else {
        check(false, "新しい項目の保存に失敗")
    }
}

section("エンジン（修飾キーの単押しと、左右を区別した組み合わせ）")
do {
    struct Posted { let keyCode: Int; let down: Bool; let flags: CGEventFlags; let isRepeat: Bool }
    var posted: [Posted] = []
    let poster = EventPoster()
    poster.sink = { event in
        posted.append(Posted(
            keyCode: Int(event.getIntegerValueField(.keyboardEventKeycode)),
            down: event.type == .keyDown,
            flags: event.flags,
            isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        ))
    }
    let engine = RemapEngine(poster: poster)
    let leftCommand = 0x37, rightCommand = 0x36, leftOption = 0x3A
    let eisu = 0x66, kana = 0x68, semicolon = 0x29, leftArrow = 0x7B, keyW = 0x0D
    let commandL: CGEventFlags = [.maskCommand, CGEventFlags(rawValue: 0x08)]
    let commandR: CGEventFlags = [.maskCommand, CGEventFlags(rawValue: 0x10)]
    let shiftL: CGEventFlags = [.maskShift, CGEventFlags(rawValue: 0x02)]
    let shiftR: CGEventFlags = [.maskShift, CGEventFlags(rawValue: 0x04)]

    func flags(_ keyCode: Int, _ value: CGEventFlags) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true)!
        event.type = .flagsChanged
        event.flags = value
        return event
    }
    func key(_ code: Int, down: Bool, flags: CGEventFlags = [], isRepeat: Bool = false) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)!
        event.flags = flags
        if isRepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        return event
    }
    func click() -> CGEvent {
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left)!
    }
    func tap(_ keyCode: Int, _ value: CGEventFlags) {
        _ = engine.process(type: .flagsChanged, event: flags(keyCode, value))
        _ = engine.process(type: .flagsChanged, event: flags(keyCode, []))
    }

    let toEisuL = Rule(note: "左⌘", input: .modifierTap(leftCommand), action: .shortcut(eisu))
    let toKana = Rule(note: "右⌘", input: .modifierTap(rightCommand), action: .shortcut(kana))
    let toEisuOpt = Rule(note: "左⌥", input: .modifierTap(leftOption), action: .shortcut(eisu))
    let arrow = Rule(note: "矢印", input: .key(semicolon), modifiers: .rightShift, action: .shortcut(leftArrow),
                     repeats: true, passesModifiers: true)
    engine.update(rules: [toEisuL, toKana, toEisuOpt, arrow], enabled: true)

    // 単押し
    check(!engine.process(type: .flagsChanged, event: flags(leftCommand, commandL)) && posted.isEmpty, "修飾キーを押しただけでは何も送らず、イベントも通す")
    check(!engine.process(type: .flagsChanged, event: flags(leftCommand, [])), "修飾キーを離すイベントも通す")
    check(posted.count == 2 && posted[0].keyCode == eisu && posted[0].down && !posted[1].down
          && !posted[0].flags.contains(.maskCommand), "左⌘ を単独で押して離すと 英数 を送る")
    posted.removeAll()
    tap(rightCommand, commandR)
    check(posted.map(\.keyCode) == [kana, kana], "右⌘ の単押しは かな")
    posted.removeAll()
    tap(leftOption, [.maskAlternate, CGEventFlags(rawValue: 0x20)])
    check(posted.map(\.keyCode) == [eisu, eisu], "左⌥ の単押しは 英数")

    // 単押しにならない操作
    posted.removeAll()
    _ = engine.process(type: .flagsChanged, event: flags(leftCommand, commandL))
    check(!engine.process(type: .keyDown, event: key(keyW, down: true, flags: commandL)), "⌘W はそのまま通す")
    _ = engine.process(type: .keyUp, event: key(keyW, down: false, flags: commandL))
    _ = engine.process(type: .flagsChanged, event: flags(leftCommand, []))
    check(posted.isEmpty, "⌘ を押しながら別のキーを押した場合は、英数を送らない")
    _ = engine.process(type: .flagsChanged, event: flags(leftCommand, commandL))
    _ = engine.process(type: .leftMouseDown, event: click())
    _ = engine.process(type: .flagsChanged, event: flags(leftCommand, []))
    check(posted.isEmpty, "⌘ を押しながらクリックした場合も送らない")
    _ = engine.process(type: .flagsChanged, event: flags(leftCommand, commandL))
    _ = engine.process(type: .flagsChanged, event: flags(0x38, [.maskCommand, .maskShift, CGEventFlags(rawValue: 0x08 | 0x02)]))
    _ = engine.process(type: .flagsChanged, event: flags(0x38, commandL))
    _ = engine.process(type: .flagsChanged, event: flags(leftCommand, []))
    check(posted.isEmpty, "⌘ を押しながら ⇧ を押した場合も送らない")

    // 右⇧ + ; → ←
    posted.removeAll()
    check(engine.process(type: .keyDown, event: key(semicolon, down: true, flags: shiftR)), "右⇧ + ; を握りつぶす")
    check(posted.count == 1 && posted[0].keyCode == leftArrow && !posted[0].flags.contains(.maskShift)
          && posted[0].flags.contains(.maskSecondaryFn), "← を ⇧ なしで送る")
    check(engine.process(type: .keyDown, event: key(semicolon, down: true, flags: shiftR, isRepeat: true))
          && posted.count == 2 && posted[1].keyCode == leftArrow && posted[1].isRepeat, "押しっぱなしのリピートも ← として送る")
    check(engine.process(type: .keyUp, event: key(semicolon, down: false, flags: shiftR))
          && posted.count == 3 && !posted[2].down, "離したら ← も離す")

    posted.removeAll()
    let withCommand: CGEventFlags = [.maskShift, .maskCommand, CGEventFlags(rawValue: 0x04 | 0x08)]
    _ = engine.process(type: .keyDown, event: key(semicolon, down: true, flags: withCommand))
    check(posted.first?.flags.contains(.maskCommand) == true && posted.first?.flags.contains(.maskShift) == false,
          "⌘ も押していれば ⌘← になる（右⇧ だけ消費）")
    _ = engine.process(type: .keyUp, event: key(semicolon, down: false, flags: withCommand))

    posted.removeAll()
    let bothShifts: CGEventFlags = [.maskShift, CGEventFlags(rawValue: 0x02 | 0x04)]
    _ = engine.process(type: .keyDown, event: key(semicolon, down: true, flags: bothShifts))
    check(posted.first?.flags.contains(.maskShift) == true, "左⇧ も押していれば ⇧← になる（選択しながら移動）")
    _ = engine.process(type: .keyUp, event: key(semicolon, down: false, flags: bothShifts))

    posted.removeAll()
    check(!engine.process(type: .keyDown, event: key(semicolon, down: true, flags: shiftL)) && posted.isEmpty,
          "左⇧ + ; は置き換えない（: が入力される）")
    _ = engine.process(type: .keyUp, event: key(semicolon, down: false, flags: shiftL))
    check(!engine.process(type: .keyDown, event: key(semicolon, down: true)) && posted.isEmpty, "; だけも置き換えない")
    _ = engine.process(type: .keyUp, event: key(semicolon, down: false))

    // ほかのアプリが単押しを担当している間の一時停止
    posted.removeAll()
    engine.setModifierTapsSuppressed(true)
    tap(leftCommand, commandL)
    check(posted.isEmpty, "単押しを止めている間は 英数 を送らない")
    _ = engine.process(type: .keyDown, event: key(semicolon, down: true, flags: shiftR))
    _ = engine.process(type: .keyUp, event: key(semicolon, down: false, flags: shiftR))
    check(posted.map(\.keyCode) == [leftArrow, leftArrow], "単押しを止めていても、ほかのルールは働く")
    engine.setModifierTapsSuppressed(false)
    posted.removeAll()
    tap(leftCommand, commandL)
    check(posted.map(\.keyCode) == [eisu, eisu], "再開すると単押しが働く")
    posted.removeAll()

    // 記録
    var captured: [CapturedInput] = []
    engine.beginCapture(.trigger) { captured.append($0) }
    tap(rightCommand, commandR)
    check(captured.last?.input == .modifierTap(rightCommand) && posted.isEmpty, "記録中の単押しは、ルールを発火させずに取り込む")
    engine.beginCapture(.trigger) { captured.append($0) }
    _ = engine.process(type: .keyDown, event: key(semicolon, down: true, flags: shiftR))
    _ = engine.process(type: .keyUp, event: key(semicolon, down: false, flags: shiftR))
    check(captured.last?.input == .key(semicolon) && captured.last?.modifiers == .shift, "記録した修飾キーは左右を問わない指定になる")
}

section("ウィンドウの移動（設定と、修飾キーの一致）")
do {
    let old = try Config.decode(from: Data(#"{"rules":[]}"#.utf8))
    check(old.windowMove == WindowMoveSettings() && !old.windowMove.isActive, "項目が無い設定ファイルでは、ウィンドウの移動はオフ")
    let config = Config(windowMove: WindowMoveSettings(isEnabled: true, modifiers: [.rightOption, .command]))
    let reloaded = try Config.decode(from: config.encoded())
    check(reloaded == config, "ウィンドウの移動の設定も、保存して読み直すと同じ内容になる")
    let broken = try Config.decode(from: Data(#"{"windowMove":{"modifiers":"⌥"},"rules":[]}"#.utf8))
    check(broken.windowMove == WindowMoveSettings(), "ウィンドウの移動の設定が壊れていても、ほかは読み込む")
    check(!WindowMoveSettings(isEnabled: true, modifiers: []).isActive, "修飾キーが未選択なら、オンでも働かない")
    let withoutRaise = try Config.decode(from: Data(#"{"windowMove":{"isEnabled":true,"modifiers":2}}"#.utf8))
    check(withoutRaise.windowMove.raisesWindow, "「手前に出す」の項目が無い設定ファイルでは、手前に出す")
    let noRaise = Config(windowMove: WindowMoveSettings(isEnabled: true, modifiers: [.option], raisesWindow: false))
    let noRaiseReloaded = try Config.decode(from: noRaise.encoded())
    check(noRaiseReloaded.windowMove.raisesWindow == false, "「手前に出さない」設定も、保存して読み直すと同じ内容になる")
    check(withoutRaise.windowMove.snapsToEdges, "「端に寄せて並べる」の項目が無い設定ファイルでは、並べる")
    let noSnap = Config(windowMove: WindowMoveSettings(isEnabled: true, modifiers: [.option], snapsToEdges: false))
    let noSnapReloaded = try Config.decode(from: noSnap.encoded())
    check(noSnapReloaded.windowMove.snapsToEdges == false, "「端に寄せて並べない」設定も、保存して読み直すと同じ内容になる")

    let controlL: CGEventFlags = [.maskControl, CGEventFlags(rawValue: 0x01)]
    let optionL: CGEventFlags = [.maskAlternate, CGEventFlags(rawValue: 0x20)]
    let optionR: CGEventFlags = [.maskAlternate, CGEventFlags(rawValue: 0x40)]
    let shiftL: CGEventFlags = [.maskShift, CGEventFlags(rawValue: 0x02)]
    func held(_ flags: CGEventFlags) -> Modifiers { Modifiers(cgFlags: flags) }
    check(held(controlL.union(optionL)).matchesExactly([.control, .option]), "⌃⌥ を押していれば、⌃⌥ の指定に一致する")
    check(held(controlL.union(optionR)).matchesExactly([.control, .option]), "左右を問わない指定は、右⌥ でも一致する")
    check(!held(controlL).matchesExactly([.control, .option]), "⌃ だけでは一致しない")
    check(!held(controlL.union(optionL).union(shiftL)).matchesExactly([.control, .option]), "指定に無い ⇧ も押していると一致しない")
    check(held(optionR).matchesExactly([.rightOption]) && !held(optionL).matchesExactly([.rightOption]),
          "右⌥ だけの指定は、左⌥ では一致しない")
    check(!held(optionL.union(optionR)).matchesExactly([.rightOption]), "右⌥ だけの指定は、左右の ⌥ を両方押していると一致しない")
    check(!held(controlL).matchesExactly([]) && !held([]).matchesExactly([.control]), "指定が空、または何も押していなければ一致しない")
    check(KeyCodes.heldModifiers(forModifierKey: 0x3A)?.matchesExactly([.option]) == true
          && KeyCodes.heldModifiers(forModifierKey: 0x3A)?.matchesExactly([.rightOption]) == false
          && KeyCodes.heldModifiers(forModifierKey: 0x3F) == nil, "修飾キー 1 つだけを押した状態を、キーコードから作れる")
} catch {
    check(false, "ウィンドウの移動の設定で例外: \(error)")
}

section("ウィンドウの移動（動かし始めと終わりの判断）")
do {
    let heldBoth: Modifiers = [.control, .leftControl, .option, .leftOption]
    let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
    func makeLogic(_ modifiers: Modifiers = [.control, .option], enabled: Bool = true) -> WindowMoveLogic {
        var logic = WindowMoveLogic()
        logic.update(settings: WindowMoveSettings(isEnabled: enabled, modifiers: modifiers))
        return logic
    }
    func at(_ time: TimeInterval, _ x: CGFloat, _ y: CGFloat, held: Modifiers? = nil, button: Bool = false) -> WindowMoveLogic.Sample {
        WindowMoveLogic.Sample(time: time, cursor: CGPoint(x: x, y: y), heldModifiers: held, mouseButtonDown: button)
    }
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
    /// 修飾キーを押し、待ち時間のあとカーソルを動かして、ウィンドウをつかんだ状態にする
    func grab(_ logic: inout WindowMoveLogic, _ locator: WindowLocator, from time: TimeInterval = 0) -> Bool {
        logic.modifiersChanged(heldBoth, time: time, cursor: point(100, 100))
        _ = logic.poll(at(time + 0.2, 100, 100), locator: locator)
        return logic.poll(at(time + 0.21, 110, 100), locator: locator)
    }

    // 基本の流れ
    var window = FakeWindow(at: point(50, 60))
    var locator = FakeLocator([(bounds, window)])
    var logic = makeLogic()
    logic.modifiersChanged(heldBoth, time: 0, cursor: point(100, 100))
    check(logic.isEngaged && !logic.isMoving, "修飾キーが一致したら、カーソルを見張り始める")
    check(!logic.poll(at(0.05, 130, 100), locator: locator) && window.moves.isEmpty && locator.lookups.isEmpty,
          "押してすぐ（0.15 秒未満）は、カーソルが動いてもウィンドウに触れない")
    check(!logic.poll(at(0.16, 131, 100), locator: locator) && !logic.isMoving,
          "待ち時間が過ぎても、そこからカーソルがほとんど動いていなければ始めない")
    check(logic.poll(at(0.17, 135, 100), locator: locator) && logic.isMoving, "少し動かすと、ウィンドウをつかむ")
    check(locator.lookups == [point(135, 100)], "つかむのは、その時点でカーソルの下にあるウィンドウ")
    check(window.moves.isEmpty, "つかんだ瞬間には、ウィンドウは飛ばない")
    check(window.raiseCount == 1, "つかんだウィンドウを手前に出す")
    _ = logic.poll(at(0.18, 145, 112), locator: locator)
    check(window.position == point(60, 72), "カーソルが動いた分だけウィンドウが動く")
    _ = logic.poll(at(0.19, 145.4, 112.6), locator: locator)
    check(window.position == point(60, 73), "ウィンドウの位置は整数に丸める")
    let sent = window.moves.count
    _ = logic.poll(at(0.20, 145.4, 112.6), locator: locator)
    check(window.moves.count == sent, "カーソルが止まっていれば、同じ位置を送り直さない")
    logic.modifiersChanged([], time: 0.3, cursor: point(145, 112))
    _ = logic.poll(at(0.31, 300, 250), locator: locator)
    check(!logic.isEngaged && window.position == point(60, 73), "修飾キーを離したら止まる")
    check(window.raiseCount == 1, "手前に出すのは、つかんだときの 1 回だけ")

    // 手前に出さない設定
    window = FakeWindow(at: point(50, 60))
    locator = FakeLocator([(bounds, window)])
    logic = WindowMoveLogic()
    logic.update(settings: WindowMoveSettings(isEnabled: true, modifiers: [.control, .option], raisesWindow: false))
    check(grab(&logic, locator), "（準備）ウィンドウをつかむ")
    _ = logic.poll(at(0.22, 120, 100), locator: locator)
    check(window.raiseCount == 0 && window.position == point(60, 60), "手前に出さない設定では、位置だけを動かす")
    logic.modifiersChanged([], time: 0.3, cursor: point(120, 100))

    // キーやクリックが入った回
    window = FakeWindow(at: point(50, 60))
    locator = FakeLocator([(bounds, window)])
    logic = makeLogic()
    check(grab(&logic, locator), "（準備）ウィンドウをつかむ")
    _ = logic.poll(at(0.22, 120, 100), locator: locator)
    logic.inputPressed()
    _ = logic.poll(at(0.23, 200, 100), locator: locator)
    check(!logic.isEngaged && window.position == point(60, 60), "キーやクリックが入ったら、そこで移動をやめる")
    logic.modifiersChanged(heldBoth, time: 0.3, cursor: point(200, 100))
    check(!logic.isEngaged, "修飾キーを押したままなら、再開しない")
    logic.modifiersChanged([], time: 0.4, cursor: point(200, 100))
    check(grab(&logic, locator, from: 1), "修飾キーを押し直すと、また動かせる")

    logic = makeLogic()
    logic.modifiersChanged(heldBoth, time: 0, cursor: point(100, 100))
    logic.inputPressed()
    check(!logic.poll(at(0.3, 150, 100), locator: locator) && !logic.isEngaged, "動かし始める前にキーが入った回（ショートカット）も動かさない")

    logic = makeLogic()
    logic.modifiersChanged(heldBoth, time: 0, cursor: point(100, 100))
    check(!logic.poll(at(0.3, 150, 100, button: true), locator: locator) && !logic.isEngaged, "マウスのボタンを押している最中（ドラッグ中）は動かさない")

    // 動かせるウィンドウが無い場所
    let empty = FakeLocator([])
    logic = makeLogic()
    check(!grab(&logic, empty) && !logic.isEngaged && empty.lookups.count == 1, "カーソルの下にウィンドウが無ければ、何もしない")
    check(!logic.poll(at(0.5, 150, 150), locator: locator) && locator.lookups.count == 2,
          "同じ押下の途中でウィンドウの上に来ても、つかまない")

    // 修飾キーの組み合わせ
    logic = makeLogic()
    logic.modifiersChanged(heldBoth.union([.shift, .leftShift]), time: 0, cursor: point(100, 100))
    check(!logic.isEngaged, "指定に無い修飾キーも押していれば、始めない")
    logic = makeLogic()
    check(grab(&logic, locator), "（準備）ウィンドウをつかむ")
    logic.modifiersChanged(heldBoth.union([.shift, .leftShift]), time: 0.3, cursor: point(110, 100))
    check(!logic.isEngaged, "動かしている途中で別の修飾キーを押したら止まる")
    logic = makeLogic([.rightOption])
    logic.modifiersChanged([.option, .leftOption], time: 0, cursor: point(100, 100))
    check(!logic.isEngaged, "右⌥ の指定は、左⌥ では始めない")
    logic.modifiersChanged([.option, .rightOption], time: 0, cursor: point(100, 100))
    check(logic.isEngaged, "右⌥ の指定は、右⌥ で始める")
    logic = makeLogic(enabled: false)
    logic.modifiersChanged(heldBoth, time: 0, cursor: point(100, 100))
    check(!logic.isEngaged, "オフのときは始めない")
    logic = makeLogic([])
    logic.modifiersChanged([], time: 0, cursor: point(100, 100))
    check(!logic.isEngaged, "修飾キーが未選択のときは始めない")

    // 修飾キーを離したイベントを取りこぼした場合の保険
    window = FakeWindow(at: point(50, 60))
    locator = FakeLocator([(bounds, window)])
    logic = makeLogic()
    check(grab(&logic, locator), "（準備）ウィンドウをつかむ")
    _ = logic.poll(at(0.22, 120, 100, held: [.control, .rightControl, .option, .rightOption]), locator: locator)
    check(logic.isMoving && window.position == point(60, 60), "実際に押されている修飾キーが指定と同じ種類なら、動かし続ける")
    _ = logic.poll(at(0.23, 300, 200, held: [.control, .leftControl]), locator: locator)
    check(!logic.isEngaged && window.position == point(60, 60), "実際にはもう離されていたら、通知が来ていなくても止まる")

    // ウィンドウが閉じられた場合など
    window = FakeWindow(at: point(50, 60))
    locator = FakeLocator([(bounds, window)])
    logic = makeLogic()
    check(grab(&logic, locator), "（準備）ウィンドウをつかむ")
    window.refusesMoves = true
    _ = logic.poll(at(0.22, 120, 100), locator: locator)
    _ = logic.poll(at(0.23, 130, 100), locator: locator)
    check(logic.isMoving, "1〜2 回動かせなかっただけでは、あきらめない")
    _ = logic.poll(at(0.24, 140, 100), locator: locator)
    check(!logic.isEngaged, "続けて動かせなければ、やめる")

    // 設定を変えたら、進行中の移動はやめる
    logic = makeLogic()
    check(grab(&logic, locator), "（準備）ウィンドウをつかむ")
    logic.update(settings: WindowMoveSettings(isEnabled: true, modifiers: [.command]))
    check(!logic.isEngaged, "設定を変えると、進行中の移動は終わる")
}

section("ウィンドウの移動（タイマーで実際に動かす。偽のウィンドウを使い、実際の入力には触れない）")
do {
    let window = FakeWindow(at: CGPoint(x: 200, y: 150))
    let locator = FakeLocator([(CGRect(x: 0, y: 0, width: 2000, height: 2000), window)])
    let cursor = Locked(CGPoint(x: 300, y: 300))
    let started = Locked(0)
    let mover = WindowMover(locator: locator, cursor: { cursor.value }, heldModifiers: { nil }, mouseButtonDown: { false })
    mover.onMoveStarted = { started.value += 1 }
    let held: Modifiers = [.control, .leftControl, .option, .leftOption]

    mover.modifiersChanged(held)
    Thread.sleep(forTimeInterval: 0.25)
    cursor.value = CGPoint(x: 340, y: 330)
    Thread.sleep(forTimeInterval: 0.08)
    check(!mover.isMoving && window.moves.isEmpty, "設定がオフの間は、修飾キーを押しても動かさない")
    mover.modifiersChanged([])

    cursor.value = CGPoint(x: 300, y: 300)
    mover.update(settings: WindowMoveSettings(isEnabled: true, modifiers: [.control, .option]))
    mover.modifiersChanged(held)
    Thread.sleep(forTimeInterval: 0.25)
    cursor.value = CGPoint(x: 310, y: 300)
    Thread.sleep(forTimeInterval: 0.08)
    check(mover.isMoving && started.value == 1, "修飾キーを押したままカーソルを動かすと、動かし始めたことを 1 回知らせる")
    check(window.raiseCount == 1, "動かし始めに、ウィンドウを手前に出す")
    cursor.value = CGPoint(x: 340, y: 325)
    Thread.sleep(forTimeInterval: 0.08)
    check(window.position == CGPoint(x: 230, y: 175), "タイマーがカーソルを見て、ウィンドウを動かす")

    mover.inputPressed()
    mover.flush()
    cursor.value = CGPoint(x: 500, y: 500)
    Thread.sleep(forTimeInterval: 0.08)
    check(!mover.isMoving && window.position == CGPoint(x: 230, y: 175), "キーが押されたら、そこで止まる")

    mover.modifiersChanged([])
    mover.modifiersChanged(held)
    Thread.sleep(forTimeInterval: 0.25)
    cursor.value = CGPoint(x: 520, y: 500)
    Thread.sleep(forTimeInterval: 0.08)
    mover.reset()
    mover.flush()
    cursor.value = CGPoint(x: 600, y: 600)
    Thread.sleep(forTimeInterval: 0.08)
    check(started.value == 2 && !mover.isMoving && window.position == CGPoint(x: 230, y: 175),
          "押し直すとまた始まり、リセットすると止まる")
}

section("ウィンドウの移動（つかむ対象にする層）")
do {
    check(AXWindowLocator.isOrdinaryWindowLayer(0) && AXWindowLocator.isOrdinaryWindowLayer(3) && AXWindowLocator.isOrdinaryWindowLayer(8),
          "ふつうのウィンドウ、「常に手前」のウィンドウ、パネルは対象にする")
    check(!AXWindowLocator.isOrdinaryWindowLayer(Int(CGWindowLevelForKey(.dockWindow)))
          && !AXWindowLocator.isOrdinaryWindowLayer(Int(CGWindowLevelForKey(.mainMenuWindow)))
          && !AXWindowLocator.isOrdinaryWindowLayer(Int(CGWindowLevelForKey(.statusWindow)))
          && !AXWindowLocator.isOrdinaryWindowLayer(Int(CGWindowLevelForKey(.popUpMenuWindow))),
          "Dock、メニューバー、メニューバーのアイコン、メニューは対象にしない")
    check(!AXWindowLocator.isOrdinaryWindowLayer(Int(CGWindowLevelForKey(.desktopWindow)))
          && !AXWindowLocator.isOrdinaryWindowLayer(Int(CGWindowLevelForKey(.desktopIconWindow))),
          "デスクトップは対象にしない")
}

section("端に寄せて並べる（どの端で、どの範囲になるか）")
do {
    let main = SnapScreen(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                          visibleFrame: CGRect(x: 0, y: 31, width: 1920, height: 972))
    let second = SnapScreen(frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                            visibleFrame: CGRect(x: 1920, y: 31, width: 1920, height: 1049))
    func target(_ x: CGFloat, _ y: CGFloat, margin: CGFloat = 0) -> SnapTarget? {
        SnapGeometry.target(at: CGPoint(x: x, y: y), screens: [main, second], margin: margin)
    }
    func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
    check(target(960, 2) == SnapTarget(kind: .fill, frame: main.visibleFrame, isOnSharedEdge: false),
          "上端の中ほどは最大化（メニューバーと Dock を除いた範囲いっぱい）")
    check(target(2, 500) == SnapTarget(kind: .leftHalf, frame: rect(0, 31, 960, 972), isOnSharedEdge: false), "左端は左半分")
    check(target(1917, 500) == SnapTarget(kind: .rightHalf, frame: rect(960, 31, 960, 972), isOnSharedEdge: true),
          "右端は右半分。隣の画面と接している端だと分かる")
    check(target(1925, 500) == SnapTarget(kind: .leftHalf, frame: rect(1920, 31, 960, 1049), isOnSharedEdge: true),
          "隣の画面に入ってすぐの位置は、その画面の左半分")
    check(target(3838, 500) == SnapTarget(kind: .rightHalf, frame: rect(2880, 31, 960, 1049), isOnSharedEdge: false),
          "外側の端は、隣の画面が無い端として扱う")
    check(target(1900, 500) == nil && target(960, 500) == nil, "端から離れていれば候補なし")
    check(target(1910, 500)?.kind == .rightHalf && target(3832, 500) == nil,
          "隣の画面と接している端は広め（14 ポイント）、外側の端は 6 ポイント以内を端とみなす")
    check(target(2, 50)?.kind == .topLeft && target(2, 50)?.frame == rect(0, 31, 960, 486), "左端の上寄りは左上の 4 分の 1")
    check(target(50, 2)?.kind == .topLeft && target(1870, 2)?.kind == .topRight, "上端でも角の近くなら 4 分の 1")
    check(target(2, 1000)?.kind == .bottomLeft && target(2, 1000)?.frame == rect(0, 517, 960, 486), "左端の下寄りは左下の 4 分の 1")
    check(target(50, 1078)?.kind == .bottomLeft && target(960, 1078) == nil, "下端は角だけが対象（中央は Dock がある）")
    check(target(960, 2, margin: 8)?.frame == rect(8, 39, 1904, 956), "余白ありの設定なら、最大化でも周囲を 8 ポイント空ける")
    check(target(2, 500, margin: 8)?.frame == rect(8, 39, 948, 956) && target(1917, 500, margin: 8)?.frame == rect(964, 39, 948, 956),
          "余白ありの設定なら、左右半分のあいだも 8 ポイント空ける")
    func approached(from origin: CGPoint, _ x: CGFloat, _ y: CGFloat) -> SnapTarget? {
        SnapGeometry.target(at: CGPoint(x: x, y: y), cameFrom: origin, screens: [main, second], margin: 0)
    }
    check(approached(from: CGPoint(x: 1500, y: 500), 1926, 500) == SnapTarget(kind: .rightHalf, frame: rect(960, 31, 960, 972), isOnSharedEdge: true),
          "メインの画面から右へ寄せて隣の画面へ少し入り込んでも、メインの画面の右半分になる")
    check(approached(from: CGPoint(x: 2500, y: 500), 1926, 500)?.frame == rect(1920, 31, 960, 1049),
          "隣の画面の中から左へ寄せてきた場合は、その画面の左半分になる")
    check(approached(from: CGPoint(x: 2500, y: 500), 1914, 500)?.frame == rect(1920, 31, 960, 1049),
          "隣の画面から左へ寄せてメインの画面へ少し入り込んでも、隣の画面の左半分になる")
    check(approached(from: CGPoint(x: 1500, y: 500), 1960, 500) == nil, "隣の画面へ大きく入ったら、候補なし（そのまま隣の画面へ運べる）")
    check(SnapGeometry.isNearSharedEdge(CGPoint(x: 1915, y: 500), screens: [main, second])
          && SnapGeometry.isNearSharedEdge(CGPoint(x: 1925, y: 500), screens: [main, second])
          && !SnapGeometry.isNearSharedEdge(CGPoint(x: 3838, y: 500), screens: [main, second])
          && !SnapGeometry.isNearSharedEdge(CGPoint(x: 1500, y: 500), screens: [main, second]),
          "画面どうしが接している端の近くかどうかを判定できる")
    check(SnapGeometry.restoredFrame(originalSize: CGSize(width: 400, height: 300), snapped: main.visibleFrame, cursor: CGPoint(x: 960, y: 100))
          == rect(760, 31, 400, 300), "元の大きさへ戻すとき、横は同じ割合の位置にカーソルが来る")
    check(SnapGeometry.restoredFrame(originalSize: CGSize(width: 400, height: 300), snapped: main.visibleFrame, cursor: CGPoint(x: 960, y: 600))
          == rect(760, 450, 400, 300), "元の大きさへ戻すとき、カーソルがウィンドウの外に出ないようにする")
}

section("端に寄せて並べる（プレビューと、離したときの動き）")
do {
    let heldBoth: Modifiers = [.control, .leftControl, .option, .leftOption]
    let main = SnapScreen(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                          visibleFrame: CGRect(x: 0, y: 31, width: 1920, height: 972))
    let second = SnapScreen(frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                            visibleFrame: CGRect(x: 1920, y: 31, width: 1920, height: 1049))
    let everywhere = CGRect(x: -5000, y: -5000, width: 10000, height: 10000)
    var previews: [SnapTarget?] = []
    func makeLogic(snaps: Bool = true) -> WindowMoveLogic {
        var logic = WindowMoveLogic()
        logic.update(settings: WindowMoveSettings(isEnabled: true, modifiers: [.control, .option], snapsToEdges: snaps))
        logic.update(screens: [main, second], margin: 0)
        logic.onSnapPreview = { previews.append($0) }
        return logic
    }
    func at(_ time: TimeInterval, _ x: CGFloat, _ y: CGFloat, held: Modifiers? = nil) -> WindowMoveLogic.Sample {
        WindowMoveLogic.Sample(time: time, cursor: CGPoint(x: x, y: y), heldModifiers: held)
    }
    /// 時刻 time に (x, y) でつかみ、つかんだ直後の状態にする
    func grab(_ logic: inout WindowMoveLogic, _ locator: WindowLocator, time: TimeInterval, _ x: CGFloat, _ y: CGFloat) -> Bool {
        logic.modifiersChanged(heldBoth, time: time, cursor: CGPoint(x: x, y: y))
        _ = logic.poll(at(time + 0.2, x, y), locator: locator)
        return logic.poll(at(time + 0.21, x + 10, y), locator: locator)
    }

    // 上端に寄せて離す → 最大化。つかみ直すと元の大きさに戻る
    var window = FakeWindow(at: CGPoint(x: 500, y: 300))
    var locator = FakeLocator([(everywhere, window)])
    var logic = makeLogic()
    check(grab(&logic, locator, time: 0, 600, 400), "（準備）ウィンドウをつかむ")
    _ = logic.poll(at(0.3, 700, 300), locator: locator)
    check(previews.isEmpty, "画面の中ほどでは、枠を出さない")
    _ = logic.poll(at(0.4, 700, 2), locator: locator)
    check(previews.count == 1 && previews.last??.kind == .fill, "上端まで運ぶと、最大化の枠を出す")
    check(window.position == CGPoint(x: 590, y: -98) && window.frames.isEmpty, "枠が出ている間も、ウィンドウはカーソルに付いて動くだけ")
    _ = logic.poll(at(0.45, 700, 200), locator: locator)
    check(previews.count == 2 && previews.last! == nil, "端から離れると、枠を消す")
    _ = logic.poll(at(0.5, 700, 3), locator: locator)
    logic.modifiersChanged([], time: 0.6, cursor: CGPoint(x: 700, y: 3))
    check(window.frames == [main.visibleFrame] && previews.last! == nil, "端で修飾キーを離すと、その範囲に並べて枠を消す")

    check(grab(&logic, locator, time: 1, 700, 100), "（準備）並べたウィンドウをつかみ直す")
    check(window.size == CGSize(width: 400, height: 300) && window.frames.count == 2, "つかみ直すと、並べる前の大きさに戻す")
    check(window.frame()?.contains(CGPoint(x: 710, y: 100)) == true, "戻したウィンドウは、カーソルの下にある")
    let restoredOrigin = window.position
    _ = logic.poll(at(1.3, 810, 300), locator: locator)
    check(window.position == CGPoint(x: restoredOrigin.x + 100, y: restoredOrigin.y + 200), "戻したあとも、カーソルに付いて動く")
    logic.modifiersChanged([], time: 1.4, cursor: CGPoint(x: 810, y: 300))
    check(window.frames.count == 2, "端でないところで離したときは、大きさを変えない")
    check(grab(&logic, locator, time: 2, 850, 320), "（準備）もう一度つかむ")
    check(window.frames.count == 2, "並べていないウィンドウをつかんでも、大きさは変えない")
    logic.modifiersChanged([], time: 2.3, cursor: CGPoint(x: 860, y: 320))

    // キーやクリックが入った回は並べない
    previews.removeAll()
    window = FakeWindow(at: CGPoint(x: 500, y: 300))
    locator = FakeLocator([(everywhere, window)])
    logic = makeLogic()
    check(grab(&logic, locator, time: 0, 600, 400), "（準備）ウィンドウをつかむ")
    _ = logic.poll(at(0.3, 2, 500), locator: locator)
    check(previews.last??.kind == .leftHalf, "左端では左半分の枠を出す")
    logic.inputPressed()
    check(previews.last! == nil && window.frames.isEmpty, "枠が出ていても、キーやクリックが入った回は並べずに枠を消す")

    // 隣の画面と接している端
    previews.removeAll()
    logic = makeLogic()
    check(grab(&logic, locator, time: 0, 600, 400), "（準備）ウィンドウをつかむ")
    _ = logic.poll(at(0.30, 1917, 500), locator: locator)
    _ = logic.poll(at(0.35, 1925, 500), locator: locator)
    _ = logic.poll(at(0.40, 1990, 500), locator: locator)
    check(previews.isEmpty, "隣の画面へ通り過ぎるだけなら、枠を出さない")
    _ = logic.poll(at(0.45, 1500, 500), locator: locator)
    _ = logic.poll(at(0.50, 1917, 500), locator: locator)
    _ = logic.poll(at(0.70, 1916, 500), locator: locator)
    check(previews.isEmpty, "接している端に来ても、すぐには枠を出さない")
    _ = logic.poll(at(0.85, 1917, 500), locator: locator)
    check(previews.count == 1 && previews.last??.kind == .rightHalf, "接している端で少し止まると、右半分の枠を出す")
    logic.modifiersChanged([], time: 0.9, cursor: CGPoint(x: 1917, y: 500))
    check(window.frames.last == CGRect(x: 960, y: 31, width: 960, height: 972), "そこで離すと右半分に並べる")

    // 接している端へ寄せて、隣の画面へ少し入り込んだ場合
    previews.removeAll()
    window = FakeWindow(at: CGPoint(x: 500, y: 300))
    locator = FakeLocator([(everywhere, window)])
    logic = makeLogic()
    check(grab(&logic, locator, time: 0, 600, 400), "（準備）ウィンドウをつかむ")
    _ = logic.poll(at(0.30, 1500, 500), locator: locator)
    _ = logic.poll(at(0.35, 1926, 500), locator: locator)
    _ = logic.poll(at(0.70, 1927, 500), locator: locator)
    check(previews.count == 1 && previews.last??.frame == CGRect(x: 960, y: 31, width: 960, height: 972),
          "右へ寄せて隣の画面へ少し入り込んで止まっても、寄せてきた側の画面の右半分の枠を出す")
    _ = logic.poll(at(0.75, 2100, 500), locator: locator)
    check(previews.last! == nil, "そのまま隣の画面の中へ進めば、枠を消す")
    _ = logic.poll(at(0.80, 1926, 500), locator: locator)
    _ = logic.poll(at(1.20, 1926, 500), locator: locator)
    check(previews.last??.frame == CGRect(x: 1920, y: 31, width: 960, height: 1049),
          "隣の画面の中から左へ戻って端で止まると、今度は隣の画面の左半分の枠を出す")
    logic.modifiersChanged([], time: 1.3, cursor: CGPoint(x: 1926, y: 500))

    // 修飾キーを離したイベントを取りこぼした場合も、離したものとして並べる
    previews.removeAll()
    window = FakeWindow(at: CGPoint(x: 500, y: 300))
    locator = FakeLocator([(everywhere, window)])
    logic = makeLogic()
    check(grab(&logic, locator, time: 0, 600, 400), "（準備）ウィンドウをつかむ")
    _ = logic.poll(at(0.3, 700, 2), locator: locator)
    _ = logic.poll(at(0.4, 700, 2, held: []), locator: locator)
    check(window.frames == [main.visibleFrame] && !logic.isEngaged, "離したイベントが届かなくても、実際に離されていれば並べる")

    // 並べられない場合
    previews.removeAll()
    let fixed = FakeWindow(at: CGPoint(x: 500, y: 300), resizable: false)
    logic = makeLogic()
    check(grab(&logic, FakeLocator([(everywhere, fixed)]), time: 0, 600, 400), "（準備）大きさを変えられないウィンドウをつかむ")
    _ = logic.poll(at(0.3, 700, 2), locator: locator)
    logic.modifiersChanged([], time: 0.4, cursor: CGPoint(x: 700, y: 2))
    check(previews.isEmpty && fixed.frames.isEmpty, "大きさを変えられないウィンドウは並べない")
    window = FakeWindow(at: CGPoint(x: 500, y: 300))
    locator = FakeLocator([(everywhere, window)])
    logic = makeLogic(snaps: false)
    check(grab(&logic, locator, time: 0, 600, 400), "（準備）ウィンドウをつかむ")
    _ = logic.poll(at(0.3, 700, 2), locator: locator)
    logic.modifiersChanged([], time: 0.4, cursor: CGPoint(x: 700, y: 2))
    check(previews.isEmpty && window.frames.isEmpty, "「画面の端に寄せて並べる」がオフなら、端でも並べない")
}

section("エンジン（入力の通知と、単押しの取り消し）")
do {
    var posted: [Int] = []
    let poster = EventPoster()
    poster.sink = { posted.append(Int($0.getIntegerValueField(.keyboardEventKeycode))) }
    let engine = RemapEngine(poster: poster)
    var activities: [InputActivity] = []
    engine.onInputActivity = { activities.append($0) }
    let leftOption = 0x3A, eisu = 0x66, keyW = 0x0D
    engine.update(rules: [Rule(input: .modifierTap(leftOption), action: .shortcut(eisu))], enabled: true)
    let optionL: CGEventFlags = [.maskAlternate, CGEventFlags(rawValue: 0x20)]

    func flags(_ keyCode: Int, _ value: CGEventFlags) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true)!
        event.type = .flagsChanged
        event.flags = value
        return event
    }
    func keyDown(_ code: Int) -> CGEvent {
        CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true)!
    }

    _ = engine.process(type: .flagsChanged, event: flags(leftOption, optionL))
    check(activities == [.modifiers([.option, .leftOption])], "修飾キーを押すと、押されている修飾キーを知らせる")
    engine.cancelPendingModifierTap()
    _ = engine.process(type: .flagsChanged, event: flags(leftOption, []))
    check(posted.isEmpty, "ウィンドウを動かした回は、修飾キーを離しても単押し（英数）を送らない")
    check(activities.last == .modifiers([]), "修飾キーを離したことも知らせる")
    _ = engine.process(type: .flagsChanged, event: flags(leftOption, optionL))
    _ = engine.process(type: .flagsChanged, event: flags(leftOption, []))
    check(posted == [eisu, eisu], "取り消しはその 1 回だけで、次の単押しは働く")

    activities.removeAll()
    _ = engine.process(type: .keyDown, event: keyDown(keyW))
    _ = engine.process(type: .leftMouseDown, event: CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left
    )!)
    check(activities == [.press, .press], "キーが押されたことと、クリックを知らせる")
    activities.removeAll()
    let own = keyDown(keyW)
    own.setIntegerValueField(.eventSourceUserData, value: EventPoster.marker)
    _ = engine.process(type: .keyDown, event: own)
    check(activities.isEmpty, "InputHub 自身が送ったキーは知らせない")
}

print("\n\(checks) 件中 \(checks - failures) 件成功、\(failures) 件失敗")
exit(failures == 0 ? 0 : 1)
