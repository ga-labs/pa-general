import SwiftUI

extension View {
    /// Says so when an edit couldn't be saved, and keeps the COC open until it is.
    func showsSaveProblem(of editor: CocEditor) -> some View { modifier(SaveProblem(editor: editor)) }
}

private struct SaveProblem: ViewModifier {
    let editor: CocEditor
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden(editor.problem != nil)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let problem = editor.problem {
                    HStack {
                        Label("Your last changes are not saved. \(problem)", systemImage: "exclamationmark.triangle.fill")
                        Spacer()
                        Button("Try again", action: editor.save).buttonStyle(.bordered).tint(.white)
                    }
                    .padding()
                    .foregroundStyle(.white)
                    .background(.red)
                }
            }
            // back from Settings, perhaps, with storage freed
            .onChange(of: scenePhase) { if scenePhase == .active, editor.problem != nil { editor.save() } }
    }
}
