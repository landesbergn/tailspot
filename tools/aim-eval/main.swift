//
//  aim-eval: score aim samples pulled from Noah's phone.
//
//  Built by bin/aim-eval from this file plus the app's own AimSample.swift,
//  AimTripod.swift and Geo.swift, so the scorer runs the app's projection code.
//
//  Usage: aim-eval [--list] [--hfov <deg> --vfov <deg>] <file-or-folder>...
//

import Foundation

var paths: [String] = []
var list = false
var hfov: Double?, vfov: Double?
var sawFov = false
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "--list": list = true
    case "--hfov": sawFov = true; hfov = Double(args.isEmpty ? "" : args.removeFirst())
    case "--vfov": sawFov = true; vfov = Double(args.isEmpty ? "" : args.removeFirst())
    default: paths.append(a)
    }
}
let usage = "usage: aim-eval [--list] [--hfov D --vfov D] <file-or-folder>...\n"
if sawFov, hfov == nil || vfov == nil {
    FileHandle.standardError.write(Data(("aim-eval: --hfov and --vfov go together and take a number\n" + usage).utf8))
    exit(2)
}
guard !paths.isEmpty else {
    FileHandle.standardError.write(Data(usage.utf8))
    exit(2)
}

var files: [URL] = []
for p in paths {
    let url = URL(fileURLWithPath: p)
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
        FileHandle.standardError.write(Data("aim-eval: no such path: \(p)\n".utf8))
        exit(1)
    }
    if isDir.boolValue {
        let found = (FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? []).filter { $0.pathExtension == "jsonl" }
        files += found
    } else {
        files.append(url)
    }
}

var samples: [AimSample] = []
var tripodFrames: [TripodFrame] = []
var skipped = 0
for f in files.sorted(by: { $0.path < $1.path }) {
    guard let data = try? Data(contentsOf: f) else { continue }
    // Tripod sessions are their own files with their own line shape.
    if f.lastPathComponent.hasPrefix("tripod-") {
        let decoded = AimJSONL.decode(data, as: TripodFrame.self)
        tripodFrames += decoded.samples
        skipped += decoded.skipped
    } else {
        let decoded = AimJSONL.decode(data)
        samples += decoded.samples
        skipped += decoded.skipped
    }
}
samples.sort { $0.timestamp < $1.timestamp }
print("\(files.count) files" + (skipped > 0 ? ", \(skipped) unreadable lines skipped" : ""))
guard !samples.isEmpty || !tripodFrames.isEmpty else {
    print("No samples yet. Catch or tap some planes on a Debug build, or run a tripod session, then run bin/aim-pull.")
    exit(0)
}

// Tripod sessions: each is solved and reported on its own, since each has
// its own fixed pose.
var tripodVariants: [AimEval.Variant] = [.shipped]
if let hfov, let vfov {
    tripodVariants.append(.init(name: "fov \(hfov)x\(vfov)", baseHfovDeg: hfov, baseVfovDeg: vfov))
}
for (session, frames) in Dictionary(grouping: tripodFrames, by: \.session).sorted(by: { $0.key < $1.key }) {
    for variant in tripodVariants {
        print(AimTripod.text(AimTripod.report(session: session, frames: frames, variant: variant)))
    }
    print("")
}
guard !samples.isEmpty else { exit(0) }

var variants: [AimEval.Variant] = [
    .shipped,
    .init(name: "lens-correct zoom", zoomModel: .tangent),
    .init(name: "learn offset from last 5 catches (15 min)",
          heading: .recentCatches(count: 5, maxAgeSeconds: 900)),
]
if let hfov, let vfov {
    variants.append(.init(name: "fov \(hfov)x\(vfov)", baseHfovDeg: hfov, baseVfovDeg: vfov))
}
print(AimEval.report(variants.map { AimEval.scorecard(samples, variant: $0) }))

// Per-day heading bias: a steady offset shows as a large median with a
// small spread on the same day.
let day = DateFormatter()
day.dateFormat = "yyyy-MM-dd"
print("\nby day (catches with the plane found):")
for (d, group) in Dictionary(grouping: samples, by: { day.string(from: $0.timestamp) })
    .sorted(by: { $0.key < $1.key }) {
    let c = AimEval.scorecard(group)
    func f(_ x: Double?) -> String { x.map { String(format: "%.1f°", $0) } ?? "n/a" }
    print("  \(d)  n=\(c.catchesWithTruth)  error \(f(c.catchMedianDeg))"
        + "  heading bias \(f(c.catchHeadingBiasDeg)) ± \(f(c.catchHeadingSpreadDeg))"
        + "  taps \(c.taps)")
}

if list {
    let t = DateFormatter()
    t.dateFormat = "MM-dd HH:mm:ss"
    print("\ntime            kind       outcome         plane      km    tier    err°   dHead°  dElev°")
    for s in samples {
        let c = AimEval.correction(s)
        func f(_ x: Double?) -> String { x.map { String(format: "%6.1f", $0) } ?? "   n/a" }
        let name = (s.subject?.callsign ?? s.subject?.icao24 ?? "-")
        let cols = [
            t.string(from: s.timestamp),
            s.kind.rawValue.padding(toLength: 10, withPad: " ", startingAt: 0),
            s.outcome.padding(toLength: 15, withPad: " ", startingAt: 0),
            name.padding(toLength: 9, withPad: " ", startingAt: 0),
            f(s.subject.map { $0.slantMeters / 1000 }),
            (s.subject?.tier ?? "-").padding(toLength: 6, withPad: " ", startingAt: 0),
            f(AimEval.errorDeg(s)), f(c?.headingDeg), f(c?.elevationDeg),
        ]
        print(cols.joined(separator: " "))
    }
}
