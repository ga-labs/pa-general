import CocCore
import SwiftUI

/// What the list leads to.
enum Screen: Hashable {
    /// With the package id.
    case coc(String)
    case archive
}

/// The first screen: the COCs saved on this iPad.
struct CocListView: View {
    let enrollment: Enrollment
    @State private var library = CocLibrary()
    @State private var opened: [Screen] = []
    @State private var showsDevice = false
    @State private var showsDownload = false
    @State private var toDelete: CocPackage?
    @State private var deleteProblem: String?
    @State private var archiveProblem: String?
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
                        section("Sent", library.packages.filter { $0.sendStatus.isDone && !$0.isArchived })
                        if !library.archived.isEmpty {
                            NavigationLink(value: Screen.archive) {
                                LabeledContent { Text("\(library.archived.count)") } label: { Label("Archived", systemImage: "archivebox") }
                            }
                        }
                    }
                }
            }
            // the files can't be read while the iPad is locked
            .onChange(of: scenePhase, initial: true) {
                guard scenePhase == .active else { return }
                library.load()
                Task { await library.removeExpired(isOpen: { opened.contains(.coc($0)) }, isOnOrder: isOnOrder) }
            }
            .navigationTitle("Chain of Custody")
            .navigationDestination(for: Screen.self) { screen in
                switch screen {
                case .coc(let id):
                    if let package = library[id] { CocView(package, write: library.save, send: SendModel.live(enrollment)) }
                case .archive:
                    ArchiveView(library: library) { package in archiving { try library.putBack(package) } }
                }
            }
            .toolbar { toolbar }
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
            .alert("The COC wasn't moved", isPresented: isPresent($archiveProblem), presenting: archiveProblem) { _ in
            } message: { Text($0) }
            .sheet(isPresented: $showsDevice) { DeviceView(enrollment: enrollment) }
            .sheet(isPresented: $showsDownload) {
                DownloadView(locations: enrollment.locations, model: downloadModel()) { id in
                    lastLocation = library[id]?.location ?? ""
                    opened = [.coc(id)]
                }
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) { AppLogo(size: 36) }.withoutBackground()
        ToolbarItemGroup {
            Button("This iPad", systemImage: "ipad") { showsDevice = true }
            Button("Download an order", systemImage: "square.and.arrow.down") { showsDownload = true }
                .disabled(enrollment.locations.isEmpty)
        }
    }

    @ViewBuilder private func section(_ title: String, _ packages: [CocPackage]) -> some View {
        if !packages.isEmpty {
            Section(title) {
                ForEach(packages, id: \.packageId) { package in
                    NavigationLink(value: Screen.coc(package.packageId)) {
                        CocRow(package: package, isOlderCopy: library.isOlderCopy(package))
                    }
                    .swipeActions(allowsFullSwipe: false) {
                        // not the destructive role: it takes the row away before the question is answered
                        if package.canRemove { Button("Delete", systemImage: "trash") { toDelete = package }.tint(.red) }
                        if package.isComplete {
                            Button("Archive", systemImage: "archivebox") { archiving { try library.archive(package) } }.tint(.brandOlive)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var unreadable: some View {
        if !library.unreadable.isEmpty {
            Section {
                ForEach(library.unreadable) { file in
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(file.name, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                            Text(file.reason).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        ExportButton(title: "Export", file: ExportedFile(name: file.name) { [url = file.file] in try Data(contentsOf: url) })
                            .buttonStyle(.borderless)
                    }
                }
            } header: {
                Text("Can't Be Read")
            } footer: {
                Text("Tell the admin, and don't delete the app: this may be the only copy of a COC. Export it for the admin with AirDrop or Files.")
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

    private func archiving(_ move: () throws -> Void) {
        do { try move() } catch { archiveProblem = error.localizedDescription }
    }

    /// Throws when that can't be found out now.
    private func isOnOrder(_ package: CocPackage) async throws -> Bool {
        guard let location = package.location, enrollment.locations.contains(location), let name = package.sync.pdf?.fileName else {
            throw CancellationError()
        }
        do {
            return try await RelayClient(enrollment, location: location).isAttached(name, toOrder: package.document.order.id)
        } catch let error as QBenchError where error.code == .qbenchRejected && error.status == 404 {
            return false  // the order itself is gone
        }
    }

    private func downloadModel() -> DownloadModel {
        let last = enrollment.locations.contains(lastLocation) ? lastLocation : enrollment.locations.first
        return DownloadModel(library: library, location: last ?? "") { [enrollment] order, location in
            let client = RelayClient(enrollment, location: location)
            async let submitted = client.submittedCOCs(ofOrder: order.id)
            // first: it says what is wrong when there is no such order
            let package = try await client.download(order, appVersion: Bundle.main.shortVersion).package
            return try await DownloadModel.Downloaded(package: package, submitted: submitted)
        }
    }
}
