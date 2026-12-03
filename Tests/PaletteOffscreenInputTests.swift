import AppKit
import SwiftUI

@MainActor
private struct QueryFixture: View {
    @FocusState private var focused: Bool
    let panel: PalettePanel
    var body: some View {
        PaletteQueryField(prompt: "Search", focus: $focused, compact: true, panel: panel, expand: {})
            .frame(width: 340, height: 56)
    }
}

@main
@MainActor
struct PaletteOffscreenInputTests {
    static func main() {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.prohibited)
        precondition(app.activationPolicy() == .prohibited)
        let state = PaletteState()
        let panel = PalettePanel(rootView: EmptyView())
        panel.paletteState = state
        let host = NSHostingView(rootView: QueryFixture(panel: panel).environment(state))
        panel.contentView = host
        panel.setContentSize(NSSize(width: 340, height: 56))
        host.layoutSubtreeIfNeeded()
        func field(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField { return field }
            return view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        guard !panel.isVisible, let field = field(in: host), panel.makeFirstResponder(field),
              let editor = panel.firstResponder as? NSTextView else {
            print("The hidden panel did not create its own field editor.")
            exit(1)
        }
        func snapshot() -> Data {
            let rect = editor.bounds
            guard let rep = editor.bitmapImageRepForCachingDisplay(in: rect) else { exit(2) }
            editor.cacheDisplay(in: rect, to: rep)
            guard let pixels = rep.bitmapData else { exit(2) }
            return Data(bytes: pixels, count: rep.bytesPerRow * rep.pixelsHigh)
        }
        for (index, key) in [("s", UInt16(1)), ("c", 8), ("f", 3)].enumerated() {
            let (letter, keyCode) = key
            let blank = snapshot()
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false,
                keyCode: keyCode)!
            let start = ContinuousClock.now
            editor.keyDown(with: event)
            host.layoutSubtreeIfNeeded()
            let drawn = snapshot()
            let duration = start.duration(to: .now)
            guard !app.isActive, !panel.isVisible, !panel.isKeyWindow,
                  state.query == String("scf".prefix(index + 1)), drawn != blank else {
                print("Hidden-window checks failed", index, app.isActive, panel.isVisible, panel.isKeyWindow,
                      "binding", state.query == String("scf".prefix(index + 1)), "pixel change", drawn != blank)
                exit(1)
            }
            print("Local key", letter, "changed the field bitmap in", duration)
        }
        print("Passed with the panel hidden and the test process inactive.")
    }
}
