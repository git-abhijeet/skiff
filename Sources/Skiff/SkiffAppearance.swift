import SwiftUI

enum SkiffPalette {
    static let background = Color(red: 0.031, green: 0.055, blue: 0.110)
    static let surface = Color(red: 0.071, green: 0.114, blue: 0.188)
    static let recessed = Color(red: 0.043, green: 0.078, blue: 0.137)
    static let border = Color(red: 0.145, green: 0.208, blue: 0.310)
    static let blue = Color(red: 0.192, green: 0.451, blue: 1)
    static let cyan = Color(red: 0.369, green: 0.831, blue: 1)
}

struct SkiffPanel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(SkiffPalette.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(SkiffPalette.border, lineWidth: 1) }
    }
}

struct SkiffPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.body.weight(.semibold))
            .frame(maxWidth: .infinity).padding(.vertical, 12).padding(.horizontal, 16)
            .foregroundStyle(enabled ? Color.white : Color.secondary)
            .background(enabled ? SkiffPalette.blue.opacity(configuration.isPressed ? 0.75 : 1) : SkiffPalette.border.opacity(0.5), in: RoundedRectangle(cornerRadius: 11))
            .contentShape(RoundedRectangle(cornerRadius: 11))
    }
}

struct SkiffPill: View {
    let title: String
    let symbol: String
    var body: some View {
        Label(title, systemImage: symbol).font(.caption.weight(.semibold))
            .foregroundStyle(SkiffPalette.cyan).padding(.horizontal, 11).padding(.vertical, 7)
            .background(SkiffPalette.cyan.opacity(0.09), in: Capsule())
    }
}
