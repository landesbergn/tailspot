//
//  CatchFieldLifecycleTests.swift
//  TailspotTests
//
//  Every optional field on `Catch` is nil on rows made before the field
//  existed. This makes the author of a new one say what happens to those
//  rows. Past bug (1e5d7dd9): `typecode` was added with no answer, and older
//  catches kept messy names until each one was opened.
//

import SwiftData
import Testing
@testable import Tailspot

@Suite("Catch fields on older rows")
struct CatchFieldLifecycleTests {

    private enum OldRows {
        /// Filled in for existing rows, by this code.
        case filledBy(String)
        /// Stays nil on them for good, and readers treat nil as this.
        case staysNil(String)
    }

    private static let decisions: [String: OldRows] = {
        var out: [String: OldRows] = [:]
        func set(_ names: String..., to decision: OldRows) { for n in names { out[n] = decision } }
        set("typecode", "registration", "manufacturer", "model", "operatorName",
            to: .filledBy("CatchBackfill.applyMetadata, when the Hangar opens"))
        set("originIcao", "destIcao", "originIata", "destIata", "originName", "destName",
            to: .filledBy("CatchBackfill.applyRoute, when the Hangar opens"))
        set("photoFocusX", "photoFocusY",
            to: .filledBy("CatchBackfill.backfillPhotoFocus, when the Hangar opens"))
        set("pressSize", to: .filledBy("HangarBackgroundWork.pressSizeFixes, at launch"))
        set("placeName", "country", to: .filledBy("CatchDetailView, when the catch is opened"))
        set("serverUuid", "uploadedAt", to: .filledBy("CatchUploader, at launch"))
        set("guessRecreditedAt", to: .filledBy("GuessRecreditSweep"))
        set("serverTypecode", "serverRarity", "serverPoints", "serverFirstOfType",
            "serverGuessCorrect", "serverPressSize", "serverSyncedAt",
            to: .filledBy("ServerScoreReconcile, daily"))
        set("caughtDayKey", to: .staysNil("worked out from caughtAt by Streaks.dayKey(for:)"))
        set("rarity", "aircraftType", to: .staysNil("worked out by resolvedRarity / resolvedType"))
        set("altitudeMeters", "velocityMps", "category", "callsign",
            to: .staysNil("not recorded at the catch, and can't be known later"))
        set("photoFilename", to: .staysNil("no photo"))
        set("captureDiagnosticsJSON", to: .staysNil("debugging only; uploads as unverifiable"))
        set("guessKind", "guessValue", "guessCorrect", to: .staysNil("no bonus round"))
        set("notableKind", "notableLabel", "notableName",
            to: .staysNil("not notable; an older catch never gains the flag, on purpose"))
        set("phoneTypecode", "phoneModel", "phoneManufacturer", "phoneAircraftType",
            to: .staysNil("the server never replaced the phone's type"))
        set("suspectReason", to: .staysNil("retired field, always nil on new rows"))
        return out
    }()

    @Test("a new optional field needs a decision about the rows that predate it")
    func everyOptionalFieldHasADecision() throws {
        let entity = try #require(Schema([Catch.self]).entities.first { $0.name == "Catch" })
        let optional = Set(entity.attributes.filter(\.isOptional).map(\.name))
        #expect(optional.subtracting(Self.decisions.keys).sorted() == [],
                "new fields: add each to `decisions`, with a backfill if older catches need one")
        #expect(Set(Self.decisions.keys).subtracting(optional).sorted() == [],
                "no longer an optional field: remove it from `decisions`")
    }
}
