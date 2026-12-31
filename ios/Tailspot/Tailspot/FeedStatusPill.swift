//
//  FeedStatusPill.swift
//  Tailspot
//
//  What the AR view's low status pill says about the feed, or nil when the
//  feed has nothing to say (planes in view, no error) and the slot is free
//  for the steering pill.
//

import Foundation

struct FeedStatusPill: Equatable {
    let text: String
    /// Errors (transport, backend down) as opposed to scanning / empty sky.
    let isError: Bool

    /// Shown when nothing is in view, OR whenever the feed is erroring, even
    /// with planes still on screen (error-copy pass, 2026-08-14):
    /// extrapolated labels keep gliding on stale data during an outage, and
    /// catching against 90-second-old positions with no warning undercuts
    /// "is the catch real?". The error text wins, so this never says "NO
    /// PLANES" over visible planes.
    static func resolve(planesInView: Bool, feed: ADSBManager) -> FeedStatusPill? {
        guard !planesInView || feed.lastError != nil else { return nil }
        // The pill renders the ErrorCopy-mapped message ("NO INTERNET —
        // RETRYING" / "WEAK CONNECTION — RETRYING" / "TAILSPOT
        // UNREACHABLE — RETRYING"), never the raw transport string — that
        // stays in `lastError`.
        if let message = feed.lastErrorUserMessage {
            return FeedStatusPill(text: message.uppercased(), isError: true)
        }
        if feed.lastFetched == nil { return FeedStatusPill(text: "SCANNING SKY…", isError: false) }
        // Polls failing inside the cold-start grace with only stale
        // data (back from background): say so, rather than a stale
        // "N NEARBY" count or an error that may clear in seconds.
        if feed.isReconnecting { return FeedStatusPill(text: "RECONNECTING…", isError: false) }
        // Traffic that IS there, just below the horizon or too far to see.
        // Grounded planes are excluded: they're parked. count(where:)
        // tallies without an intermediate array (hot path, every empty-sky
        // frame).
        let nearby = feed.observed.count(where: { !$0.grounded })
        return FeedStatusPill(
            text: nearby > 0 ? "NO PLANES IN VIEW · \(nearby) NEARBY" : "NO PLANES NEARBY",
            isError: false)
    }
}
