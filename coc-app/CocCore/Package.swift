// swift-tools-version: 6.0
import PackageDescription

// Download, package file, signing, PDF and Send for the COC app. Apple frameworks only, no UI. See ../PLAN.md, section 2.
let package = Package(
    name: "CocCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "CocCore", targets: ["CocCore"])],
    targets: [
        .target(name: "CocCore"),
        // tries the deployed relay from the Mac; not part of the app
        .executableTarget(name: "coc-smoke", dependencies: ["CocCore"]),
        .testTarget(name: "CocCoreTests", dependencies: ["CocCore"], resources: [.copy("Golden")]),
    ]
)
