import Foundation
import XCTest
@testable import CocCore

/// The files in Golden/ (see its README.md).
enum Golden {
    static let folder = Bundle.module.resourceURL!.appendingPathComponent("Golden")

    static func data(_ path: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(path))
    }

    static func json(_ path: String) throws -> JSONValue { try JSONValue(data: data(path)) }

    static func package(_ name: String) throws -> CocPackage {
        try CocPackage(data: data("push/\(name)/package.json"))
    }

    /// The cases under "build" or "push".
    static func cases(_ kind: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent(kind).path)
            .filter { !$0.hasPrefix(".") }.sorted()
    }

    /// Every JSON file, as a path under Golden/.
    static func allFiles() throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") }.sorted()
    }
}

/// The golden files are written like package files, with a newline at the end.
func assertSameFile(_ json: JSONValue, _ path: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let written = json.data(pretty: true) + Data("\n".utf8)
    XCTAssert(try written == Golden.data(path), "\(path) comes back different", file: file, line: line)
}
