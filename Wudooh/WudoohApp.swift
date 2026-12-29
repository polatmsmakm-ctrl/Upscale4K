import SwiftUI

@main
struct WudoohApp: App {
    @StateObject private var library = Library()

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(library)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "ar"))
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

enum Theme {
    static let background = Color(red: 0.067, green: 0.071, blue: 0.078)
    static let card = Color(red: 0.118, green: 0.125, blue: 0.137)
    static let accent = Color(red: 1.0, green: 0.76, blue: 0.28)
    static let onAccent = Color(red: 0.10, green: 0.08, blue: 0.02)
}

/// Keeps "1280×720" in reading order inside Arabic text.
func sizeText(_ width: Int, _ height: Int) -> String { "\u{2066}\(width)×\(height)\u{2069}" }

struct PrimaryButton: ButtonStyle {
    var quiet = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(quiet ? Color.white : Theme.onAccent)
            .background(quiet ? Color.white.opacity(0.12) : Theme.accent, in: RoundedRectangle(cornerRadius: 14))
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.75 : 1)
    }
}
