//
//  CardPointsSyncRow.swift
//  Tailspot
//
//  Wrench-panel check that the cards and the leaderboard agree (Debug
//  only). The sum of the points the cards show for every uploaded catch
//  (`CardPointsSync.uploadedTotal`) next to this device's all-time
//  leaderboard points. They match once every uploaded catch has the
//  server's answer (ServerScore.swift). The button asks the server for
//  every catch's current answer right now, skipping the daily wait.
//

#if DEBUG
import SwiftUI
import SwiftData

struct CardPointsSyncRow: View {
    @Environment(\.modelContext) private var modelContext
    /// The leaderboard total ProfileScreen caches (-1 = never fetched).
    @AppStorage("tailspot.standing.points") private var cachedServerPoints: Int = -1
    @State private var cardTotal: Int?
    @State private var syncing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(line)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Button(syncing ? "Checking every card…" : "Re-check cards with the server") {
                Task { await syncNow() }
            }
            .disabled(syncing)
            .font(Brand.Font.mono(size: 11, weight: .bold))
            .buttonStyle(.bordered)
            .tint(Brand.Color.cyan)
        }
        .font(Brand.Font.mono(size: 12))
        .foregroundStyle(Brand.Color.textPrimary)
        .task { await refresh() }
    }

    private var line: String {
        let cards = cardTotal.map(String.init) ?? "…"
        guard cachedServerPoints >= 0 else { return "Cards \(cards) · leaderboard not loaded" }
        let verdict: String
        if let cardTotal {
            let gap = cachedServerPoints - cardTotal
            verdict = gap == 0 ? "match" : "off by \(gap)"
        } else {
            verdict = "…"
        }
        return "Cards \(cards) · leaderboard \(cachedServerPoints) · \(verdict)"
    }

    private func refresh() async {
        let container = modelContext.container
        cardTotal = await HangarBackgroundWork.withAllCatches(in: container) {
            CardPointsSync.uploadedTotal($0)
        }
        if let me = try? await TailspotAccountClient().leaderboard(window: .all, limit: 1).me {
            cachedServerPoints = me.points
        }
    }

    private func syncNow() async {
        syncing = true
        defer { syncing = false }
        // Clearing the attempt stamp and asking for a run makes it due now.
        UserDefaults.standard.removeObject(forKey: ServerScoreReconcileManager.lastAttemptAtKey)
        ServerScoreReconcileManager.request()
        await ServerScoreReconcileManager().runIfDue(container: modelContext.container)
        await refresh()
    }
}
#endif
