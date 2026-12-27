//
//  APIContractTests.swift
//  TailspotTests
//
//  The app's half of the cross-language API contract in `contracts/` at the
//  repo root (see contracts/README.md). The backend's half is
//  backend/test/contracts.test.ts.
//
//  Requests: the app's real request types and encoders produce each body,
//  and the body must equal the committed file in `contracts/requests/`. The
//  backend test sends every one of those files to the real route and
//  requires a 2xx. So a change to what the app sends fails here until the
//  file is re-recorded, and the re-recorded file then has to be accepted by
//  the server.
//
//  Responses: every file in `contracts/responses/` is a reply recorded from
//  the real backend routes. Each one is decoded here with the decoder the
//  app uses for that endpoint, and must decode without dropping rows.
//
//  The files are read from the repo through `#filePath`: the simulator
//  shares the Mac's filesystem. A missing directory or file is a failure,
//  never a skip.
//
//  Re-record the request files after an intended change:
//    TEST_RUNNER_UPDATE_CONTRACTS=1 xcodebuild test … \
//      -only-testing:TailspotTests/APIContractTests
//
//  `.serialized`: the URLProtocol stub keeps process-global state.
//

import Foundation
import SwiftData
import Testing
@testable import Tailspot

// MARK: - Network stub

/// Answers every request with one canned reply and records the request, so a
/// real client method can be driven end to end: its request body is read
/// back from `recorded`, and its decoder runs on `reply`.
final class APIContractStubProtocol: URLProtocol {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var reply = Data()
    nonisolated(unsafe) static var recorded: [URLRequest] = []

    static func respond(status: Int, body: Data = Data("{}".utf8)) {
        self.status = status
        self.reply = body
        self.recorded = []
    }

    static var lastBody: Data? { recorded.last?.httpBody }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // URLSession hands a registered URLProtocol the body as a stream.
        var copy = request
        if copy.httpBody == nil, let stream = request.httpBodyStream {
            copy.httpBody = Self.drain(stream)
        }
        Self.recorded.append(copy)
        guard let url = request.url,
              let response = HTTPURLResponse(
                url: url, statusCode: Self.status, httpVersion: "HTTP/1.1", headerFields: nil)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.reply)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func drain(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

// MARK: - Contract files

private enum ContractFiles {
    /// <repo>/contracts, four levels above this file
    /// (ios/Tailspot/TailspotTests/APIContractTests.swift).
    static let root: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("contracts", isDirectory: true)
    }()

    static let requests = root.appendingPathComponent("requests", isDirectory: true)
    static let responses = root.appendingPathComponent("responses", isDirectory: true)

    /// `TEST_RUNNER_UPDATE_CONTRACTS=1` on the xcodebuild command line
    /// reaches the test process as `UPDATE_CONTRACTS=1`.
    static var updating: Bool {
        ProcessInfo.processInfo.environment["UPDATE_CONTRACTS"] == "1"
    }

    static func names(in directory: URL) throws -> Set<String> {
        let all = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        return Set(all.filter { $0.hasSuffix(".json") })
    }

    /// Parsed JSON, so key order and whitespace never matter in a comparison.
    static func parse(_ data: Data) throws -> NSObject {
        let value = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return try #require(value as? NSObject)
    }

    static func pretty(_ data: Data) throws -> String {
        let out = try JSONSerialization.data(
            withJSONObject: try parse(data),
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: out, as: UTF8.self) + "\n"
    }
}

// MARK: - Suite

@Suite("API contracts: app and backend agree on the wire", .serialized)
@MainActor
struct APIContractTests {

    // Fixed values. The backend test's clock is pinned to the same instant
    // (CONTRACT_NOW in backend/test/contracts.test.ts), which is what makes
    // the scheduled challenge start a valid 24 hours ahead.
    private static let now: Double = 1_789_473_600 // 2026-09-15T12:00:00Z
    private static let base = URL(string: "https://contract.tailspot.test")!

    private static func stubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [APIContractStubProtocol.self]
        return URLSession(configuration: config)
    }

    private static func challengesClient() -> ChallengesClient {
        ChallengesClient(baseURL: base, session: stubSession(), tokenProvider: { "contract-token" })
    }

    private static func accountClient() -> TailspotAccountClient {
        TailspotAccountClient(baseURL: base, session: stubSession())
    }

    private static func backendClient() -> TailspotBackendClient {
        TailspotBackendClient(baseURL: base, session: stubSession())
    }

    /// The body a real client method put on the wire.
    private static func sentBody() throws -> Data {
        try #require(APIContractStubProtocol.lastBody, "the client sent no request body")
    }

    // MARK: Requests

    /// Every request body the app sends, by contract file name. Each closure
    /// goes through the app's own request type and encoder; where the body is
    /// built inside a client method, the method runs against the stub and the
    /// body is read off the recorded request.
    private static let requestBodies: [String: @MainActor () async throws -> Data] = [
        // A plane with no callsign, from a row that recorded no pose and no
        // aircraft fix, with no guess: every optional at its "nothing" value,
        // exactly as `CatchUploader` passes them for such a row.
        "catch-upload-minimal.json": {
            let pose = CatchUploadPose.from(diagnosticsJSON: nil)
            let request = UploadCatchRequest(
                catchUuid: "c0000000-0000-4000-8000-000000000001",
                icao24: "ae01ce",
                callsign: Callsign.clean(nil),
                caughtAt: now - 90,
                observer: .init(
                    lat: 37.75, lon: -122.25,
                    headingDeg: pose.headingDeg,
                    elevationDeg: pose.elevationDeg,
                    headingAccuracyDeg: pose.headingAccuracyDeg),
                aircraft: pose.aircraft,
                guess: nil)
            return try JSONEncoder().encode(request)
        },
        "catch-upload-full.json": {
            let request = UploadCatchRequest(
                catchUuid: "c0000000-0000-4000-8000-000000000002",
                icao24: "a1b2c3",
                callsign: "UAL123",
                caughtAt: now - 60,
                observer: .init(
                    lat: 37.75, lon: -122.25,
                    headingDeg: 0, elevationDeg: 15.5, headingAccuracyDeg: 5),
                aircraft: .init(
                    lat: 37.875, lon: -122.25, altitudeMeters: 3000,
                    positionTimestamp: now - 62,
                    trackDeg: 270, verticalRateMps: -3.5),
                guess: .init(kind: "type", value: "B738", localCorrect: true),
                notableClaim: true)
            return try JSONEncoder().encode(request)
        },
        "handle-claim.json": {
            try JSONEncoder().encode(ClaimHandleRequest(handle: "contract_ace"))
        },
        "challenge-create-now.json": {
            APIContractStubProtocol.respond(status: 500)
            _ = try? await challengesClient().create(
                .startingNow(name: "Contract Flyoff", duration: "24h"))
            return try sentBody()
        },
        "challenge-create-scheduled.json": {
            APIContractStubProtocol.respond(status: 500)
            _ = try? await challengesClient().create(.scheduled(
                name: "Contract Weekender",
                at: Date(timeIntervalSince1970: now + 86_400),
                duration: "3d"))
            return try sentBody()
        },
        "push-token-register.json": {
            APIContractStubProtocol.respond(status: 204)
            let client = PushTokenClient(
                baseURL: base, session: stubSession(), build: 150,
                tokenProvider: { "contract-token" })
            try await client.register(
                token: String(repeating: "ab", count: 32), environment: "sandbox")
            return try sentBody()
        },
        "guess-recredit.json": {
            APIContractStubProtocol.respond(status: 500)
            let container = try ModelContainer(
                for: Catch.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            TestContainerRetention.retain(container)
            let context = ModelContext(container)
            let row = Catch(
                icao24: "a1b2c3", callsign: "UAL123", model: nil, manufacturer: nil,
                caughtAt: Date(timeIntervalSince1970: now - 60),
                observerLat: 37.8, observerLon: -122.27, slantDistanceMeters: 9000)
            context.insert(row)
            let sweep = GuessRecreditSweep(
                baseURL: base, session: stubSession(), tokenProvider: { "contract-token" })
            _ = await sweep.send(
                GuessRecreditCandidate(
                    id: row.persistentModelID,
                    serverUuid: "c0000000-0000-4000-8000-000000000003",
                    kind: "route", value: "KSFO", localCorrect: true),
                token: "contract-token")
            return try sentBody()
        },
    ]

    @Test("every request body the app sends matches its committed contract file")
    func requestBodiesMatchContractFiles() async throws {
        var problems: [String] = []
        for name in Self.requestBodies.keys.sorted() {
            let make = try #require(Self.requestBodies[name])
            let produced = try await make()
            let url = ContractFiles.requests.appendingPathComponent(name)
            let committed = try? Data(contentsOf: url)
            if let committed, try ContractFiles.parse(committed).isEqual(try ContractFiles.parse(produced)) {
                continue
            }
            let text = try ContractFiles.pretty(produced)
            if ContractFiles.updating {
                try FileManager.default.createDirectory(
                    at: ContractFiles.requests, withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url)
                continue
            }
            let what = committed == nil ? "is missing" : "no longer matches what the app sends"
            problems.append("""
            contracts/requests/\(name) \(what). If the change is intended, commit this \
            as the file (or re-run with TEST_RUNNER_UPDATE_CONTRACTS=1), then run \
            backend/test/contracts.test.ts to check the server accepts it:
            \(text)
            """)
        }
        #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))")
    }

    @Test("every file in contracts/requests has an encoder in this test")
    func noRequestFileIsUnmapped() throws {
        let onDisk = try ContractFiles.names(in: ContractFiles.requests)
        let unmapped = onDisk.subtracting(Self.requestBodies.keys).sorted()
        #expect(unmapped.isEmpty, """
            These files in contracts/requests have no entry in requestBodies, so nothing \
            proves the app still sends them. Add the encoder or delete the file: \(unmapped)
            """)
    }

    // MARK: Responses

    private static func raw(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func count(_ object: [String: Any], _ key: String) throws -> Int {
        try #require(object[key] as? [Any], "the recorded reply has no \(key) array").count
    }

    private static func decodeUpload(_ data: Data) throws -> UploadCatchResponse {
        let reply = try JSONDecoder().decode(UploadCatchResponse.self, from: data)
        let wire = try raw(data)
        #expect(reply.points == wire["points"] as? Int)
        // The server always sends `notable` (object or null). `.unknown` here
        // would mean the app failed to read what was sent.
        #expect(reply.notable != .unknown)
        #expect((reply.notable.plane != nil) == (wire["notable"] is [String: Any]))
        #expect(reply.pressSize == wire["pressSize"] as? Int)
        return reply
    }

    private static func decodeLeaderboard(_ data: Data) async throws {
        APIContractStubProtocol.respond(status: 200, body: data)
        let board = try await accountClient().leaderboard(window: .week)
        let wire = try raw(data)
        #expect(board.entries.count == (try count(wire, "entries")))
        #expect((board.me != nil) == (wire["me"] is [String: Any]))
        #expect(board.supportsWindows)
        #expect(board.champions?.count == (wire["champions"] as? [Any])?.count)
        #expect(board.monthlyChampions?.count == (wire["monthlyChampions"] as? [Any])?.count)
        if wire["resetsAt"] is String { #expect(board.resetsAtDate != nil) }
    }

    private static func decodeDetail(
        _ data: Data, via call: (ChallengesClient) async throws -> ChallengeDetail, status: Int = 200
    ) async throws {
        APIContractStubProtocol.respond(status: status, body: data)
        let detail = try await call(challengesClient())
        let wire = try raw(data)
        #expect(detail.standings.count == (try count(wire, "standings")))
        #expect(detail.winners.count == (try count(wire, "winners")))
        #expect((detail.me != nil) == (wire["me"] is [String: Any]))
    }

    private static func decodeList(_ data: Data) async throws {
        APIContractStubProtocol.respond(status: 200, body: data)
        let list = try await challengesClient().list()
        let wire = try raw(data)
        #expect(list.open.count == (try count(wire, "open")))
        #expect(list.history.count == (try count(wire, "history")))
        #expect(list.open.count + list.history.count > 0, "the recorded list has no rows to lose")
    }

    /// Every recorded backend reply, by contract file name, with the app's
    /// decoder for that endpoint. A decoder throws, or records an
    /// expectation failure, when the app can no longer read the reply.
    private static let responseDecoders: [String: @MainActor (Data) async throws -> Void] = [
        "device-register.json": { data in
            let reply = try JSONDecoder().decode(RegisterDeviceResponse.self, from: data)
            #expect(!reply.deviceId.isEmpty && !reply.deviceToken.isEmpty)
        },
        "handle-suggestions.json": { data in
            APIContractStubProtocol.respond(status: 200, body: data)
            let suggestions = try await accountClient().suggestHandles()
            #expect(suggestions.count == (try count(try raw(data), "suggestions")))
            #expect(!suggestions.isEmpty)
        },
        "catch-upload-created.json": { data in
            let reply = try decodeUpload(data)
            #expect(!reply.duplicate)
            #expect(reply.rarity != nil && reply.typecode != nil)
        },
        "catch-upload-unresolved.json": { data in
            let reply = try decodeUpload(data)
            #expect(reply.rarity == nil && reply.typecode == nil)
        },
        "catch-upload-duplicate.json": { data in
            let reply = try decodeUpload(data)
            #expect(reply.duplicate)
        },
        "catches-list.json": { data in
            let page = try JSONDecoder().decode(RestoredCatchesResponse.self, from: data)
            let wire = try raw(data)
            #expect(page.catches.count == (try count(wire, "catches")))
            #expect(page.total == page.catches.count)
            #expect(page.catches.contains { $0.callsign == nil && $0.rarity == nil })
            #expect(page.catches.contains { $0.guessKind != nil && $0.notable.plane != nil })
        },
        "guess-recredit.json": { data in
            let wire = try raw(data)
            let correct = try #require(wire["guessCorrect"] as? Bool)
            #expect(GuessRecreditOutcome.classify(status: 200, body: data, retryAfter: nil)
                    == .applied(correct: correct))
        },
        "leaderboard-week.json": { data in try await decodeLeaderboard(data) },
        "leaderboard-month.json": { data in try await decodeLeaderboard(data) },
        "leaderboard-all-anonymous.json": { data in try await decodeLeaderboard(data) },
        "metadata.json": { data in
            APIContractStubProtocol.respond(status: 200, body: data)
            let metadata = try await backendClient().aircraftMetadata(icao24: "a1b2c3")
            #expect(metadata?.typecode != nil)
        },
        "metadata-sparse.json": { data in
            APIContractStubProtocol.respond(status: 200, body: data)
            let metadata = try await backendClient().aircraftMetadata(icao24: "cccccc")
            #expect(metadata != nil)
            #expect(metadata?.typecode == nil)
        },
        "aircraft.json": { data in
            APIContractStubProtocol.respond(status: 200, body: data)
            let planes = try await backendClient().aircraftInBbox(
                lamin: 37.6, lomin: -122.5, lamax: 37.9, lomax: -122.2)
            #expect(planes.count == (try count(try raw(data), "aircraft")))
            #expect(!planes.isEmpty)
        },
        "route.json": { data in
            APIContractStubProtocol.respond(status: 200, body: data)
            let route = try await backendClient().route(forCallsign: "UAL123")
            #expect(route?.originIcao != nil && route?.destIcao != nil)
        },
        "route-none.json": { data in
            APIContractStubProtocol.respond(status: 200, body: data)
            let route = try await backendClient().route(forCallsign: "N12345")
            #expect(route == nil)
        },
        "streak-forgiveness.json": { data in
            let days = try StreakForgivenessClient.decode(data)
            #expect(days.count == (try count(try raw(data), "days")))
            #expect(!days.isEmpty)
        },
        "challenges-config.json": { data in
            APIContractStubProtocol.respond(status: 200, body: data)
            _ = try await challengesClient().config()
        },
        "challenge-create.json": { data in
            try await decodeDetail(data, via: {
                try await $0.create(.startingNow(name: "Contract Flyoff", duration: "24h"))
            }, status: 201)
        },
        "challenge-join.json": { data in
            try await decodeDetail(data, via: { try await $0.join(code: "CONTRACT") })
        },
        "challenge-detail.json": { data in
            try await decodeDetail(data, via: { try await $0.detail(id: "contract") })
        },
        "challenge-detail-finished.json": { data in
            try await decodeDetail(data, via: { try await $0.detail(id: "contract") })
        },
        "challenge-detail-null-creator.json": { data in
            try await decodeDetail(data, via: { try await $0.detail(id: "contract") })
        },
        "challenge-invite-preview.json": { data in
            APIContractStubProtocol.respond(status: 200, body: data)
            let preview = try await challengesClient().invitePreview(code: "CONTRACT")
            #expect(preview.participants.count == (try count(try raw(data), "participants")))
        },
        "challenge-list.json": { data in try await decodeList(data) },
        "challenge-list-finished.json": { data in try await decodeList(data) },
        "challenge-list-null-creator.json": { data in try await decodeList(data) },
        "challenge-catch-log.json": { data in
            APIContractStubProtocol.respond(status: 200, body: data)
            let log = try await challengesClient().catchLog(id: "contract", handle: "contract_bob")
            #expect(log.catches.count == (try count(try raw(data), "catches")))
            #expect(log.catches.contains { $0.rarity == nil })
        },
    ]

    @Test("every recorded backend reply decodes with the app's decoder, losing no rows")
    func recordedRepliesDecode() async throws {
        let onDisk = try ContractFiles.names(in: ContractFiles.responses)
        #expect(!onDisk.isEmpty, "contracts/responses is empty")

        let unmapped = onDisk.subtracting(Self.responseDecoders.keys).sorted()
        #expect(unmapped.isEmpty, """
            These files in contracts/responses have no entry in responseDecoders, so \
            nothing proves the app can read them. Add the decoder: \(unmapped)
            """)
        let missing = Set(Self.responseDecoders.keys).subtracting(onDisk).sorted()
        #expect(missing.isEmpty, """
            These replies have a decoder here but no file in contracts/responses. Record \
            them with UPDATE_CONTRACTS=1 in backend/test/contracts.test.ts: \(missing)
            """)

        for name in onDisk.intersection(Self.responseDecoders.keys).sorted() {
            let decode = try #require(Self.responseDecoders[name])
            let data = try Data(contentsOf: ContractFiles.responses.appendingPathComponent(name))
            do {
                try await decode(data)
            } catch {
                Issue.record("""
                    The app cannot read contracts/responses/\(name), a reply recorded from \
                    the real backend route: \(String(describing: error))
                    """)
            }
        }
    }
}
