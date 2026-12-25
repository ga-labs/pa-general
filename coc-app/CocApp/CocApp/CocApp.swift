import SwiftUI

@main
struct CocApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup { RootView().environment(model) }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.state {
        case .notEnrolled: EnrollView()
        case .enrolled(let enrollment): CocListView(enrollment: enrollment)
        case .unavailable(let problem):
            ContentUnavailableView {
                Label("This iPad's enrollment can't be read", systemImage: "exclamationmark.triangle")
            } description: {
                Text(problem)
            } actions: {
                Button("Try again", action: model.load)
            }
        }
    }
}
