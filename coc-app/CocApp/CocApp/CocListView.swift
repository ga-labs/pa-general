import CocCore
import SwiftUI

/// The first screen: the COCs saved on this iPad.
struct CocListView: View {
    let enrollment: Enrollment
    @State private var library = CocLibrary()
    @State private var opened: [String] = []
    @State private var showsDevice = false
    @State private var showsDownload = false
    @AppStorage("location") private var lastLocation = ""

    var body: some View {
        NavigationStack(path: $opened) {
            Group {
                if let problem = library.problem {
                    ContentUnavailableView("The saved COCs can't be opened", systemImage: "exclamationmark.triangle",
                                           description: Text(problem))
                } else if library.packages.isEmpty {
                    ContentUnavailableView("No COCs yet", systemImage: "doc.text",
                                           description: Text("Orders you download will be listed here."))
                } else {
                    List(library.packages, id: \.packageId) { package in
                        NavigationLink(value: package.packageId) {
                            LabeledContent(package.title, value: package.customerName)
                        }
                    }
                }
            }
            .navigationTitle("Chain of Custody")
            .navigationDestination(for: String.self) { id in
                if let package = library[id] { CocView(package: package) }
            }
            .toolbar {
                Button("This iPad", systemImage: "ipad") { showsDevice = true }
                Button("Download an order", systemImage: "square.and.arrow.down") { showsDownload = true }
                    .disabled(enrollment.locations.isEmpty)
            }
            .sheet(isPresented: $showsDevice) { DeviceView(enrollment: enrollment) }
            .sheet(isPresented: $showsDownload) {
                DownloadView(locations: enrollment.locations, model: downloadModel()) { id in
                    lastLocation = library[id]?.location ?? ""
                    opened = [id]
                }
            }
        }
    }

    private func downloadModel() -> DownloadModel {
        let last = enrollment.locations.contains(lastLocation) ? lastLocation : enrollment.locations.first
        return DownloadModel(library: library, location: last ?? "") { [enrollment] order, location in
            try await RelayClient(enrollment, location: location)
                .download(order, appVersion: Bundle.main.shortVersion).package
        }
    }
}

/// One COC. The form comes in stage F.
struct CocView: View {
    let package: CocPackage

    var body: some View {
        Form { OrderSummary(package: package) }
            .navigationTitle(package.title)
            .navigationBarTitleDisplayMode(.inline)
    }
}
