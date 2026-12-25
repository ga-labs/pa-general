import CocCore
import SwiftUI

/// What this iPad is enrolled as, and enrolling it again (after it was blocked, or for other locations).
struct DeviceView: View {
    let enrollment: Enrollment
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Name", value: enrollment.deviceName)
                    LabeledContent("Locations", value: enrollment.locations.joined(separator: ", "))
                    LabeledContent("App version", value: Bundle.main.shortVersion)
                }
                Section {
                    NavigationLink("Enroll again") { EnrollView(done: { dismiss() }) }
                } footer: {
                    Text("Only needed when the admin gives you a new code. The COCs on this iPad stay.")
                }
            }
            .navigationTitle("This iPad")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

extension Bundle {
    /// The version compared with a config's min_app_version.
    nonisolated var shortVersion: String { object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
}
