import AppKit
import Carbon.HIToolbox
import InputHubCore
import os
import ServiceManagement
import SwiftUI

enum SidebarItem: Hashable {
    case allRules
    case keyMaps
    case windowMove
    case source(String)
    case app(String)
    case monitor
    case settings
}

/// 編集シートに渡す下書き
struct RuleDraft: Identifiable {
    let id = UUID()
    var rule: Rule
    var isNew: Bool
    /// 記録やモニタから作った場合の、入力元の表示名
    var capturedSource: EventSource?
}

/// サイドバーやデバイス選択に出す入力元
struct SourceEntry: Identifiable, Hashable {
    enum Status { case connected, disconnected, software }

    var key: String
    var name: String
    var originalName: String
    var detail: String
    var kind: KnownSource.Kind
    var status: Status
    var ruleCount: Int

    var id: String { key }
    var isKarabiner: Bool { originalName.localizedCaseInsensitiveContains("Karabiner") }
}

/// 同時に動いていると InputHub の動作を妨げるアプリ
struct Conflict: Identifiable, Hashable {
    let id: String
    let title: String
    let message: String
}

struct AppEntry: Identifiable, Hashable {
    var bundleID: String
    var name: String
    var ruleCount: Int
    var id: String { bundleID }
}

final class AppState: ObservableObject {
    @Published var config = Config() {
        didSet {
            guard config != oldValue else { return }
            applyConfig()
        }
    }

    @Published var accessibilityGranted = false
    @Published var engineRunning = false
    @Published var tapFailed = false
    /// アクセシビリティは許可済みなのに、キー入力を受け取る許可（入力監視）が無い
    @Published var needsInputMonitoring = false
    /// アクセシビリティは許可済みなのに、キー入力を送る許可を確認できない
    @Published var cannotPostEvents = false
    @Published var devices: [EventSource] = []
    @Published var monitorEntries: [MonitorEntry] = []
    @Published var fireCounts: [UUID: Int] = [:]
    @Published var launchAtLogin = false
    @Published var loginItemError: String?
    @Published var secureInputApp: String?
    @Published var selection: SidebarItem = .allRules
    @Published var draft: RuleDraft?
    /// キーの入れ替えを実際に適用できているデバイス
    @Published var keyMapActiveSources: Set<String> = []
    /// Karabiner-Elements がキーボードやマウスを処理しているか
    @Published var karabinerRunning = false
    @Published var conflicts: [Conflict] = []

    let engine = RemapEngine()
    let isDemo: Bool

    /// 修飾キーとマウスの移動でウィンドウを動かす機能。修飾キーの状態はエンジンから受け取る
    private let windowMover: WindowMover
    /// 端に寄せたときに、並ぶ位置を示す枠
    private let snapOverlay = SnapPreviewOverlay()
    /// 何をつかんだか・なぜ動かさなかったかを、1 回の操作につき数行だけログに残す。
    /// NSLog の内容はシステムのログでは伏せ字になるので、内容を読める形で残す。次のコマンドで見られる:
    ///   /usr/bin/log show --last 5m --predicate 'subsystem == "local.inputhub"'
    private let windowMoveLog: (String) -> Void
    private var lastScreens: [SnapScreen] = []
    private var lastSnapMargin: CGFloat = -1
    private let keyMapper = KeyMapper()
    private let hidMonitor = HIDDeviceMonitor()
    private var timer: Timer?
    private var tickCount = 0
    private var saveWorkItem: DispatchWorkItem?
    private var isLoaded = false
    /// 設定が変わったとき（iCloud Drive でほかの Mac と同期するため。読み込みが済んでから）
    var onConfigChanged: (() -> Void)?
    private var monitorActive = false

    init(demo: Bool = false) {
        isDemo = demo
        let logger = Logger(subsystem: "local.inputhub", category: "window-move")
        let log: (String) -> Void = { message in logger.log("\(message, privacy: .public)") }
        windowMoveLog = log
        let overlay = snapOverlay
        windowMover = WindowMover(
            locator: AXWindowLocator(log: log),
            log: log,
            snapPreview: { target in
                // 内部のキューから呼ばれる。枠の表示はメインスレッドで行う
                DispatchQueue.main.async { overlay.update(target?.frame) }
            }
        )
    }

    // MARK: 起動

    func start() {
        guard !isDemo else { return }
        config = ConfigStore.load()
        isLoaded = true

        engine.keyRepeatDelay = NSEvent.keyRepeatDelay
        engine.keyRepeatInterval = NSEvent.keyRepeatInterval
        engine.onRuleFired = { [weak self] id in
            DispatchQueue.main.async { self?.fireCounts[id, default: 0] += 1 }
        }
        engine.update(rules: config.rules, enabled: config.isEnabled)

        engine.onInputActivity = { [windowMover] activity in
            switch activity {
            case .modifiers(let held): windowMover.modifiersChanged(held)
            case .press: windowMover.inputPressed()
            }
        }
        // 修飾キーを押したままウィンドウを動かしたら、その修飾キーの「単押し」（英数など）は送らない
        windowMover.onMoveStarted = { [engine] in engine.cancelPendingModifierTap() }
        applyWindowMove()
        updateScreens()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.updateScreens() }

        engine.setFrontApp(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.engine.setFrontApp(app?.bundleIdentifier)
        }

        hidMonitor.onChange = { [weak self] devices in
            self?.devices = devices
            // つなぎ直したデバイスには入れ替えが残っていないので、かけ直す
            self?.applyKeyMaps()
        }
        hidMonitor.start()
        devices = hidMonitor.devices
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.applyKeyMaps() }
        applyKeyMaps()

        launchAtLogin = SMAppService.mainApp.status == .enabled
        tick()
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// 権限の状態を見て、エンジンを開始／停止する。
    private func tick() {
        tickCount += 1
        let trusted = AXIsProcessTrusted()
        if trusted != accessibilityGranted { accessibilityGranted = trusted }

        if trusted {
            if engine.isRunning {
                engine.ensureEnabled()
            } else {
                let started = engine.start()
                if engineRunning != started {
                    engineRunning = started
                    if started {
                        NSLog("InputHub: 入力の監視を開始しました（ルール %d 件、デバイス判定: %@）",
                              config.rules.count, engine.isDeviceAttributionAvailable ? "利用可" : "利用不可")
                    }
                }
                if tapFailed == started {
                    tapFailed = !started
                    if !started { NSLog("InputHub: イベントタップを作成できませんでした") }
                }
            }
            let listenMissing = !engine.isRunning && !CGPreflightListenEventAccess()
            if listenMissing != needsInputMonitoring { needsInputMonitoring = listenMissing }
            let postMissing = engine.isRunning && !CGPreflightPostEventAccess()
            if postMissing != cannotPostEvents { cannotPostEvents = postMissing }
        } else if engine.isRunning {
            engine.stop()
            windowMover.reset()
            engineRunning = false
            NSLog("InputHub: アクセシビリティの許可が無くなったため、入力の監視を停止しました")
        }

        let secure = Self.secureInputAppName()
        if secure != secureInputApp { secureInputApp = secure }
        // Karabiner の仮想デバイスは終了後も残るので、ユーザー側の常駐プロセスの有無で判断する
        let karabiner = !NSRunningApplication
            .runningApplications(withBundleIdentifier: "org.pqrs.Karabiner-Console-User-Server").isEmpty
        if karabiner != karabinerRunning { karabinerRunning = karabiner }
        let found = Self.runningConflicts()
        if found != conflicts {
            conflicts = found
            // ⌘英かな が動いている間は、英数／かなが二重にならないよう単押しルールを止める
            engine.setModifierTapsSuppressed(found.contains { $0.id == "eikana" })
        }
        // Dock の位置や大きさを変えたときなど、通知が来ない変化にも追随する
        updateScreens()
        if tickCount % 4 == 0 { hidMonitor.refresh() }
        if tickCount % 20 == 0 { applyKeyMaps() }
    }

    /// キーの入れ替えを macOS に反映する（設定変更時、デバイス接続時、定期的に呼ぶ）
    private func applyKeyMaps() {
        guard isLoaded, !isDemo else { return }
        let result = keyMapper.apply(config: config)
        if result.activeSourceKeys != keyMapActiveSources { keyMapActiveSources = result.activeSourceKeys }
        if result.failures > 0 { NSLog("InputHub: キーの入れ替えを設定できないデバイスが %d 件ありました", result.failures) }
    }

    /// 終了時に呼ぶ。キーの入れ替えを外し、キーボードを元の配列に戻す。
    func shutdown() {
        flushPendingSave()
        engine.stop()
        windowMover.reset()
        if !isDemo { keyMapper.clear() }
    }

    /// 画面の構成（メニューバーと Dock を除いた範囲）と、macOS の「並べたウィンドウの余白」の設定を伝える。
    /// ウィンドウを画面の端に寄せて並べるときに使う。変わったときだけ伝える。
    private func updateScreens() {
        guard !isDemo, let primary = NSScreen.screens.first else { return }
        // AppKit の座標（左下が原点）から、画面全体の左上が原点の座標へ
        let height = primary.frame.height
        func flipped(_ rect: NSRect) -> CGRect {
            CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
        }
        let screens = NSScreen.screens.map { SnapScreen(frame: flipped($0.frame), visibleFrame: flipped($0.visibleFrame)) }
        // システム設定の「並べたウィンドウの余白」。一度も変えていなければオン
        let marginsEnabled = UserDefaults(suiteName: "com.apple.WindowManager")?
            .object(forKey: "EnableTiledWindowMargins") as? Bool ?? true
        let margin = marginsEnabled ? SnapGeometry.tiledWindowMargin : 0
        guard screens != lastScreens || margin != lastSnapMargin else { return }
        lastScreens = screens
        lastSnapMargin = margin
        windowMover.update(screens: screens, margin: margin)
        let description = screens.map { screen in
            "(\(Int(screen.visibleFrame.minX)), \(Int(screen.visibleFrame.minY))) \(Int(screen.visibleFrame.width))×\(Int(screen.visibleFrame.height))"
        }.joined(separator: " / ")
        windowMoveLog("ウィンドウを置ける範囲: \(description)・余白 \(Int(margin))")
    }

    /// ウィンドウの移動の設定を反映する。全体を停止している間は働かせない。
    private func applyWindowMove() {
        guard !isDemo else { return }
        var settings = config.windowMove
        if !config.isEnabled { settings.isEnabled = false }
        windowMover.update(settings: settings)
    }

    /// ウィンドウの移動に使う修飾キーと同じキーを使っている「単押し」のルール
    var tapRulesSharingWindowMoveKey: [Rule] {
        let required = config.windowMove.modifiers
        return config.rules.filter { rule in
            guard rule.isEnabled, rule.input.kind == .modifierTap,
                  let held = KeyCodes.heldModifiers(forModifierKey: rule.input.code) else { return false }
            return held.matchesExactly(required)
        }
    }

    private static func runningConflicts() -> [Conflict] {
        func isRunning(_ bundleID: String) -> Bool {
            !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        }
        var found: [Conflict] = []
        if isRunning("com.logi.ghub.agent") {
            found.append(Conflict(
                id: "ghub",
                title: "G HUB が起動しています",
                message: "G HUB が動いている間、G604 は本体メモリの設定を使わなくなり、サイドボタンが効かなくなります。メニューバーの G HUB のアイコンから終了してください。"
            ))
        }
        if isRunning("io.github.dominion525.cmd-eikana") || isRunning("io.github.imasanari.cmd-eikana") {
            found.append(Conflict(
                id: "eikana",
                title: "⌘英かな が起動しています",
                message: "英数／かなが二重に送られないよう、InputHub の「単押し」のルールを止めています。⌘英かな を終了すると、InputHub のルールが働きます。"
            ))
        }
        return found
    }

    /// パスワード欄などで「セキュア入力」が有効な間は、どのアプリもキー入力を横取りできない。
    private static func secureInputAppName() -> String? {
        guard IsSecureEventInputEnabled() else { return nil }
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any],
           let pid = session["kCGSSessionSecureInputPID"] as? Int,
           let app = NSRunningApplication(processIdentifier: pid_t(pid)) {
            return app.localizedName ?? "ほかのアプリ"
        }
        return "ほかのアプリ"
    }

    // MARK: 設定の保存

    private func applyConfig() {
        engine.update(rules: config.rules, enabled: config.isEnabled)
        applyWindowMove()
        applyKeyMaps()
        guard isLoaded, !isDemo else { return }
        saveWorkItem?.cancel()
        let snapshot = config
        let work = DispatchWorkItem { ConfigStore.save(snapshot) }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        onConfigChanged?()
    }

    /// ほかの Mac から届いた設定や、読み込んだ設定を入れる。「置き換えを有効にする」は、この Mac のまま。
    /// この Mac で覚えたデバイスの名前は残す（同じデバイスは、届いた名前を使う）
    func applySyncedConfig(_ incoming: Config) {
        var updated = incoming
        updated.isEnabled = config.isEnabled
        updated.knownSources = config.knownSources.merging(incoming.knownSources) { _, received in received }
        config = updated
    }

    func flushPendingSave() {
        guard isLoaded, !isDemo, let work = saveWorkItem, !work.isCancelled else { return }
        work.cancel()
        saveWorkItem = nil
        ConfigStore.save(config)
    }

    // MARK: 権限とログイン項目

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func requestInputMonitoring() {
        _ = CGRequestListenEventAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard !isDemo else { launchAtLogin = enabled; return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemError = nil
        } catch {
            loginItemError = "ログイン項目を変更できませんでした: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: ルールの操作

    func newRule(sourceKey: String? = nil, appBundleID: String? = nil) {
        draft = RuleDraft(
            rule: Rule(
                sourceKeys: sourceKey.map { [$0] } ?? [],
                input: .unset,
                action: Action(kind: .shortcut),
                appBundleIDs: appBundleID.map { [$0] } ?? []
            ),
            isNew: true
        )
    }

    func newRule(from entry: MonitorEntry) {
        remember(entry.source)
        draft = RuleDraft(
            rule: Rule(
                sourceKeys: Self.defaultSourceKeys(for: entry.source),
                input: entry.input,
                modifiers: entry.modifiers,
                action: Action(kind: .shortcut)
            ),
            isNew: true,
            capturedSource: entry.source
        )
    }

    func edit(_ rule: Rule) {
        draft = RuleDraft(rule: rule, isNew: false)
    }

    func save(_ rule: Rule) {
        var updated = config
        if let index = updated.rules.firstIndex(where: { $0.id == rule.id }) {
            updated.rules[index] = rule
        } else {
            updated.rules.append(rule)
        }
        // 切断中でも名前を出せるよう、対象デバイスの名前を覚えておく
        for key in rule.sourceKeys {
            if let device = devices.first(where: { $0.key == key }) {
                updated.knownSources[key] = device.knownSource
            }
        }
        config = updated
    }

    func delete(_ ruleID: UUID) {
        config.rules.removeAll { $0.id == ruleID }
        fireCounts[ruleID] = nil
    }

    func duplicate(_ rule: Rule) {
        var copy = rule
        copy.id = UUID()
        if let index = config.rules.firstIndex(where: { $0.id == rule.id }) {
            config.rules.insert(copy, at: index + 1)
        } else {
            config.rules.append(copy)
        }
    }

    func setRuleEnabled(_ ruleID: UUID, _ enabled: Bool) {
        guard let index = config.rules.firstIndex(where: { $0.id == ruleID }) else { return }
        config.rules[index].isEnabled = enabled
    }

    // MARK: キーの入れ替え

    /// 入れ替えの指定があるデバイス（「すべてのキーボード」を除く）。接続中のものを先に並べる。
    var keyMapDeviceKeys: [String] {
        let connected = Set(devices.compactMap(\.key))
        return config.keyMaps.keys
            .filter { $0 != Config.allKeyboards }
            .sorted { a, b in
                let (ca, cb) = (connected.contains(a), connected.contains(b))
                return ca != cb ? ca : sourceName(a).localizedStandardCompare(sourceName(b)) == .orderedAscending
            }
    }

    func addKeySwap(to mapKey: String) {
        // 追加した直後は何も変えない行（同じキーどうし）にしておき、選んでもらう
        let placeholder = KeySwap(from: .keyboard(0x39), to: .keyboard(0x39))
        var updated = config
        updated.keyMaps[mapKey, default: []].append(placeholder)
        if let device = devices.first(where: { $0.key == mapKey }) {
            updated.knownSources[mapKey] = device.knownSource
        }
        config = updated
    }

    func updateKeySwap(_ swap: KeySwap, in mapKey: String) {
        guard let index = config.keyMaps[mapKey]?.firstIndex(where: { $0.id == swap.id }) else { return }
        config.keyMaps[mapKey]?[index] = swap
    }

    func removeKeySwap(_ swapID: UUID, from mapKey: String) {
        var updated = config
        updated.keyMaps[mapKey]?.removeAll { $0.id == swapID }
        if updated.keyMaps[mapKey]?.isEmpty == true, mapKey != Config.allKeyboards {
            updated.keyMaps[mapKey] = nil
        }
        config = updated
    }

    func setAlias(_ alias: String, for key: String) {
        let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            config.aliases[key] = nil
        } else {
            config.aliases[key] = trimmed
        }
    }

    // MARK: 記録とモニタ

    /// 次に押されたボタン／キーを 1 回だけ受け取る。
    func beginCapture(_ mode: CaptureMode, completion: @escaping (CapturedInput) -> Void) {
        engine.beginCapture(mode) { [weak self] captured in
            DispatchQueue.main.async {
                self?.remember(captured.source)
                completion(captured)
            }
        }
    }

    func cancelCapture() {
        engine.cancelCapture()
    }

    func setMonitorActive(_ active: Bool) {
        guard active != monitorActive, !isDemo else { return }
        monitorActive = active
        if active {
            engine.setMonitor { [weak self] entry in
                DispatchQueue.main.async { self?.appendMonitorEntry(entry) }
            }
        } else {
            engine.setMonitor(nil)
        }
    }

    private func appendMonitorEntry(_ entry: MonitorEntry) {
        monitorEntries.append(entry)
        if monitorEntries.count > 300 {
            monitorEntries.removeFirst(monitorEntries.count - 300)
        }
    }

    private func remember(_ source: EventSource) {
        guard let key = source.key, config.knownSources[key] != source.knownSource else { return }
        config.knownSources[key] = source.knownSource
    }

    /// 記録した入力元を、ルールの対象デバイスの初期値にする。
    /// Karabiner の仮想デバイスは元のデバイスを区別できないので「すべてのデバイス」にしておく。
    static func defaultSourceKeys(for source: EventSource) -> [String] {
        guard let key = source.key, !source.isKarabinerVirtualDevice else { return [] }
        return [key]
    }

    // MARK: 表示用の一覧

    var isKarabinerActive: Bool {
        isDemo ? devices.contains { $0.isKarabinerVirtualDevice } : karabinerRunning
    }

    var sourceEntries: [SourceEntry] {
        var entries: [SourceEntry] = []
        var seen = Set<String>()
        func ruleCount(_ key: String) -> Int { config.rules.filter { $0.sourceKeys.contains(key) }.count }

        for device in devices {
            // Karabiner を止めたあとも残る仮想デバイスは、使われないので一覧に出さない
            if device.isKarabinerVirtualDevice && !isKarabinerActive { continue }
            guard let key = device.key, seen.insert(key).inserted else { continue }
            entries.append(SourceEntry(
                key: key,
                name: config.aliases[key] ?? device.name,
                originalName: device.name,
                detail: device.detail,
                kind: device.kind,
                status: .connected,
                ruleCount: ruleCount(key)
            ))
        }
        let referenced = Set(config.rules.flatMap(\.sourceKeys))
            .union(config.keyMaps.keys.filter { $0 != Config.allKeyboards })
        for key in referenced.sorted() where seen.insert(key).inserted {
            entries.append(entry(forUnconnected: key, ruleCount: ruleCount(key)))
        }
        return entries
    }

    /// ルール編集のデバイス選択に出す一覧（過去に記録した入力元も含む）
    var pickerSources: [SourceEntry] {
        var entries = sourceEntries
        var seen = Set(entries.map(\.key))
        for key in config.knownSources.keys.sorted() where seen.insert(key).inserted {
            entries.append(entry(forUnconnected: key, ruleCount: 0))
        }
        return entries
    }

    private func entry(forUnconnected key: String, ruleCount: Int) -> SourceEntry {
        let known = config.knownSources[key]
        let name = known?.name ?? key
        return SourceEntry(
            key: key,
            name: config.aliases[key] ?? name,
            originalName: name,
            detail: known?.detail ?? "",
            kind: known?.kind ?? .other,
            status: known?.kind == .app ? .software : .disconnected,
            ruleCount: ruleCount
        )
    }

    func sourceName(_ key: String) -> String {
        if let alias = config.aliases[key] { return alias }
        if let device = devices.first(where: { $0.key == key }) { return device.name }
        return config.knownSources[key]?.name ?? key
    }

    func sourceEntry(_ key: String) -> SourceEntry? {
        pickerSources.first { $0.key == key }
    }

    var appEntries: [AppEntry] {
        var counts: [String: Int] = [:]
        for rule in config.rules {
            for bundleID in rule.appBundleIDs { counts[bundleID, default: 0] += 1 }
        }
        return counts
            .map { AppEntry(bundleID: $0.key, name: AppCatalog.shared.name(for: $0.key), ruleCount: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: デモデータ（画面確認用）

    static func demo() -> AppState {
        let state = AppState(demo: true)
        let chrome = "com.google.Chrome", brave = "com.brave.Browser"
        let rules = [
            Rule(note: "ウインドウ／タブを閉じる", input: .mouseButton(6), action: .shortcut(0x0D, .command)),
            Rule(note: "戻る", input: .mouseButton(8), action: .shortcut(0x7B, .command)),
            Rule(note: "進む", input: .mouseButton(9), action: .shortcut(0x7C, .command)),
            Rule(note: "デスクトップを表示", input: .mouseButton(11), action: .shortcut(0x67)),
            Rule(note: "閉じたタブを開き直す", input: .mouseButton(4), action: .shortcut(0x11, [.shift, .command]), appBundleIDs: [chrome, brave]),
            Rule(note: "デベロッパーツール", input: .mouseButton(10), action: .shortcut(0x6F), appBundleIDs: [chrome, brave]),
            Rule(isEnabled: false, note: "マウス側の 5 は捨てる", sourceKeys: ["hid:046d:c539"], input: .key(0x17), action: .block),
        ]
        let keyboardRules = [
            Rule(note: "英数に切り替え", input: .modifierTap(0x37), action: .shortcut(0x66)),
            Rule(note: "かなに切り替え", input: .modifierTap(0x36), action: .shortcut(0x68)),
            Rule(note: "HHKB 風の矢印", input: .key(0x29), modifiers: .rightShift, action: .shortcut(0x7B), repeats: true, passesModifiers: true),
        ]
        state.config = Config(
            rules: rules + keyboardRules,
            aliases: ["hid:046d:c539": "G604"],
            keyMaps: [
                Config.allKeyboards: [KeySwap(from: .keyboard(0x39), to: .keyboard(0xE3))],
                "hid:04fe:0021": [
                    KeySwap(from: .keyboard(0xE3), to: .keyboard(0xE2)),
                    KeySwap(from: .keyboard(0xE0), to: .keyboard(0xE3)),
                    KeySwap(from: .keyboard(0xE2), to: .keyboard(0xE0)),
                    KeySwap(from: .keyboard(0xE6), to: .keyboard(0xE4)),
                ],
            ],
            windowMove: WindowMoveSettings(isEnabled: true, modifiers: [.control, .option])
        )
        state.keyMapActiveSources = ["hid:04fe:0021"]
        state.devices = [
            .hid(vendorID: 0x046D, productID: 0xC539, product: "USB Receiver", transport: "USB", isPointer: true, isKeyboard: true),
            .hid(vendorID: 0x04FE, productID: 0x0021, product: "HHKB-Hybrid", transport: "USB", isPointer: false, isKeyboard: true),
            .hid(vendorID: 0x05AC, productID: 0x024F, product: "Karabiner DriverKit VirtualHIDKeyboard 1.8.0", transport: "", isPointer: false, isKeyboard: true),
            .hid(vendorID: 0x16C0, productID: 0x27DA, product: "Karabiner DriverKit VirtualHIDPointing 1.8.0", transport: "", isPointer: true, isKeyboard: false),
        ]
        state.accessibilityGranted = true
        state.engineRunning = true
        state.fireCounts = [rules[0].id: 12, rules[1].id: 5, rules[2].id: 3]
        let pointing = state.devices[3]
        let keyboard = state.devices[2]
        state.monitorEntries = [
            MonitorEntry(id: 1, date: Date().addingTimeInterval(-9), input: .mouseButton(6), modifiers: [], source: pointing, appBundleID: brave, outcome: .remapped(ruleID: rules[0].id, action: rules[0].action)),
            MonitorEntry(id: 2, date: Date().addingTimeInterval(-7), input: .mouseButton(5), modifiers: [], source: pointing, appBundleID: brave, outcome: .passed),
            MonitorEntry(id: 3, date: Date().addingTimeInterval(-4), input: .key(0x0D), modifiers: .command, source: keyboard, appBundleID: brave, outcome: .passed),
            MonitorEntry(id: 4, date: Date().addingTimeInterval(-2), input: .mouseButton(8), modifiers: [], source: pointing, appBundleID: "com.apple.finder", outcome: .remapped(ruleID: rules[1].id, action: rules[1].action)),
        ]
        return state
    }
}
