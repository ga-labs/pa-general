import CocCore
import SwiftUI

/// The first screen: the COCs saved on this iPad.
struct CocListView: View {
    @State private var packages: [CocPackage] = []
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Group {
                if let problem {
                    ContentUnavailableView("The saved COCs can't be opened", systemImage: "exclamationmark.triangle",
                                           description: Text(problem))
                } else if packages.isEmpty {
                    ContentUnavailableView("No COCs yet", systemImage: "doc.text",
                                           description: Text("Orders you download will be listed here."))
                } else {
                    List(packages, id: \.packageId) { package in
                        Text(package.document.order.displayId ?? package.document.order.id)
                    }
                }
            }
            .navigationTitle("Chain of Custody")
        }
        .onAppear(perform: load)
    }

    private func load() {
        do {
            packages = try PackageStore.standard().contents().packages
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }
}

#Preview { CocListView() }
