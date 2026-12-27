//
//  Log.swift
//  Tailspot
//
//  Thin wrapper around `os.Logger` so the whole app writes through one
//  subsystem ("com.landesberg.tailspot"), grouped by category. Xcode's
//  console (or a `log stream --predicate
//  'subsystem == "com.landesberg.tailspot"'`) filters on it — without
//  this stable subsystem, the stream would either be
//  unfiltered fire-hose or have to predicate on the bundle ID
//  (which doesn't work cleanly for system-emitted lines). bin/log-tail
//  does NOT show these lines: it tails the device syslog, which carries
//  no `os.Logger` output (see bin/log-start).
//
//  Logger calls are async-safe, free to call from any actor, and
//  zero-cost when the level is filtered out at the unified-logging
//  layer. Use these instead of print().
//

import os

/// `nonisolated` so the Logger statics can be referenced from any
/// isolation context — including nonisolated source clients and
/// background queue callbacks (`AVCapturePhotoCaptureDelegate`).
/// Without this the Xcode 26 default-MainActor isolation makes
/// `Log.adsb.notice(...)` an error in Swift 6 mode when called
/// outside MainActor. `Logger` itself is `Sendable`, so exposing the
/// statics across actors is safe.
nonisolated enum Log {
    static let adsb       = Logger(subsystem: "com.landesberg.tailspot", category: "adsb")
    static let location   = Logger(subsystem: "com.landesberg.tailspot", category: "location")
    static let motion     = Logger(subsystem: "com.landesberg.tailspot", category: "motion")
    static let ui         = Logger(subsystem: "com.landesberg.tailspot", category: "ui")
    /// Analytics client lifecycle, flush summaries, and drop warnings.
    static let analytics  = Logger(subsystem: "com.landesberg.tailspot", category: "analytics")
    /// MetricKit payload receipt: crash counts, hang rate, peak memory.
    static let metrics    = Logger(subsystem: "com.landesberg.tailspot", category: "metrics")
}
