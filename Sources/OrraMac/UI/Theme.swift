import SwiftUI

extension Color {
    /// Orra brand pink, matching the website accent.
    static let orra = Color(red: 0.92, green: 0.16, blue: 0.34)
}

extension View {
    /// Liquid Glass for floating overlays, with the older look before macOS 26.
    @ViewBuilder
    func floatingGlass(
        in shape: some Shape,
        @ViewBuilder fallback: () -> some View
    ) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(content: fallback)
        }
    }
}

/// Brand color on switches only. A window-wide tint also colors every button and menu.
struct OrraToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).tint(.orra)
    }
}

/// System Settings–style rounded square with a white symbol.
struct IconTile: View {
    let systemName: String
    let color: Color
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: [color.opacity(0.85), color], startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}

/// Section title above a rounded inset card. Applied to every GroupBox in the dashboard.
struct CardGroupBoxStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            configuration.label
                .font(.headline)
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            configuration.content
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator))
        }
    }
}

/// Keycap chip, e.g. the dictation hotkey in the Home title.
struct KeyCap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(.title, design: .rounded).weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator))
    }
}
