import AppKit

/// ウィンドウを画面の端に寄せたときに、「ここで修飾キーを離すと、この範囲に並ぶ」ことを示す半透明の枠。
/// クリックは受け取らず、InputHub を前面にもしない。メインスレッドで使う。
final class SnapPreviewOverlay {
    private var window: NSWindow?
    /// 表示と非表示が続けて頼まれたときに、古い「消す」が新しい表示を消してしまわないようにする番号
    private var generation = 0

    /// frame は画面全体の左上が原点の座標。nil なら消す。
    func update(_ frame: CGRect?) {
        generation += 1
        guard let frame else {
            hide()
            return
        }
        let window = self.window ?? makeWindow()
        self.window = window
        // AppKit の座標（メニューバーのある画面の左下が原点）に直す。枠は範囲の少し内側に描く
        let height = CGDisplayBounds(CGMainDisplayID()).height
        let rect = NSRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
            .insetBy(dx: 5, dy: 5)
        window.setFrame(rect, display: true)
        if !window.isVisible {
            window.alphaValue = 0
            window.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            window.animator().alphaValue = 1
        }
    }

    private func hide() {
        guard let window, window.isVisible else { return }
        let current = generation
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.1
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.generation == current else { return }
            window.orderOut(nil)
        })
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        // 「常に手前」のウィンドウよりも上に出す
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)))
        window.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        window.contentView = SnapPreviewView()
        return window
    }
}

private final class SnapPreviewView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 14, yRadius: 14)
        NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
        path.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.85).setStroke()
        path.lineWidth = 3
        path.stroke()
    }
}
