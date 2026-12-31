//
//  SourceWiringTests.swift
//  TailspotTests
//
//  Order and call-site rules inside code no unit test can run: the catch
//  pipeline in ContentView (camera, GPS, compass), the capture session and
//  the onboarding prompts. They read the app's own source through `#filePath`,
//  with comments and strings blanked. If one fails after a rename, update the
//  name here; if it fails after a move, the move is the bug it describes.
//

import Foundation
import Testing

/// One Swift source file with comments and string contents blanked out.
private struct SwiftSource {
    let code: String

    static let appFolder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Tailspot")

    init(_ file: String) throws {
        code = Self.blank(try String(contentsOf: Self.appFolder.appendingPathComponent(file), encoding: .utf8))
    }

    /// The app files that mention `text` anywhere (only those are parsed).
    static func files(mentioning text: String) throws -> [(name: String, source: SwiftSource)] {
        let names = try FileManager.default.contentsOfDirectory(atPath: appFolder.path)
            .filter { $0.hasSuffix(".swift") }.sorted()
        #expect(names.count > 100, "the app's source folder was not found")
        return try names.filter {
            try String(contentsOf: appFolder.appendingPathComponent($0), encoding: .utf8).contains(text)
        }.map { ($0, try SwiftSource($0)) }
    }

    /// The text between the braces of the first declaration starting with
    /// `declaration` ("func runCatch(").
    func body(of declaration: String) throws -> String {
        let start = try #require(code.range(of: declaration), "\(declaration) not found")
        let open = try #require(code[start.upperBound...].range(of: "{\n"), "no body for \(declaration)")
        var depth = 0
        var index = open.lowerBound
        while index < code.endIndex {
            if code[index] == "{" { depth += 1 }
            if code[index] == "}" {
                depth -= 1
                if depth == 0 { return String(code[open.upperBound..<index]) }
            }
            index = code.index(after: index)
        }
        throw CocoaError(.formatting)
    }

    /// Comments and string text → spaces. Line comments, block comments,
    /// `"…"` and `"""…"""`, with `\( … )` skipped by counting parentheses.
    private static func blank(_ text: String) -> String {
        let s = Array(text)
        var out = s
        var i = 0
        func at(_ j: Int, _ token: String) -> Bool {
            let t = Array(token)
            return j + t.count <= s.count && Array(s[j..<j + t.count]) == t
        }
        /// Index just past the string literal that starts at `j`.
        func stringEnd(_ j: Int) -> Int {
            let quote = at(j, "\"\"\"") ? "\"\"\"" : "\""
            var k = j + quote.count
            while k < s.count {
                if at(k, "\\(") {
                    var depth = 1
                    k += 2
                    while k < s.count, depth > 0 {
                        if s[k] == "\"" { k = stringEnd(k); continue }
                        if s[k] == "(" { depth += 1 }
                        if s[k] == ")" { depth -= 1 }
                        k += 1
                    }
                } else if s[k] == "\\" {
                    k += 2
                } else if at(k, quote) {
                    return k + quote.count
                } else {
                    k += 1
                }
            }
            return s.count
        }
        while i < s.count {
            var end = i
            if at(i, "//") {
                while end < s.count, !s[end].isNewline { end += 1 }
            } else if at(i, "/*") {
                end = i + 2
                while end < s.count, !at(end, "*/") { end += 1 }
                end = min(end + 2, s.count)
            } else if s[i] == "\"" {
                end = stringEnd(i)
            }
            if end == i { i += 1; continue }
            for k in i..<end where !s[k].isNewline { out[k] = " " }
            i = end
        }
        return String(out)
    }
}

private extension String {
    func offset(of text: String) -> Int? {
        range(of: text).map { distance(from: startIndex, to: $0.lowerBound) }
    }
    func occurrences(of text: String) -> Int { components(separatedBy: text).count - 1 }
}

@Suite("Source wiring")
struct SourceWiringTests {

    // MARK: The catch pipeline

    // Past bug (JA10VA, 2026-07-04): the catch was worked out again seconds
    // after the tap, against a new aim and a new feed, and took a plane
    // 62.6 km away. Also ASA1374 (2026-08-26): the pose was read after the
    // shutter, while the phone was being lowered.
    @Test("after the shutter press, the catch reads the snapshot and never the live aim")
    func pipelineNeverReReadsTheAim() throws {
        let body = try SwiftSource("ContentView.swift").body(of: "func runCatch(")
        let task = try #require(body.range(of: "Task { @MainActor in\n"))
        let snapshot = body[..<task.lowerBound], pipeline = body[task.upperBound...]
        #expect(pipeline.contains("captureJPEG()"), "the wrong Task was found")
        // The snapshot is taken from the live sensors...
        for live in ["adsb.observed", "location.heading", "motion.cameraElevationDeg"] {
            #expect(snapshot.contains(live), "\(live)")
        }
        // ...and nothing after the first wait goes back to them.
        for live in [#/\badsb\.observed\b/#, #/\blocation\.\w+/#, #/\bmotion\.\w+/#,
                     #/[=(,:] *zoom\b(?!:)/#, #/\bcatchMode\b(?!:)/#, #/\bassertedPlanes\b/#] {
            let hits = pipeline.matches(of: live).map { String($0.output) }
            #expect(hits.isEmpty, "live reads after the press: \(hits)")
        }
    }

    // Past bug (#428): a press of several planes waited 1.2-1.8 s for the
    // shutter and a detector search per plane before anything opened.
    @Test("both reveals open before the shutter")
    func revealsOpenBeforeThePipeline() throws {
        let body = try SwiftSource("ContentView.swift").body(of: "func runCatch(")
        let shutter = try #require(body.offset(of: "captureJPEG()"))
        let task = try #require(body.offset(of: "Task { @MainActor in\n"))
        #expect(try #require(body.offset(of: "pendingReveal = PendingReveal(")) < min(task, shutter))
        #expect(try #require(body.offset(of: "presentMultiShell(")) < min(task, shutter))
        let shell = try SwiftSource("ContentView.swift").body(of: "func presentMultiShell(")
        #expect(shell.contains("pendingMultiReveal = PendingMultiReveal("))
        let present = try #require(shell.offset(of: "pendingMultiReveal = PendingMultiReveal("))
        #expect(!shell.prefix(present).contains("await"), "the shell must not wait for anything")
    }

    // Past bug (fix/zero-point-rank): only a return to the foreground
    // uploaded. What `uploadFresh` does is in CatchUploaderBacklogTests.
    @Test("a saved catch starts its upload in the same run")
    func savedCatchStartsItsUpload() throws {
        let body = try SwiftSource("ContentView.swift").body(of: "func runCatch(")
        let save = try #require(body.offset(of: "try modelContext.save()"))
        #expect(try #require(body.offset(of: "CatchUploader.uploadFresh(")) > save)
    }

    // Past bug (build 119): one catch sent its events twice. One call site
    // each, so a second path can't add another.
    @Test("each catch event has one call site")
    func catchEventsHaveOneCallSite() throws {
        for call in ["CatchTelemetry.firePerformed(", "CatchTelemetry.fireUploaded("] {
            let sites = try SwiftSource.files(mentioning: call)
            #expect(sites.reduce(0) { $0 + $1.source.code.occurrences(of: call) } == 1,
                    "\(call) in \(sites.map(\.name))")
        }
    }

    // Past bug (2026-08-21): the reveal worked out its own streak and showed
    // 26 where Profile showed 12. Screens read `Streaks.summary`.
    @Test("only the streak code and the reminder rules compute a streak directly")
    func screensReadStreaksThroughTheSummary() throws {
        let owners = ["Streaks.swift", "StreakCover.swift", "StreakReminders.swift"]
        for (name, source) in try SwiftSource.files(mentioning: "currentStreak(") where !owners.contains(name) {
            let calls = source.code.occurrences(of: "currentStreak(")
            // ContentView's one call is the analytics value, which must never
            // carry the debug override.
            let allowed = source.code.occurrences(of: "let realCurrent = Streaks.currentStreak(")
            #expect(calls == allowed && allowed <= 1, "\(name): use Streaks.summary")
        }
    }

    // MARK: Camera

    // Past bug (2026-07-09): stills came out 1080 px wide, with distant
    // planes too small for the detector. A session with no camera (the
    // simulator, CI) can't be asked, so this checks both settings are made.
    @Test("stills are taken at the sensor's largest size")
    func stillsUseTheFullSensor() throws {
        let camera = try SwiftSource("CameraPreview.swift")
        let setup = try camera.body(of: "func startSession(")
        let added = try #require(setup.offset(of: "session.addOutput(photoOutput)"))
        #expect(try #require(setup.offset(of: "photoOutput.maxPhotoDimensions = ")) > added)
        #expect(setup.contains("supportedMaxPhotoDimensions"))
        #expect(setup.contains(".max(by: { $0.width * $0.height < $1.width * $1.height })"))
        #expect(try camera.body(of: "func capturePhoto(")
            .contains("settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions"))
    }

    // MARK: Onboarding

    // Past bug (v0.1.2): the permissions step explained the prompts and never
    // asked, so iOS asked later, over the camera screen.
    @Test("leaving the permissions step asks for camera and location")
    func permissionsStepAsks() throws {
        let flow = try SwiftSource("OnboardingFlow.swift")
        let advance = try flow.body(of: "func advance(")
        let step = try #require(advance.range(of: "case 1:"))
        let next = try #require(advance.range(of: "case 2:"))
        let leaving = String(advance[step.upperBound..<next.lowerBound])
        #expect(try #require(leaving.offset(of: "requestSystemPermissions()"))
            < (try #require(leaving.offset(of: "step += 1"))))
        let ask = try flow.body(of: "func requestSystemPermissions(")
        #expect(ask.contains("AVCaptureDevice.requestAccess(for: .video)"))
        #expect(ask.contains("requestPermissionAndStart()"))
        #expect(try flow.body(of: "var permissionsStep").contains("permissionRow("))
    }

    // Past bug (PR #67): see HandleSuggestionsTests. The chips start random
    // and are replaced by the server's.
    @Test("the handle chips come from the suggester")
    func handleChipsComeFromTheSuggester() throws {
        let flow = try SwiftSource("OnboardingFlow.swift")
        #expect(flow.code.contains("var handleSuggestions: [String] = HandleSuggestions.randomized("))
        #expect(try flow.body(of: "var handleStep").contains("loadSuggestions()"))
        #expect(try flow.body(of: "func loadSuggestions(").contains("HandleSuggestions.fromServer("))
        #expect(try flow.body(of: "func refreshSuggestions(").contains("HandleSuggestions.fromServer("))
    }

    // MARK: Sharing

    // Past bug (2026-09-21): the share button itself sent
    // `challenge_invite_shared`. ActivityShareSheet's outcome test is in
    // ChallengeScreensLogicTests.
    @Test("the invite share button only opens the sheet")
    func shareButtonSendsNothing() throws {
        let button = try SwiftSource("ChallengeDetailScreen.swift").body(of: "var shareButton")
        #expect(button.contains("showActivity = true"))
        #expect(!button.contains("Analytics."))
    }
}
