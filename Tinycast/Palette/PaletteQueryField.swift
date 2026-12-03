import SwiftUI

struct PaletteQueryField: View {
    @Environment(PaletteState.self) private var palette
    @Environment(\.metrics) private var metrics
    @State private var hidingPrompt = false
    let prompt: String
    let focus: FocusState<Bool>.Binding
    let compact: Bool
    let panel: PalettePanel?
    let expand: () -> Void

    var body: some View {
        TextField("", text: Binding(get: { palette.query }, set: { edit($0) }))
            .textFieldStyle(.plain)
            .font(metrics.typography.searchField)
            .tint(Theme.Colors.textPrimary)
            .focused(focus)
            .frame(maxHeight: .infinity)
            .background(alignment: .leading) {
                if !hidingPrompt, palette.query.isEmpty, !palette.isComposing {
                    Text(prompt)
                        .font(metrics.typography.searchField)
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                }
            }
    }

    private func edit(_ text: String) {
        guard compact, !palette.isComposing, PaletteState.isBlankQuery(palette.query),
            !PaletteState.isBlankQuery(text)
        else {
            palette.query = text
            return
        }
        // Commit the native glyph before ranking and laying out its results.
        if palette.query.isEmpty {
            hidingPrompt = true
            panel?.commitInputFrame()
        }
        palette.selection = 0
        palette.query = PaletteState.singleLineQuery(text)
        hidingPrompt = false
        expand()
        panel?.commitInputFrame()
    }
}
