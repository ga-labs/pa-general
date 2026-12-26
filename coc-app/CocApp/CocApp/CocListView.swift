import CocCore
import SwiftUI

/// The first screen: the COCs saved on this iPad.
struct CocListView: View {
    let enrollment: Enrollment
    @State private var library = CocLibrary()
    @State private var opened: [String] = []
    @State private var showsDevice = false
    @State private var showsDownload = false
    @State private var toDelete: CocPackage?
    @State private var deleteProblem: String?
    @AppStorage("location") private var lastLocation = ""
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack(path: $opened) {
            Group {
                if let problem = library.problem {
                    ContentUnavailableView("The saved COCs can't be opened", systemImage: "exclamationmark.triangle",
                                           description: Text(problem))
                } else if library.packages.isEmpty && library.unreadable.isEmpty {
                    ContentUnavailableView("No COCs yet", systemImage: "doc.text",
                                           description: Text("Orders you download will be listed here."))
                } else {
                    List {
                        unreadable
                        section("To Finish and Send", library.packages.filter { !$0.sendStatus.isDone })
                        section("Sent", library.packages.filter(\.sendStatus.isDone))
                    }
                }
            }
            // the files can't be read while the iPad is locked
            .onChange(of: scenePhase) { if scenePhase == .active { library.load() } }
            .navigationTitle("Chain of Custody")
            .navigationDestination(for: String.self) { id in
                if let package = library[id] { CocView(package, write: library.save, send: SendModel.live(enrollment)) }
            }
            .toolbar {
                Button("This iPad", systemImage: "ipad") { showsDevice = true }
                Button("Download an order", systemImage: "square.and.arrow.down") { showsDownload = true }
                    .disabled(enrollment.locations.isEmpty)
            }
            .alert("Delete this copy?", isPresented: isPresent($toDelete), presenting: toDelete) { package in
                Button("Delete", role: .destructive) { delete(package) }
                Button("Cancel", role: .cancel) {}
            } message: { package in
                Text("\(package.title), \(package.customerName). " + (package.wasEdited
                    ? "What was filled in on this iPad will be lost. Nothing changes in QBench."
                    : "Nothing was filled in. The order can be downloaded again."))
            }
            .alert("The copy wasn't deleted", isPresented: isPresent($deleteProblem), presenting: deleteProblem) { _ in
            } message: { Text($0) }
            .sheet(isPresented: $showsDevice) { DeviceView(enrollment: enrollment) }
            .sheet(isPresented: $showsDownload) {
                DownloadView(locations: enrollment.locations, model: downloadModel()) { id in
                    lastLocation = library[id]?.location ?? ""
                    opened = [id]
                }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ packages: [CocPackage]) -> some View {
        if !packages.isEmpty {
            Section(title) {
                ForEach(packages, id: \.packageId) { package in
                    NavigationLink(value: package.packageId) {
                        CocRow(package: package, isOlderCopy: library.isOlderCopy(package))
                    }
                    .swipeActions(allowsFullSwipe: false) {
                        // not the destructive role: it takes the row away before the question is answered
                        if package.canRemove { Button("Delete", systemImage: "trash") { toDelete = package }.tint(.red) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var unreadable: some View {
        if !library.unreadable.isEmpty {
            Section {
                ForEach(library.unreadable) { file in
                    VStack(alignment: .leading, spacing: 4) {
                        Label(file.name, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        Text(file.reason).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Can't Be Read")
            } footer: {
                Text("Tell the admin, and don't delete the app: this may be the only copy of a COC.")
            }
        }
    }

    private func isPresent<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding { value.wrappedValue != nil } set: { if !$0 { value.wrappedValue = nil } }
    }

    private func delete(_ package: CocPackage) {
        do {
            try library.remove(package)
        } catch {
            deleteProblem = error is ModelError ? "\(error)" : error.localizedDescription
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
