import SwiftUI

/// The app's icon, inside the app. A placeholder drawn after the logo on the website: Logo.imageset, and AppIcon.
struct AppLogo: View {
    let size: CGFloat

    var body: some View {
        Image(.logo).resizable().frame(width: size, height: size).clipShape(.rect(cornerRadius: size * 0.225, style: .continuous))
            .accessibilityHidden(true)
    }
}

extension ToolbarItem where ID == () {
    /// Without the glass that newer versions put behind buttons: this one isn't a button.
    @ToolbarContentBuilder func withoutBackground() -> some ToolbarContent {
        if #available(iOS 26, *) { sharedBackgroundVisibility(.hidden) } else { self }
    }
}
