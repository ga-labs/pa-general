import XCTest
@testable import CocCore

final class JSONTests: XCTestCase {
    func roundTrip(_ text: String) throws -> String {
        try String(decoding: JSONValue(text: text).data(), as: UTF8.self)
    }

    func testEveryGoldenFileComesBackByteForByte() throws {
        let files = try Golden.allFiles()
        XCTAssertGreaterThan(files.count, 60)
        for path in files { try assertSameFile(Golden.json(path), path) }
    }

    func testNumbersKeepTheirSpelling() throws {
        for number in ["5", "5.0", "4.30", "-0", "1e5", "1.5E-3", "12345678901234567890123"] {
            XCTAssertEqual(try roundTrip(number), number)
        }
        XCTAssertNotEqual(try JSONValue(text: "5"), try JSONValue(text: "5.0"))
    }

    func testTextAndEscapes() throws {
        XCTAssertEqual(try JSONValue(text: #""a\"\\\/\b\f\n\r\t\u00e9\ud83c\udf4b""#),
                       .string("a\"\\/\u{8}\u{c}\n\r\t\u{e9}\u{1F34B}"))
        XCTAssertEqual(try roundTrip(#""\u0001\u001f\r\n""#), #""\u0001\u001f\r\n""#)
        // the same letter as one code point and as two: neither is turned into the other
        for text in ["\"\u{e9}\"", "\"e\u{301}\"", "\"\u{feff}x\""] {
            XCTAssertEqual(Array(try roundTrip(text).utf8), Array(text.utf8))
        }
    }

    func testObjectsKeepTheirOrder() throws {
        XCTAssertEqual(try roundTrip(#"{"b": 1, "a": {}, "c": [], "b": 2}"#), #"{"b":2,"a":{},"c":[]}"#)
        XCTAssertEqual(try JSONValue(text: #"{"a":1,"b":2}"#), try JSONValue(text: #"{"b":2,"a":1}"#))
    }

    func testBadInputIsRefused() {
        let bad = ["", " ", "{", "[1,", "[1,]", "{\"a\"}", "{\"a\":1,}", "{a:1}", "01", "1.", ".5", "+1", "-", "1e", "NaN",
                   "tru", "nul", "'a'", "\"a", "\"\\x\"", "\"\\u12\"", "\"\\ud83c\"", "\"\\ud83c\\u0041\"", "\"\\udf4b\"",
                   "\"\n\"", "1 2", "{} x", String(repeating: "[", count: 100_000)]
        for text in bad { XCTAssertThrowsError(try JSONValue(text: text), String(text.prefix(20))) }
        XCTAssertThrowsError(try JSONValue(data: Data([0x22, 0xFF, 0x22])), "invalid UTF-8")
    }

    /// The checks of text() in tools/test_coc_build.py, and the cases that differ between languages.
    func testDisplayText() throws {
        let cases: [(String, String?)] = [
            (#"["Ethanol", "Butane"]"#, "Ethanol, Butane"), ("[]", nil), (#"["", null]"#, nil),
            ("true", "Yes"), ("false", nil), ("null", nil), (#""  ""#, nil), (#"" a\u00a0\r\n""#, "a"),
            ("0", "0"), ("5", "5"), ("5.0", "5.0"), ("4.3", "4.3"), ("4.30", "4.3"), ("0.05", "0.05"),
            ("0.00001", "1e-05"), ("1234567.5", "1234567.5"), ("[1, 2.0]", "1, 2.0"),
        ]
        for (json, expected) in cases { XCTAssertEqual(try JSONValue(text: json).text, expected, json) }
    }

    func testOrderedMap() {
        var map: OrderedMap<Int> = ["b": 1, "a": 2]
        map["b"] = 3
        map["c"] = 4
        map["a"] = nil
        map["missing"] = nil
        XCTAssertEqual(map.keys, ["b", "c"])
        XCTAssertEqual(map.values, [3, 4])
        XCTAssertEqual(map.map(\.key), ["b", "c"])
    }
}
