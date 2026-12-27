//
//  SettingsScreen.swift
//  Tailspot
//
//  Organised into five sections:
//    SPOTTER   — the handle row, which opens HandleEditSheet (the only
//                real identity setting; everything else that once lived
//                here was a fake affordance and has been removed; see the
//                file's history for the inventory).
//    REMINDERS — the three reminder switches (StreakReminders.swift), each
//                with a line saying what it sends; a permission-denied
//                state (greyed switches under an "Open iOS Settings"
//                button) that heals on return, and a never-asked state
//                (RemindersRowState) that offers "Turn on reminders".
//    UNITS     — altitude (ft / m), speed (kt / mph / km/h) and distance
//                (km / mi) pickers bound to UnitPreferences; every card
//                re-formats live.
//    ABOUT     — Rate Tailspot (the App Store write-review page) and Send
//                feedback (FeedbackMail.swift), then legal links
//                (Privacy Policy, Terms, Attributions —
//                ODbL attribution for adsb.lol data is a licence
//                obligation).
//    DATA SOURCES — static data-source credits, with the tap-to-copy
//                version footer underneath.
//

import SwiftUI
import SwiftData
import UserNotifications
import os

struct SettingsScreen: View {
    @AppStorage(SpotterHandle.storageKey) private var handle: String = SpotterHandle.defaultPlaceholder
    /// Streak-protection reminders (default ON; muting cancels any pending
    /// nudge on the next sync below). Key shared with StreakReminderCenter.
    @AppStorage(StreakReminders.enabledKey) private var streakRemindersEnabled = true
    @AppStorage(ChallengeReminderScheduler.enabledKey) private var challengeRemindersEnabled = true
    @AppStorage(WeeklyRecapReminder.enabledKey) private var weeklyRecapRemindersEnabled = true
    /// Display units. `@Bindable` is Observation's binding bridge — the
    /// pickers write straight into the shared preference (which persists to
    /// UserDefaults itself), and every card reading it re-renders.
    @Bindable private var units = UnitPreferences.shared

    @State private var showHandleSheet = false
    /// System notification permission, re-read on foreground so granting in
    /// iOS Settings heals the row without a relaunch. Optional on purpose:
    /// nil means "not read yet" (the async read in `.task` hasn't returned),
    /// which is different from `.notDetermined` ("iOS never asked"). Starting
    /// at `.notDetermined` flashed "Turn on reminders" for a frame on every
    /// open, even for people who granted permission long ago.
    @State private var notifStatus: UNAuthorizationStatus? = nil
    /// True while the "Turn on reminders" permission request is in flight, so
    /// a double tap can't ask twice (and double-count the permission funnel).
    @State private var requestingReminders = false
    /// "Send feedback" route 1: the in-app Mail draft.
    @State private var showMailCompose = false
    /// "Send feedback" route 3: the copied-address toast (nil = hidden).
    @State private var feedbackToast: String? = nil
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Optional: Settings renders in snapshot harnesses and previews with no
    /// Challenges model in the environment. `@Environment(Type.self)` with an
    /// optional type is Observation's "inject it if it's there" form.
    @Environment(ChallengesModel.self) private var challenges: ChallengesModel?

    #if DEBUG
    /// Snapshot seam — the visual-pass harness can't drive the real
    /// notification-settings read, so it forces the row state here.
    /// nil (production) = live status.
    var _notifStatusOverride: UNAuthorizationStatus? = nil
    #endif

    private var notifDenied: Bool { notifStatus == .denied }

    /// What the REMINDERS section shows. See `RemindersRowState`.
    private var remindersState: RemindersRowState {
        RemindersRowState.resolve(
            authorization: notifStatus,
            anyToggleOn: streakRemindersEnabled || challengeRemindersEnabled || weeklyRecapRemindersEnabled
        )
    }

    private var isHandleClaimed: Bool {
        AnalyticsIdentity.isClaimedHandle(handle, placeholder: SpotterHandle.defaultPlaceholder)
    }

    var body: some View {
        List {

            // MARK: SPOTTER

            Section {
                // One row that opens the same sheet as tapping the handle on
                // Profile (2026-09-30), replacing the always-editable field.
                Button { showHandleSheet = true } label: {
                    HStack(spacing: 6) {
                        Text("Handle")
                            .foregroundStyle(Brand.Color.textPrimary)
                        Spacer()
                        Text(isHandleClaimed ? "@\(handle)" : "Claim a handle")
                            .font(isHandleClaimed ? Brand.Font.mono(size: 17, relativeTo: .body) : .body)
                            .foregroundStyle(isHandleClaimed ? Brand.Color.textSecondary : Brand.Color.cyan)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Brand.Color.textTertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(isHandleClaimed ? "Opens a sheet to change it" : "Opens a sheet to pick one")
            } header: {
                Text("SPOTTER")
                    .font(Brand.Font.mono(size: 10, weight: .semibold, relativeTo: .caption2))
                    .tracking(1.2)
                    .foregroundStyle(Brand.Color.textTertiary)
                    .textCase(nil)
            } footer: {
                Text(isHandleClaimed
                     ? "Your handle is the only thing visible on the leaderboard."
                     : "Your handle is the only thing visible on the leaderboard. Claim it to reserve your spot.")
            }
            .listRowBackground(Brand.Color.bgElevated)

            // MARK: REMINDERS

            remindersSections

            // MARK: UNITS

            Section {
                unitRow("Altitude", selection: $units.altitude, accessibilityLabel: "Altitude unit")
                unitRow("Speed", selection: $units.speed, accessibilityLabel: "Speed unit")
                unitRow("Distance", selection: $units.distance, accessibilityLabel: "Distance unit")
            } header: {
                Text("UNITS")
                    .font(Brand.Font.mono(size: 10, weight: .semibold, relativeTo: .caption2))
                    .tracking(1.2)
                    .foregroundStyle(Brand.Color.textTertiary)
                    .textCase(nil)
            }
            .listRowBackground(Brand.Color.bgElevated)

            // MARK: ABOUT

            Section {
                // User-initiated rating: the App Store's write-review page.
                // Unlike the in-app sheet (ReviewPrompt.swift), Apple
                // doesn't throttle this, so it's always there.
                linkRow(label: "Rate Tailspot", hint: "Opens the App Store") {
                    settingsRowTapped("rate_tailspot")
                    UIApplication.shared.open(AppStoreListing.writeReviewURL)
                }
                linkRow(label: "Send feedback", hint: "Writes an email to Tailspot support") {
                    sendFeedback()
                }

                // Legal links — open URLs in Safari.
                // Attributions row is REQUIRED to satisfy the ODbL licence
                // obligation for adsb.lol data; do not remove.
                legalLink(label: "Privacy Policy",
                          url: URL(string: "https://tailspot.app/privacy.html")!)
                legalLink(label: "Terms of Use",
                          url: URL(string: "https://tailspot.app/terms.html")!)
                legalLink(label: "Attributions",
                          url: URL(string: "https://tailspot.app/attributions.html")!)
            } header: {
                Text("ABOUT")
                    .font(Brand.Font.mono(size: 10, weight: .semibold, relativeTo: .caption2))
                    .tracking(1.2)
                    .foregroundStyle(Brand.Color.textTertiary)
                    .textCase(nil)
            }
            .listRowBackground(Brand.Color.bgElevated)

            // MARK: DATA SOURCES

            // Static credits get their own group so they don't sit among
            // the tappable ↗ rows above looking like links. Label over
            // value, so a long value never wraps under its label.
            Section {
                creditRow("Live aircraft data", value: "adsb.lol · adsb.fi")
                creditRow("Photos", value: "Planespotters.net · Wikimedia Commons")
                // The card backs (2026-10-25): Wikipedia summaries + Wikidata specs.
                creditRow("Aircraft info", value: "Wikipedia · Wikidata")
                // Which airframes are notable (NotablePlane.swift). ODbL
                // asks for attribution wherever the data is used.
                creditRow("Notable aircraft data", value: "plane-alert-db contributors (ODbL)")
            } header: {
                Text("DATA SOURCES")
                    .font(Brand.Font.mono(size: 10, weight: .semibold, relativeTo: .caption2))
                    .tracking(1.2)
                    .foregroundStyle(Brand.Color.textTertiary)
                    .textCase(nil)
            } footer: {
                // Version/build footer — tester-visible, tap-to-copy so bug
                // reports can paste an exact identifier.
                versionFooter
            }
            .listRowBackground(Brand.Color.bgElevated)
        }
        .listStyle(.insetGrouped)
        // Brand the list like SetsScreen — without this the
        // List renders system grouped chrome, which flips white in light
        // mode against the fixed dark Brand palette.
        .scrollContentBackground(.hidden)
        .background(Brand.Color.bgPrimary.ignoresSafeArea())
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showHandleSheet) {
            HandleEditSheet(source: "settings")
        }
        .sheet(isPresented: $showMailCompose) {
            MailComposeSheet(versionLine: Bundle.main.tailspotVersionLine) {
                showMailCompose = false
            }
            .ignoresSafeArea()
        }
        .overlay(alignment: .bottom) {
            if let feedbackToast {
                // Same capsule as the camera's top toast.
                Text(feedbackToast)
                    .font(Brand.Font.mono(size: 12, weight: .semibold, relativeTo: .caption))
                    .foregroundStyle(Brand.Color.textPrimary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Brand.Color.bgElevated.opacity(0.92), in: .capsule)
                    .overlay(Capsule().strokeBorder(Brand.Color.textTertiary, lineWidth: 1))
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .task { await refreshNotifStatus() }
        // Heal-on-return: the user goes to iOS Settings from the denied
        // state, allows notifications, comes back — the row un-dims on this
        // re-read, no relaunch needed.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await refreshNotifStatus() }
            }
        }
        .onChange(of: streakRemindersEnabled) { _, enabled in
            Task { @MainActor in
                // Toggling ON before the system prompt ever fired IS the
                // contextual ask for a user who found the setting first —
                // it latches the one-shot so the in-camera pre-prompt
                // never re-asks.
                if enabled,
                   await StreakReminderCenter.shared.authorizationStatus() == .notDetermined {
                    _ = await StreakReminderCenter.shared.requestPermission()
                    await refreshNotifStatus()
                }
                // Re-plan under the new setting: OFF cancels any pending
                // nudge, ON schedules if a streak is live.
                await StreakReminderCenter.shared.sync(context: modelContext)
            }
        }
        // Same shape as the streak toggle above — it was the only one of the
        // two that asked for permission or re-planned, so switching
        // Challenges on did nothing until the next foreground, and switching
        // it off left already-scheduled reminders to fire.
        // Same shape again for the Monday weekly recap: ON may ask, and the
        // shared sync re-plans (OFF removes the pending notification).
        .onChange(of: weeklyRecapRemindersEnabled) { _, enabled in
            Task { @MainActor in
                if enabled,
                   await StreakReminderCenter.shared.authorizationStatus() == .notDetermined {
                    _ = await StreakReminderCenter.shared.requestPermission()
                    await refreshNotifStatus()
                }
                await StreakReminderCenter.shared.sync(context: modelContext)
            }
        }
        .onChange(of: challengeRemindersEnabled) { _, enabled in
            Task { @MainActor in
                if enabled,
                   await StreakReminderCenter.shared.authorizationStatus() == .notDetermined {
                    _ = await StreakReminderCenter.shared.requestPermission()
                    await refreshNotifStatus()
                }
                // ON re-plans every open challenge; OFF makes the wanted set
                // empty, so the sync removes every pending challenge
                // reminder immediately.
                challenges?.resyncReminders()
            }
        }
    }

    /// REMINDERS in its three states (`RemindersRowState`). Denied draws a
    /// notice with the one working button above the three switches, which
    /// stay on screen greyed out so the user sees what they are missing.
    @ViewBuilder
    private var remindersSections: some View {
        if remindersState == .denied {
            Section {
                notificationsOffNotice
            } header: {
                remindersHeader
            }
            .listRowBackground(Brand.Color.bgElevated)
            Section {
                reminderToggles
            }
            .listRowBackground(Brand.Color.bgElevated)
        } else {
            Section {
                if remindersState == .needsPermission {
                    // iOS has never asked (the user tapped "Not now" on the
                    // in-camera pre-prompt), so ON toggles would be a lie:
                    // nothing can fire. Show one honest action instead.
                    Button { turnOnReminders() } label: {
                        Text("Turn on reminders")
                            .foregroundStyle(Brand.Color.cyan)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Asks iOS for permission to send notifications")
                } else {
                    reminderToggles
                }
            } header: {
                remindersHeader
            } footer: {
                if let footer = remindersState.footer {
                    Text(footer)
                }
            }
            .listRowBackground(Brand.Color.bgElevated)
        }
    }

    private var remindersHeader: some View {
        Text("REMINDERS")
            .font(Brand.Font.mono(size: 10, weight: .semibold, relativeTo: .caption2))
            .tracking(1.2)
            .foregroundStyle(Brand.Color.textTertiary)
            .textCase(nil)
    }

    /// Denied only: why the switches below are grey, and the way out. iOS
    /// never re-shows its prompt after a "Don't Allow", so the button goes
    /// to the app's page in iOS Settings.
    private var notificationsOffNotice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Notifications are off")
                .font(.headline)
                .foregroundStyle(Brand.Color.textPrimary)
            Text(RemindersRowState.deniedNotice)
                .font(.subheadline)
                .foregroundStyle(Brand.Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Text("Open iOS Settings")
                    .font(Brand.Font.button)
                    .foregroundStyle(Brand.Color.bgPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 46)
                    .background(Brand.Color.cyan, in: .rect(cornerRadius: Brand.Radius.row))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
            .accessibilityHint("Opens Tailspot's page in the Settings app")
        }
        .padding(.vertical, 6)
    }

    /// The three switches, each with a line saying what it sends.
    @ViewBuilder
    private var reminderToggles: some View {
        reminderToggle("Streak protection", RemindersRowState.streakDetail,
                       isOn: $streakRemindersEnabled)
        // Challenge reminders (2026-09-15): starts, ending soon,
        // finished — local notifications planned by
        // ChallengeReminderScheduler. Shares the streak toggle's
        // authorization state; its own on/off key.
        reminderToggle("Challenges", RemindersRowState.challengesDetail,
                       isOn: $challengeRemindersEnabled)
        // Weekly recap (2026-11-10): Monday 09:00, last week's catches.
        reminderToggle("Weekly recap", RemindersRowState.weeklyRecapDetail,
                       isOn: $weeklyRecapRemindersEnabled)
    }

    /// One reminder row. Denied: greyed, inert and drawn OFF whatever the
    /// stored choice (nothing can be delivered, so an ON switch would be a
    /// lie); the stored choice is untouched and comes back when
    /// notifications are allowed.
    private func reminderToggle(_ title: String, _ detail: String,
                                isOn: Binding<Bool>) -> some View {
        Toggle(isOn: notifDenied ? .constant(false) : isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(notifDenied
                                     ? Brand.Color.textTertiary
                                     : Brand.Color.textPrimary)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(notifDenied
                                     ? Brand.Color.textTertiary
                                     : Brand.Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(Brand.Color.cyan)
        .disabled(notifDenied)
    }

    /// "Turn on reminders": fire the system prompt (the same call the
    /// toggles make), re-read the status so the section flips to the
    /// toggles (granted) or to the denied notice, then
    /// re-plan both reminder kinds so a live streak or challenge is covered
    /// now rather than on the next foreground.
    private func turnOnReminders() {
        guard !requestingReminders else { return }
        requestingReminders = true
        Task { @MainActor in
            defer { requestingReminders = false }
            // The streak center's request doesn't fetch an APNs token, and
            // without one the backend can't send challenge pushes until the
            // next cold launch. Register here, as the challenge scheduler does.
            if await StreakReminderCenter.shared.requestPermission() {
                PushRegistration.registerForRemoteNotifications()
            }
            await refreshNotifStatus()
            await StreakReminderCenter.shared.sync(context: modelContext)
            challenges?.resyncReminders()
        }
    }

    /// Re-read the system permission (or the snapshot harness override).
    private func refreshNotifStatus() async {
        #if DEBUG
        if let override = _notifStatusOverride {
            notifStatus = override
            return
        }
        #endif
        notifStatus = await StreakReminderCenter.shared.authorizationStatus()
    }

    // MARK: - Unit row

    /// "Altitude   [ ft | m ]" — a label with a trailing segmented picker.
    /// Generic over the unit enum so all three rows share one construction; the
    /// picker's own label is hidden (the row text is the label) and the
    /// accessibility name is supplied explicitly so VoiceOver still announces
    /// what the control changes.
    @ViewBuilder
    private func unitRow<U: CaseIterable & Identifiable & Hashable>(
        _ title: String,
        selection: Binding<U>,
        accessibilityLabel: String
    ) -> some View where U.AllCases: RandomAccessCollection {
        HStack {
            Text(title)
                .foregroundStyle(Brand.Color.textPrimary)
            Spacer()
            Picker(title, selection: selection) {
                ForEach(U.allCases) { unit in
                    Text(unitSymbol(unit))
                        .font(Brand.Font.mono(size: 13, weight: .semibold, relativeTo: .footnote))
                        .tag(unit)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            // One width for every unit picker, so all three controls share a
            // left edge instead of stepping between 130 and 190 pt. At the
            // accessibility text sizes it becomes a cap again, so the
            // pickers give the (now much larger) row title room.
            .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : 190)
            .frame(maxWidth: 190)
            .accessibilityLabel(accessibilityLabel)
        }
    }

    /// A static credit: label on top, source underneath in secondary.
    private func creditRow(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(Brand.Font.body)
                .foregroundStyle(Brand.Color.textPrimary)
            Text(value)
                .font(Brand.Font.caption)
                .foregroundStyle(Brand.Color.textSecondary)
        }
        // VoiceOver reads it as one element ("Photos, Planespotters.net …").
        .accessibilityElement(children: .combine)
    }

    private func unitSymbol<U>(_ unit: U) -> String {
        switch unit {
        case let u as AltitudeUnit: u.symbol
        case let u as SpeedUnit: u.symbol
        case let u as DistanceUnit: u.symbol
        default: "\(unit)"
        }
    }

    // MARK: - Feedback

    /// Mail draft if Mail is set up, else a `mailto:` for whatever mail
    /// app the user has, else copy the address and say so.
    private func sendFeedback() {
        if MailComposeSheet.isAvailable {
            settingsRowTapped("send_feedback", route: .mailCompose)
            showMailCompose = true
            return
        }
        guard let url = FeedbackMail.mailtoURL(versionLine: Bundle.main.tailspotVersionLine) else {
            copyFeedbackAddress()
            return
        }
        // `open`'s completion reports false when no app handles mailto:
        // (checking first with canOpenURL would need an Info.plist entry).
        UIApplication.shared.open(url) { opened in
            if opened {
                settingsRowTapped("send_feedback", route: .mailto)
            } else {
                copyFeedbackAddress()
            }
        }
    }

    private func copyFeedbackAddress() {
        settingsRowTapped("send_feedback", route: .copiedAddress)
        UIPasteboard.general.string = FeedbackMail.address
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        withAnimation(.easeInOut(duration: 0.2)) { feedbackToast = FeedbackMail.copiedToast }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            withAnimation(.easeInOut(duration: 0.3)) { feedbackToast = nil }
        }
    }

    /// `settings_row_tapped` for the ABOUT action rows.
    private func settingsRowTapped(_ row: String, route: FeedbackMail.Route? = nil) {
        Analytics.capture(SettingsTelemetry.rowTappedEvent,
                          SettingsTelemetry.rowTappedProperties(row: row, route: route))
    }

    // MARK: - Link rows

    @ViewBuilder
    private func legalLink(label: String, url: URL) -> some View {
        linkRow(label: label, hint: "Opens in browser") {
            UIApplication.shared.open(url)
        }
    }

    /// A row that leaves the app (browser, App Store, Mail): label plus the
    /// trailing arrow glyph.
    @ViewBuilder
    private func linkRow(label: String, hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                // Brand token, not Color.primary — the row background is the
                // fixed dark palette, so a semantic system color could render
                // near-black (invisible) if the environment ever reported light.
                Text(label)
                    .foregroundStyle(Brand.Color.textPrimary)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Brand.Color.textTertiary)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        // The glyph is hidden above, so the "leaves the app" cue it carries
        // visually comes through here instead.
        .accessibilityHint(hint)
    }

    // MARK: - Version footer

    /// "Tailspot 0.1.0 (build N) · tap to copy". Tap copies the same
    /// string to the clipboard so a tester reporting a bug can paste
    /// it verbatim into a message — no "what version are you on?"
    /// back-and-forth.
    private var versionFooter: some View {
        Button {
            UIPasteboard.general.string = Bundle.main.tailspotVersionLine
            // Light haptic confirms the copy without yanking focus.
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        } label: {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                // monoTight closes B612 Mono's full-cell gap after each
                // period ("1. 2. 4" -> "1.2.4").
                Text(Brand.monoTight(Bundle.main.tailspotVersionLine, size: 11))
                    .font(Brand.Font.mono(size: 11, weight: .regular, relativeTo: .caption2))
                    .foregroundStyle(Brand.Color.textTertiary)
                // Full textTertiary, no extra opacity — tertiary × 0.6 fell
                // below readable contrast for an interactive hint.
                Text(" · tap to copy")
                    .font(Brand.Font.mono(size: 11, weight: .regular, relativeTo: .caption2))
                    .foregroundStyle(Brand.Color.textTertiary)
                Spacer(minLength: 0)
            }
            .padding(.top, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Reminders row state

/// What Settings → REMINDERS shows, from the OS notification permission and
/// whether any reminder toggle is on. Pure, so it is unit-tested without
/// touching UNUserNotificationCenter.
///
/// `nonisolated` opts the type out of the target's MainActor default, so
/// tests and any background caller can use it without hopping actors.
nonisolated enum RemindersRowState: Equatable, Sendable {
    /// iOS has never shown its prompt and a toggle is ON: nothing can be
    /// delivered, so show "Turn on reminders" instead of the toggles.
    case needsPermission
    /// The user said no in iOS: a notice with an Open iOS Settings button
    /// above the greyed-out switches.
    case denied
    /// The toggles mean what they say: permission is granted, or all
    /// toggles are OFF (an OFF toggle is honest, and switching it on still
    /// fires the system prompt).
    case toggles

    /// `authorization` is nil until the async permission read returns; that
    /// first frame shows the toggles (the common, granted look) rather than
    /// guessing "never asked" and flickering.
    static func resolve(authorization: UNAuthorizationStatus?, anyToggleOn: Bool) -> RemindersRowState {
        switch authorization {
        case nil: .toggles
        case .notDetermined?: anyToggleOn ? .needsPermission : .toggles
        case .denied?: .denied
        // .authorized, .provisional, .ephemeral and any future case keep
        // today's ON state.
        default: .toggles
        }
    }

    /// Only the never-asked state needs a footer: denied has its notice,
    /// and each switch says what it sends on its own row.
    var footer: String? {
        switch self {
        case .needsPermission: "Reminders are off until you allow notifications."
        case .denied, .toggles: nil
        }
    }

    static let deniedNotice = "Turn them on for Tailspot in iOS Settings to get these reminders."
    static let streakDetail = "A nudge when your streak is at risk"
    static let challengesDetail = "When a challenge starts, is about to end, or finishes"
    static let weeklyRecapDetail = "Monday morning, last week's catches"
}

// MARK: - Telemetry

/// Settings' row-tap analytics. Pure property builder, tested directly.
nonisolated enum SettingsTelemetry {
    static let rowTappedEvent = "settings_row_tapped"

    static func rowTappedProperties(row: String, route: FeedbackMail.Route?) -> [String: AnalyticsValue] {
        var props: [String: AnalyticsValue] = ["row": .string(row)]
        if let route { props["route"] = .string(route.rawValue) }
        return props
    }
}

// MARK: - Bundle version helpers

extension Bundle {
    var shortVersion: String {
        (object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "—"
    }
    var buildNumber: String {
        (object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "—"
    }
    /// Combined "Tailspot X.Y.Z (build N)" string — used by the
    /// Settings footer for both display and clipboard payload.
    var tailspotVersionLine: String {
        "Tailspot \(shortVersion) (build \(buildNumber))"
    }
}

#Preview {
    NavigationStack { SettingsScreen() }
}
