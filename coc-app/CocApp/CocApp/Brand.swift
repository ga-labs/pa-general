import SwiftUI

/// The colors of greenanalyticslabs.com. What can be tapped has the accent color (Assets): a lighter olive, because the
/// website's looks black in small text, and lime in dark mode.
extension Color {
    /// #33460E: behind white and lime.
    static let brandOlive = Color(red: 0x33 / 255, green: 0x46 / 255, blue: 0x0E / 255)
    /// #C2D360: for shapes, and behind dark text. Too light for text on white.
    static let brandLime = Color(red: 0xC2 / 255, green: 0xD3 / 255, blue: 0x60 / 255)
}

/// The one thing to do next on a screen, as wide as the form.
struct MainButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.bold())
            .frame(maxWidth: .infinity, minHeight: 32)
            .padding(.vertical, 10)
            .foregroundStyle(!isEnabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(scheme == .dark ? Color.brandOlive : .white))
            .background(!isEnabled ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(scheme == .dark ? Color.brandLime : .brandOlive),
                        in: .rect(cornerRadius: 14))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(.rect)
    }
}

extension View {
    /// For a button that is a row of a form.
    func mainButtonRow() -> some View {
        buttonStyle(MainButtonStyle()).listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}

/// The hexagon of the logo, standing on its point.
struct Hexagon: InsettableShape {
    var inset = 0.0

    func path(in rect: CGRect) -> Path {
        let radius = min(rect.height / 2, rect.width / sqrt(3)) - inset
        return Path { path in
            path.addLines((0..<6).map { corner in
                let angle = Double(corner) * .pi / 3 - .pi / 2
                return CGPoint(x: rect.midX + radius * cos(angle), y: rect.midY + radius * sin(angle))
            })
            path.closeSubpath()
        }
    }

    func inset(by amount: CGFloat) -> Hexagon { Hexagon(inset: inset + amount) }
}
