import Foundation

/// A call to QBench through the relay failed.
public struct QBenchError: Error, Equatable, LocalizedError {
    /// The relay's error codes (top of relay/src/relay.py).
    public enum Code: String, Sendable {
        // this iPad: ask the admin
        case deviceUnknown = "device_unknown"
        case deviceBlocked = "device_blocked"
        case locationNotAllowed = "location_not_allowed"
        // enrolling
        case badCode = "bad_code"
        // QBench turned down this one request
        case qbenchRejected = "qbench_rejected"
        // QBench or the relay has a problem: try again later
        case qbenchUnreachable = "qbench_unreachable"
        case qbenchSignInFailed = "qbench_sign_in_failed"
        case qbenchRefused = "qbench_refused"
        case qbenchError = "qbench_error"
        case relayError = "relay_error"
        // set-up mistakes
        case noConfig = "no_config"
        case notFound = "not_found"
        case badRequest = "bad_request"
    }

    /// The HTTP status, or nil when there was no usable answer: a write may or may not have been applied.
    public let status: Int?
    /// nil when the answer didn't come from the relay itself, or has a code this version doesn't know.
    public let code: Code?
    public let message: String

    public init(status: Int?, code: Code? = nil, message: String) {
        self.status = status
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { message }

    /// The rule in coc_push.py's `_step`: whether the rest of a Send would fail too. Otherwise only this one
    /// value was turned down, and the Send goes on.
    public var stopsSend: Bool {
        guard let status else { return true }
        return status >= 500 || [401, 403, 429].contains(status)
    }
}

/// What enrolling gives this iPad. The token is its key to the relay: it belongs in the Keychain.
public struct Enrollment: Codable, Equatable, Sendable, CustomStringConvertible {
    public let relay: URL
    public let deviceToken: String
    public let deviceName: String
    /// The locations this iPad may use.
    public let locations: [String]

    /// The same enrollment at another address, for when the relay has moved.
    public func at(_ relay: URL) -> Enrollment {
        Enrollment(relay: relay, deviceToken: deviceToken, deviceName: deviceName, locations: locations)
    }

    /// Without the token, so that it can't end up in a log.
    public var description: String { "\(deviceName) (\(locations.joined(separator: ", ")))" }
}

/// QBench for one location, through the relay. The same operations as qbench_client.py; the relay signs in.
public struct RelayClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public let location: String
    private let relay: URL
    private let token: String?
    private let transport: Transport

    public init(_ enrollment: Enrollment, location: String) {
        self.init(relay: enrollment.relay, token: enrollment.deviceToken, location: location)
    }

    init(relay: URL, token: String?, location: String, transport: @escaping Transport = RelayClient.overNetwork) {
        self.relay = relay
        self.token = token
        self.location = location
        self.transport = transport
    }

    /// Swaps a one-time code for this iPad's token. If there is no answer, the code may be used up all the same:
    /// the admin then has to block the name and make a new code.
    public static func enroll(relay: URL, code: String) async throws -> Enrollment {
        try await enroll(relay: relay, code: code, transport: overNetwork)
    }

    static func enroll(relay: URL, code: String, transport: @escaping Transport) async throws -> Enrollment {
        let client = RelayClient(relay: relay, token: nil, location: "", transport: transport)
        let answer = try await client.request("POST", "/v1/enroll", body: ["code": .string(code)])
        guard let token = answer["device_token"]?.string, let name = answer["device_name"]?.string,
              let locations = answer["locations"]?.array?.compactMap(\.string) else { throw Self.unreadable }
        return Enrollment(relay: relay, deviceToken: token, deviceName: name, locations: locations)
    }

    // MARK: reads

    /// The location's config as it is published now.
    public func getConfig() async throws -> JSONValue { try await get("config") }

    public func getOrder(_ id: String) async throws -> JSONValue { try await get("order/\(number(id))") }

    public func getCustomer(_ id: String) async throws -> JSONValue { try await get("customers/\(number(id))") }

    public func getContacts(_ customerId: String) async throws -> [JSONValue] {
        guard let contacts = try await get("customers/\(number(customerId))/contacts")["data"]?.array else {
            throw Self.unreadable
        }
        return contacts
    }

    // MARK: writes

    public func updateOrder(_ id: String, _ fields: JSONObject) async throws {
        _ = try await post("order/\(number(id))", fields)
    }

    public func updateSample(_ id: String, _ fields: JSONObject) async throws {
        _ = try await post("sample/\(number(id))", fields)
    }

    /// Returns the new sample's id.
    public func createSample(_ fields: JSONObject) async throws -> String {
        try newId(await post("sample", fields))
    }

    /// Returns the new test's id.
    public func createTest(sampleId: String, assayId: String) async throws -> String {
        try newId(await post("test", ["sample_id": .string(number(sampleId)), "assay_id": .string(number(assayId))]))
    }

    // MARK: the PDF

    public func isAttached(_ fileName: String, toOrder id: String) async throws -> Bool {
        try await attachmentTexts(ofOrder: id).contains(fileName)
    }

    /// Every text in QBench's list of what is attached to an order: the file names are among them.
    func attachmentTexts(ofOrder id: String) async throws -> [String] {
        func texts(_ value: JSONValue) -> [String] {
            switch value {
            case .string(let text): [text]
            case .array(let items): items.flatMap(texts)
            case .object(let object): object.values.flatMap(texts)
            default: []
            }
        }
        return texts(try await get("order/\(number(id))/attachments"))
    }

    /// Where to send the file. Whoever has the link can, so it is never kept or logged.
    public func attachmentLink(_ fileName: String, toOrder id: String) async throws -> URL {
        let answer = try await post("order/\(number(id))/attachments", ["file_name": .string(fileName), "notes": .string("Chain of Custody from the iPad")])
        guard let link = answer["url"]?.string.flatMap(URL.init), link.scheme == "https" || link.host == "127.0.0.1" else { throw Self.unreadable }
        return link
    }

    /// Straight to QBench's file storage: without this iPad's token, and without a Content-Type, as QBench asks.
    public func upload(_ file: Data, to link: URL) async throws {
        var request = URLRequest(url: link, timeoutInterval: 60)
        request.httpMethod = "PUT"
        request.httpBody = file
        let response: URLResponse
        do {
            (_, response) = try await transport(request)
        } catch {
            throw QBenchError(status: nil, message: "No answer to sending the PDF: \(error.localizedDescription)")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw QBenchError(status: status, message: "QBench's file storage turned down the PDF (\(status))")
        }
    }

    // MARK: requests

    private func get(_ path: String) async throws -> JSONValue { try await request("GET", locationPath(path)) }

    private func post(_ path: String, _ body: JSONObject) async throws -> JSONValue {
        try await request("POST", locationPath(path), body: body)
    }

    private func locationPath(_ path: String) throws -> String {
        guard !location.isEmpty, location.utf8.allSatisfy({ byte in
            (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte) || byte == 0x2D  // a-z 0-9 -
        }) else { throw QBenchError(status: 400, code: .badRequest, message: "\"\(location)\" is not a location") }
        return "/v1/\(location)/\(path)"
    }

    /// Ids go into the address, so only digits, as the relay requires too.
    private func number(_ id: String) throws -> String {
        guard (1...18).contains(id.utf8.count), id.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else {
            throw QBenchError(status: 400, code: .badRequest, message: "\"\(id)\" is not a QBench id")
        }
        return id
    }

    private func newId(_ answer: JSONValue) throws -> String {
        guard case .number(let id)? = answer["id"], id.int != nil else { throw Self.unreadable }
        return id.literal
    }

    private func request(_ method: String, _ path: String, body: JSONObject? = nil) async throws -> JSONValue {
        // the token must never travel unencrypted; 127.0.0.1 is for tests on the Mac
        guard relay.scheme == "https" || relay.host == "127.0.0.1" else {
            throw QBenchError(status: 400, code: .badRequest, message: "The relay's address must start with https://")
        }
        let base = relay.absoluteString
        guard let url = URL(string: (base.hasSuffix("/") ? String(base.dropLast()) : base) + path) else {
            throw QBenchError(status: 400, code: .badRequest, message: "The relay's address is not valid")
        }
        var request = URLRequest(url: url, timeoutInterval: 35)  // the relay itself gives up at 30
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = JSONValue.object(body).data()
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let data: Data, response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            throw QBenchError(status: nil, message: "No answer from the relay: \(error.localizedDescription)")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let answer = try? JSONValue(data: data)
        switch status {
        case 200..<300:
            guard let answer else { throw Self.unreadable }
            return answer
        case 400...:
            let error = answer?["error"]
            // without "error" it is from API Gateway, not the relay
            throw QBenchError(status: status, code: error?["code"]?.string.flatMap(QBenchError.Code.init),
                              message: error?["message"]?.string ?? answer?["message"]?.string ?? "The relay answered \(status)")
        default:
            throw Self.unreadable  // a redirect: something other than the relay answered
        }
    }

    /// Counts as no answer: whatever was asked may have been done.
    private static let unreadable = QBenchError(status: nil, message: "The relay's answer could not be read")

    // MARK: network

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral  // keeps no copies of customer data
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration, delegate: RefuseRedirects(), delegateQueue: nil)
    }()

    @Sendable static func overNetwork(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }

    /// The relay never redirects, and the device token must not follow one to another server.
    private final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
