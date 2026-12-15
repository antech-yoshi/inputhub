import AppKit
import InputHubCore

/// 設定ファイル（~/Library/Application Support/InputHub/config.json）の読み書き
enum ConfigStore {
    static var directory: URL {
        // 動作確認用に、環境変数で保存先を差し替えられる
        if let override = ProcessInfo.processInfo.environment["INPUTHUB_CONFIG_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("InputHub", isDirectory: true)
    }

    static var fileURL: URL { directory.appendingPathComponent("config.json") }

    static func load() -> Config {
        guard let data = try? Data(contentsOf: fileURL) else { return Config() }
        do {
            return try Config.decode(from: data)
        } catch {
            // 読めない設定は上書きせず、別名で残しておく
            let stamp = Int(Date().timeIntervalSince1970)
            let backup = directory.appendingPathComponent("config.unreadable-\(stamp).json")
            try? FileManager.default.copyItem(at: fileURL, to: backup)
            NSLog("InputHub: 設定を読み込めませんでした (%@)。%@ に退避しました。", "\(error)", backup.path)
            return Config()
        }
    }

    static func save(_ config: Config) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try config.encoded().write(to: fileURL, options: .atomic)
        } catch {
            NSLog("InputHub: 設定を保存できませんでした (%@)", "\(error)")
        }
    }
}

/// アプリの表示名とアイコン（bundle identifier から引く）
final class AppCatalog {
    static let shared = AppCatalog()

    private var names: [String: String] = [:]
    private var icons: [String: NSImage] = [:]

    private func url(for bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    func name(for bundleID: String) -> String {
        if let cached = names[bundleID] { return cached }
        var name = bundleID
        if let url = url(for: bundleID) {
            let display = FileManager.default.displayName(atPath: url.path)
            name = display.hasSuffix(".app") ? String(display.dropLast(4)) : display
        }
        names[bundleID] = name
        return name
    }

    func icon(for bundleID: String) -> NSImage? {
        if let cached = icons[bundleID] { return cached }
        guard let url = url(for: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icons[bundleID] = icon
        return icon
    }

    /// 対象アプリの候補（起動中の通常アプリ）
    func runningApps() -> [(bundleID: String, name: String)] {
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (bundleID: String, name: String)? in
                guard let bundleID = app.bundleIdentifier,
                      bundleID != Bundle.main.bundleIdentifier,
                      seen.insert(bundleID).inserted
                else { return nil }
                return (bundleID, app.localizedName ?? name(for: bundleID))
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Finder からアプリを選んでもらう
    func chooseApp() -> String? {
        let panel = NSOpenPanel()
        panel.title = "対象のアプリを選択"
        panel.prompt = "選択"
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }
}
