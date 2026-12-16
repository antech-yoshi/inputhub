import AppCommon
import AppKit
import Carbon
import Combine
import InputHubCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let state = AppState()
    private var sync: SettingsSync?
    private var statusItem: NSStatusItem?
    private var window: NSWindow?
    private var stateObserver: AnyCancellable?
    private var currentIconName = ""

    // MARK: 起動

    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--snapshot"), arguments.count > index + 1 {
            // 開発用: デモデータで各画面を PNG に書き出して終了する
            Snapshotter.run(outputDirectory: URL(fileURLWithPath: arguments[index + 1]))
            exit(0)
        }

        if let bundleID = Bundle.main.bundleIdentifier {
            let myPID = ProcessInfo.processInfo.processIdentifier
            let alreadyRunning = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .contains { $0.processIdentifier != myPID }
            if alreadyRunning {
                NSLog("InputHub はすでに起動しています。")
                exit(0)
            }
        }

        AppCommon.configure(AppIdentity(
            displayName: "InputHub", appBundleName: "InputHub.app", assetName: "InputHub.zip",
            supportFolderName: "InputHub", settingsName: "InputHub",
            // 更新して起動し直すときは、ウインドウを開かずにメニューバーだけで起動する
            relaunchArguments: ["--no-window"]
        ))
        buildMainMenu()
        setUpStatusItem()
        state.start()
        startSync()
        Updater.shared.start()
        stateObserver = state.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusIcon() }
        updateStatusIcon()

        // ログイン時の自動起動ではウインドウを出さない。ただし許可が無いときは案内のために出す。
        // --no-window を付けると常にメニューバーだけで起動する。
        if arguments.contains("--no-window") { return }
        // --window-move を付けると、「ウィンドウの移動」の画面を開いた状態で起動する
        let opensWindowMove = arguments.contains("--window-move")
        if opensWindowMove { state.selection = .windowMove }
        let automatic = launchedAsLoginItem || launchedRightAfterLogin
        if opensWindowMove || !automatic || !state.accessibilityGranted {
            showMainWindow()
        }
    }

    private var launchedAsLoginItem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == AEEventID(kAEOpenApplication)
        else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
    }

    /// ログインから間もない起動か。ログイン項目として起動されたことを確実に知る方法が無い場合の補助。
    private var launchedRightAfterLogin: Bool {
        var loginTime: TimeInterval?
        setutxent()
        while let entry = getutxent() {
            guard entry.pointee.ut_type == USER_PROCESS else { continue }
            let line = withUnsafeBytes(of: entry.pointee.ut_line) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            if line == "console" { loginTime = TimeInterval(entry.pointee.ut_tv.tv_sec) }
        }
        endutxent()
        guard let loginTime else { return false }
        return Date().timeIntervalSince1970 - loginTime < 120
    }

    // MARK: 設定の同期

    /// ルール・キーの入れ替え・ウィンドウの移動・デバイスの別名を、iCloud Drive でほかの Mac と同じにする。
    /// 「置き換えを有効にする」は Mac ごとの設定なので、同期するファイルには入れない。
    private func startSync() {
        let state = self.state
        let sync = SettingsSync(
            // 古い版の InputHub が読み落とす形に設定を変えたら上げる（古い版は、その設定を読まず、上書きもしない）
            settingsVersion: 1,
            snapshot: {
                guard let data = try? state.config.encoded(),
                      var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                else { return nil }
                object.removeValue(forKey: "isEnabled")
                return try? JSONSerialization.data(withJSONObject: object)
            },
            apply: { data in
                let incoming = try Config.decode(from: data)
                // この版では読めないルールがある（新しい版の InputHub で作った）なら、読める分だけで置き換えない
                let ruleCount = (((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["rules"] as? [Any])?.count ?? 0
                if incoming.version > Config().version || ruleCount > incoming.rules.count {
                    throw NewerSettingsError()
                }
                state.applySyncedConfig(incoming)
            },
            // まだ何も設定していなければ、初めて同期するときに聞かずに iCloud の設定を使う
            isPristine: {
                let config = state.config
                return config.rules.isEmpty && config.keyMaps.isEmpty && config.aliases.isEmpty
                    && config.windowMove == WindowMoveSettings()
            }
        )
        state.onConfigChanged = { [weak sync] in sync?.localDidChange() }
        sync.start()
        self.sync = sync
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        state.shutdown()
    }

    // MARK: ウインドウ

    @objc private func showMainWindow() {
        if window == nil {
            let hosting = NSHostingView(rootView: MainView().environmentObject(state))
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1000, height: 660),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "InputHub"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            window.contentMinSize = NSSize(width: 900, height: 540)
            window.center()
            window.setFrameAutosaveName("InputHubMainWindow")
            // 動作確認用: 利用者が常に手前に表示しているウィンドウに隠れないよう、ウィンドウを手前の層に出す
            if CommandLine.arguments.contains("--float-window") { window.level = .floating }
            window.delegate = self
            self.window = window
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        // ウインドウを閉じたらモニタと記録を止め、Dock からも消してメニューバーだけに戻る
        if state.selection == .monitor { state.selection = .allRules }
        state.setMonitorActive(false)
        state.cancelCapture()
        state.draft = nil
        state.flushPendingSave()
        NSApp.setActivationPolicy(.accessory)
    }

    // MARK: メニューバー

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    private var statusText: String {
        if !state.accessibilityGranted { return "アクセシビリティの許可が必要です" }
        if state.tapFailed { return "入力の監視を開始できません" }
        if let conflict = state.conflicts.first { return conflict.title }
        if !state.config.isEnabled { return "置き換えは停止中" }
        let count = state.config.rules.filter(\.isEnabled).count
        return "動作中（ルール \(count) 件）"
    }

    private func updateStatusIcon() {
        let name: String
        if !state.accessibilityGranted || state.tapFailed || !state.conflicts.isEmpty {
            name = "exclamationmark.triangle.fill"
        } else {
            name = state.config.isEnabled ? "computermouse.fill" : "computermouse"
        }
        guard name != currentIconName, let button = statusItem?.button else { return }
        currentIconName = name
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "InputHub")
        image?.isTemplate = true
        button.image = image
        // アイコンにはヒント（toolTip）を付けない。macOS 27.2 では、メニューバーのアイコンのヒントが画面に残り、付け直すとポインターの位置へ移って、画面の途中に出たままになることがあるため
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let header = NSMenuItem(title: "InputHub: \(statusText)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let toggle = NSMenuItem(title: "置き換えを有効にする", action: #selector(toggleEnabled), keyEquivalent: "")
        toggle.target = self
        toggle.state = state.config.isEnabled ? .on : .off
        menu.addItem(toggle)

        let windowMove = NSMenuItem(title: "修飾キーでウィンドウを動かす", action: #selector(toggleWindowMove), keyEquivalent: "")
        windowMove.target = self
        windowMove.state = state.config.windowMove.isEnabled ? .on : .off
        menu.addItem(windowMove)

        let open = NSMenuItem(title: "設定を開く…", action: #selector(showMainWindow), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())

        let login = NSMenuItem(title: "ログイン時に起動する", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.target = self
        login.state = state.launchAtLogin ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())

        if let syncItem = AppCommonMenu.syncItem() { menu.addItem(syncItem) }
        menu.addItem(AppCommonMenu.updateItem())
        menu.addItem(.separator())

        let quit = NSMenuItem(title: "InputHub を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        menu.addItem(quit)
    }

    @objc private func toggleEnabled() {
        state.config.isEnabled.toggle()
    }

    @objc private func toggleWindowMove() {
        state.config.windowMove.isEnabled.toggle()
    }

    @objc private func toggleLaunchAtLogin() {
        state.setLaunchAtLogin(!state.launchAtLogin)
    }

    // MARK: メインメニュー

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "InputHub について", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(AppCommonMenu.updateItem())
        appMenu.addItem(.separator())
        let open = appMenu.addItem(withTitle: "設定を開く…", action: #selector(showMainWindow), keyEquivalent: ",")
        open.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "InputHub を隠す", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "InputHub を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // テキスト欄でコピー＆ペーストなどのショートカットを使うために必要
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "編集")
        editMenu.addItem(withTitle: "取り消す", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "やり直す", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "カット", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "ウインドウ")
        windowMenu.addItem(withTitle: "閉じる", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "しまう", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }
}

// MARK: - 画面のスナップショット（開発用）

/// デモデータで各画面を描画して PNG に保存する。権限は不要で、実際の入力にも触れない。
enum Snapshotter {
    static func run(outputDirectory: URL) {
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let mainSize = CGSize(width: 1000, height: 660)

        if CommandLine.arguments.contains("--user-config") {
            // 実際の設定ファイルと接続中のデバイスで、初回起動時（許可前）の画面を描く
            let devices = HIDDeviceMonitor()
            devices.start()
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            devices.refresh()
            for dark in [false, true] {
                for (name, selection) in [
                    ("rules", SidebarItem.allRules), ("keymaps", SidebarItem.keyMaps), ("window-move", SidebarItem.windowMove),
                ] {
                    let state = AppState(demo: true)
                    state.config = ConfigStore.load()
                    // Karabiner を止めたあとも残る仮想デバイスは、実際の画面と同じく出さない
                    state.devices = devices.devices.filter { !$0.isKarabinerVirtualDevice }
                    state.accessibilityGranted = true
                    state.engineRunning = true
                    state.keyMapActiveSources = Set(state.devices.compactMap(\.key))
                        .intersection(state.config.keyMaps.keys)
                    state.selection = selection
                    let url = outputDirectory.appendingPathComponent("current-\(name)-\(dark ? "dark" : "light").png")
                    let size = name == "rules" ? CGSize(width: 1000, height: 1010) : mainSize
                    render(AnyView(MainView().environmentObject(state)), size: size, dark: dark, titled: true, to: url)
                }
            }
            return
        }

        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            func save(_ name: String, _ size: CGSize, titled: Bool = true, _ view: some View) {
                let url = outputDirectory.appendingPathComponent("\(name)-\(suffix).png")
                render(AnyView(view), size: size, dark: dark, titled: titled, to: url)
            }

            let rules = AppState.demo()
            save("1-rules", mainSize, MainView().environmentObject(rules))

            let device = AppState.demo()
            device.selection = .source("hid:046d:c539")
            save("2-device", mainSize, MainView().environmentObject(device))

            let monitor = AppState.demo()
            monitor.selection = .monitor
            save("3-monitor", mainSize, MainView().environmentObject(monitor))

            let keyMaps = AppState.demo()
            keyMaps.selection = .keyMaps
            save("7-keymaps", mainSize, MainView().environmentObject(keyMaps))

            let settings = AppState.demo()
            settings.selection = .settings
            save("4-settings", mainSize, MainView().environmentObject(settings))

            let windowMove = AppState.demo()
            windowMove.selection = .windowMove
            save("8-window-move", mainSize, MainView().environmentObject(windowMove))

            // 単押しのルールと同じキーを 1 つだけ選んだときの注意書き
            let windowMoveNotes = AppState.demo()
            windowMoveNotes.selection = .windowMove
            windowMoveNotes.config.windowMove.modifiers = [.leftCommand]
            save("9-window-move-notes", mainSize, MainView().environmentObject(windowMoveNotes))

            let windowMoveOff = AppState.demo()
            windowMoveOff.selection = .windowMove
            windowMoveOff.config.windowMove = WindowMoveSettings()
            save("10-window-move-off", mainSize, MainView().environmentObject(windowMoveOff))

            let editor = AppState.demo()
            let draft = RuleDraft(rule: editor.config.rules[4], isNew: false, capturedSource: editor.devices[3])
            save("5-editor", CGSize(width: 580, height: 680), titled: false,
                 RuleEditorView(draft: draft).environmentObject(editor).background(Color(nsColor: .windowBackgroundColor)))

            let firstRun = AppState.demo()
            firstRun.config.rules = []
            firstRun.accessibilityGranted = false
            firstRun.engineRunning = false
            save("6-first-run", mainSize, MainView().environmentObject(firstRun))
        }
    }

    private static func render(_ view: AnyView, size: CGSize, dark: Bool, titled: Bool, to url: URL) {
        let frame = NSRect(origin: .zero, size: size)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = frame
        let window = NSWindow(
            contentRect: frame,
            styleMask: titled ? [.titled, .fullSizeContentView] : [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        // 画面には見せず、クリックも受けない
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)

        RunLoop.current.run(until: Date().addingTimeInterval(0.7))
        hosting.layoutSubtreeIfNeeded()

        if let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            if let data = bitmap.representation(using: .png, properties: [:]) {
                try? data.write(to: url)
                print("wrote \(url.lastPathComponent)")
            }
        }
        window.orderOut(nil)
    }
}
