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
//  normalized 0…1 in the photo, then deletes the file. A name that
//  matches no catch is skipped.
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
    /// non-finite points are skipped. Returns how many catches changed.
    @discardableResult
    static func apply(_ entries: [Entry], to catches: [Catch]) -> Int {
        var changed = 0
        for entry in entries where (0...1).contains(entry.x) && (0...1).contains(entry.y) {
            for c in catches where c.photoFilename == entry.photoFilename {
                c.photoFocusX = entry.x
                c.photoFocusY = entry.y
                changed += 1
            }
        }
        return changed
    }

    /// Reads the heal file if there is one, applies it, saves, and
    /// removes the file so it runs once.
    static func applyIfPresent(_ catches: [Catch], in context: ModelContext) {
        guard let docs = FileManager.default.urls(for: .documentDirectory,
                                                  in: .userDomainMask).first else { return }
        let url = docs.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return }
        defer { try? FileManager.default.removeItem(at: url) }
        guard let entries = entries(from: data) else {
            Log.ui.error("Focus heal: \(fileName, privacy: .public) is not valid JSON")
            return
        }
        let changed = apply(entries, to: catches)
        if changed > 0 { try? context.save() }
        Log.ui.notice("Focus heal: moved \(changed, privacy: .public) of \(entries.count, privacy: .public)")
    }
}
#endif
