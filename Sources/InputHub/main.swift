import AppKit
import ServiceManagement

// `InputHub --login-item on|off|status` で、ログイン時の自動起動を切り替えて終了する（画面は出さない）。
// メニューバーの「ログイン時に起動する」と同じ設定。
let arguments = CommandLine.arguments
if let index = arguments.firstIndex(of: "--login-item"), arguments.count > index + 1 {
    do {
        switch arguments[index + 1] {
        case "on": try SMAppService.mainApp.register()
        case "off": try SMAppService.mainApp.unregister()
        default: break
        }
    } catch {
        print("変更できませんでした: \(error.localizedDescription)")
    }
    switch SMAppService.mainApp.status {
    case .enabled: print("ログイン時に起動: オン")
    case .requiresApproval: print("ログイン時に起動: システム設定での許可待ち")
    case .notRegistered: print("ログイン時に起動: オフ")
    case .notFound: print("ログイン時に起動: アプリが見つかりません")
    @unknown default: print("ログイン時に起動: 不明")
    }
    exit(0)
}

// メニューバー常駐アプリとして起動する（設定ウインドウを開いている間だけ Dock に出る）
let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
