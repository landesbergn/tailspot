//
//  DebugFocusHeal.swift
//  Tailspot
//
//  Debug builds only. Lets a catch photo whose bracket was drawn off the
//  plane be repaired from the Mac without touching the SwiftData store
//  from outside (the Hangar is local-only, so pushing a store file back
//  to the phone could lose catches).
//
//  The repair has two halves. The repainted JPEG replaces the old one in
//  `Documents/catches/` with `devicectl device copy to`. The crop focus
//  lives in the store, so it comes through this file: put
//  `Documents/focus-heal.json` on the phone,
//
//      [{"photoFilename": "71be16_1797122710.jpg", "x": 0.4597, "y": 0.5021}]
//
//  and the next Hangar open moves each named catch's focus to (x, y),
//  normalized 0…1 in the photo. The file is deleted once every entry has
//  found its catch; until then it stays and is tried again at the next
//  Hangar open, so a repair is never dropped unseen.
//

#if DEBUG
import Foundation
import SwiftData
import os

enum DebugFocusHeal {
    struct Entry: Codable, Equatable {
        var photoFilename: String
        var x: Double
        var y: Double
    }

    static let fileName = "focus-heal.json"

    /// Entries from a heal file's bytes; nil when it isn't valid.
    nonisolated static func entries(from data: Data) -> [Entry]? {
        try? JSONDecoder().decode([Entry].self, from: data)
    }

    /// Moves the focus of every catch an entry names. Out-of-range and
    /// non-finite points are skipped. Returns how many entries found a
    /// catch.
    @discardableResult
    static func apply(_ entries: [Entry], to catches: [Catch]) -> Int {
        var matched = 0
        for entry in entries where (0...1).contains(entry.x) && (0...1).contains(entry.y) {
            var found = false
            for c in catches where c.photoFilename == entry.photoFilename {
                c.photoFocusX = entry.x
                c.photoFocusY = entry.y
                found = true
            }
            if found { matched += 1 }
        }
        return matched
    }

    /// Reads the heal file if there is one, applies it and saves. The
    /// file is removed when it is unreadable or every entry matched.
    static func applyIfPresent(_ catches: [Catch], in context: ModelContext) {
        guard let docs = FileManager.default.urls(for: .documentDirectory,
                                                  in: .userDomainMask).first else { return }
        let url = docs.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return }
        guard let entries = entries(from: data) else {
            Log.ui.error("Focus heal: \(fileName, privacy: .public) is not valid JSON")
            try? FileManager.default.removeItem(at: url)
            return
        }
        let matched = apply(entries, to: catches)
        if matched > 0 { try? context.save() }
        if matched == entries.count { try? FileManager.default.removeItem(at: url) }
        Log.ui.notice("Focus heal: moved \(matched, privacy: .public) of \(entries.count, privacy: .public)")
    }
}
#endif
