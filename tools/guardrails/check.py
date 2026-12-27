#!/usr/bin/env python3
"""Repo guardrails: cheap checks for mistakes this repo has already made.

    python3 tools/guardrails/check.py                    # check, exit 1 on a finding
    python3 tools/guardrails/check.py --update-baseline  # after REMOVING old matches

Stdlib only, no network, a few seconds. Runs in the Linux "Scope and catalog
tests" job on every pull request (.github/workflows/tests.yml), so it gates
every change, including ones that skip the simulator suite.

Every rule here comes from a bug that shipped; the rule names it. Three kinds:

  Source rules   a regular expression over Swift source with comments blanked
                 out. Most enforce "this is done in ONE place": deleting a
                 catch, talking to PostHog, reading the Keychain. A rule
                 names the files allowed to match; everywhere else a match is
                 a finding.

  Structure rules   what one line cannot show: a name that exists only in
                 Debug, a view nothing opens, an icon button with no label, a
                 test container that can crash the run (check_swift_structure).

  Config rules   facts about the project file, Info.plist, the shared scheme,
                 the workflows and the tracked file list.

Ratchets. A few source rules describe code that already exists in quantity
(`try? context.save()`, fixed font sizes). Those are ratchets: baseline.json
records today's count per file, a file may never go ABOVE its count, and a
file that drops below must have the baseline lowered (--update-baseline), so
the allowance only shrinks. Adding a new match on purpose means editing
baseline.json by hand, which shows up in review.

Adding a rule: add it to SOURCE_RULES with a `bad` sample (code the rule must
flag) and a `good` sample (the accepted way to write it).
tools/test_guardrails.py runs every rule against its own samples, so a rule
that cannot fire fails CI.
"""

from __future__ import annotations

import argparse
import fnmatch
import functools
import json
import plistlib
import re
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
BASELINE = Path(__file__).resolve().parent / "baseline.json"

APP = "ios/Tailspot/Tailspot/**/*.swift"
TESTS = "ios/Tailspot/TailspotTests/**/*.swift"


@dataclass(frozen=True)
class SourceRule:
    id: str
    pattern: str
    why: str          # the bug this comes from, and what to do instead
    bad: str          # sample the rule must flag
    good: str         # sample the rule must accept
    scope: str = APP
    allow: tuple[str, ...] = ()   # file names (not paths) allowed to match
    ratchet: bool = False
    more_bad: tuple[str, ...] = ()   # other spellings the rule must also flag


SOURCE_RULES: tuple[SourceRule, ...] = (
    # ---- one funnel per job -------------------------------------------------
    SourceRule(
        id="catch-delete-funnel",
        pattern=r"\b(modelContext|context|ctx)\.delete\(",
        allow=("CatchDeletion.swift",),
        why="Deleting a catch outside CatchDeletion.delete left it on the server "
            "(leaderboard 605 vs Hangar 588, PRs #295 #414), removed every catch "
            "of the airframe (#413), orphaned the photo and sent no catch_deleted "
            "event. Call CatchDeletion.delete.",
        bad="modelContext.delete(catchRow)",
        good="CatchDeletion.delete(catchRow, in: modelContext)",
    ),
    SourceRule(
        id="posthog-funnel",
        pattern=r"\bimport\s+PostHog\b|\bPostHogSDK\b",
        allow=("Analytics.swift", "AnalyticsIdentity.swift", "PostHogSessionReplay.swift",
               "CatchMode.swift", "CatchPhotoReplayMask.swift"),
        why="Calls to PostHog from outside the analytics files split one device "
            "into several persons (PRs #55 #76 #98). Go through Analytics.",
        bad="PostHogSDK.shared.capture(\"catch\")",
        good="Analytics.capture(\"catch\", [:])",
    ),
    SourceRule(
        id="replay-mask-funnel",
        pattern=r"\.postHogMask\b",
        allow=("CatchPhotoReplayMask.swift", "PostHogSessionReplay.swift"),
        ratchet=True,
        why="A replay mask applied directly blacked out whole sessions (PR #41) "
            "and drew a yellow placeholder on shared cards (PR #177). Use "
            "catchPhotoReplayMask.",
        bad="Image(uiImage: photo).postHogMask()",
        good="Image(uiImage: photo).catchPhotoReplayMask()",
    ),
    SourceRule(
        id="raw-pitch",
        pattern=r"\b(attitude|motion)\.pitch\b",
        allow=("MotionManager.swift",),
        ratchet=True,
        why="Raw pitch is not camera elevation (labels drew at the bottom of the "
            "screen, commit 5e7a58a7; gimbal lock, 44020575). Use "
            "MotionManager.cameraElevationDeg.",
        bad="let el = motion.pitch * 180 / .pi",
        good="let el = motion.cameraElevationDeg",
    ),
    # ---- things that must not come back --------------------------------------
    SourceRule(
        id="no-print",
        pattern=r"(?<![\w.])print\(",
        why="print output never reaches the device logs. Use Log.swift.",
        bad="print(\"caught\")",
        good="Log.ui.info(\"caught\")",
    ),
    SourceRule(
        id="no-nonisolated-notification-delegate",
        pattern=r"\bnonisolated\s+(public\s+)?func\s+userNotificationCenter\s*\(",
        why="A nonisolated async notification-delegate method called its "
            "completion off the main actor and crashed on every reminder tap "
            "(TestFlight 86/87, PR #230). Leave delegate witnesses on the main "
            "actor.",
        bad="nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {}",
        good="func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {}",
    ),
    SourceRule(
        id="no-back-button-hidden",
        pattern=r"\bnavigationBarBackButtonHidden\b",
        why="Hiding the system back button killed swipe-back on pushed pages "
            "(commit 1ed13ace).",
        bad=".navigationBarBackButtonHidden(true)",
        good=".toolbar { ChromeButton(.back) { dismiss() } }",
    ),
    SourceRule(
        id="no-system-text-colors",
        pattern=r"\bColor\.(primary|secondary)\b|\.(foregroundStyle|foregroundColor)\(\s*\.(primary|secondary)\s*\)",
        why="System text colours vanished against the fixed dark palette "
            "(invisible legal links, PR #126). Use Brand colours.",
        bad="Text(\"Terms\").foregroundStyle(.secondary)",
        good="Text(\"Terms\").foregroundStyle(Brand.Color.textSecondary)",
    ),
    SourceRule(
        id="no-fake-adsb-source",
        pattern=r"\b(MockADSBSource|OpenSkyClient)\b",
        why="A field session ran on mock planes and uploaded fake catches "
            "(PR #57). Fixture sources live in the test target only.",
        bad="let source: ADSBSource = MockADSBSource()",
        good="let source: ADSBSource = TailspotBackendClient()",
    ),
    SourceRule(
        id="no-retired-or-trademarked-names",
        pattern=r"\"[^\"\n]*\bOpenSky\b|(?i:pok[eé](?:mon|dex))",
        why="Settings named OpenSky as the data source weeks after it was "
            "removed (2026-07-08), and Pokémon trademarks sat in UI copy before "
            "beta (2026-06-10). Neither belongs in a string the user can see, and "
            "the trademarks belong in no name either.",
        bad="Text(\"Live positions from OpenSky\")",
        more_bad=("Text(\"POKÉDEX\")", "struct PokedexScreen: View {}"),
        good="Text(\"Live positions from the Tailspot feed\")",
    ),
    SourceRule(
        id="no-preview-session-detach",
        pattern=r"(?m)\bpreviewLayer[?!]?\.session\s*=(?!=)(?!\s*session\s*$)",
        why="Detaching the preview layer's session under an open sheet made that "
            "sheet's buttons need two or more presses (Profile and Leaderboard X, "
            "PR #398). PreviewView.setSessionActive hides the view instead.",
        bad="previewLayer.session = nil",
        more_bad=("previewLayer.session = wanted ? session : nil",),
        good="previewLayer.session = session",
    ),
    SourceRule(
        id="no-old-phase-background",
        pattern=r"\bold\w*\s*[!=]=\s*\.background\b|\.background\s*[!=]=\s*old\w*"
                r"|\(\s*\.background\s*,\s*\.active\s*\)",
        why="The app returns from the background through .inactive, so "
            "`oldPhase == .background` in the .active branch is never true and the "
            "feature flag was never refreshed (PR #229). Record that .background was "
            "entered and act on it when .active arrives.",
        bad="if oldPhase == .background { refresh() }",
        more_bad=("case (.background, .active): refresh()",),
        good="case .background: wasInBackground = true",
    ),
    SourceRule(
        id="inline-distance-text",
        pattern=r"\"[^\"\n]*%(?:\.\d+)?[dfg@]\s?(?:km|mi|nm)\b",
        allow=("FailureMode.swift",),   # developer log lines, never on screen
        why="Two hand-written \"%.1f km\" formatters showed a missing distance as "
            "0.0 km instead of a dash, and ignore the km/mi setting (unit "
            "preferences, PR #267). Use CardPlane.distText.",
        bad="String(format: \"%.1f km\", meters / 1000)",
        good="CardPlane.distText(fromMeters: meters)",
    ),
    SourceRule(
        id="compass-threshold",
        # aimConfidence's default argument repeats the 15; it only feeds a
        # telemetry flag. Drop this when it reads CompassAccuracy.goodDeg.
        allow=("LockOnEngine.swift",),
        pattern=r"(?i)\b(?:heading|compass)accuracy\w*\s*[<>]=?\s*(?:[1-9]|0?\.\d)"
                r"|\bacc(?:uracy)?\s*[<>]=?\s*[1-9]"
                r"|\b(?=\w*good)(?=\w*(?:compass|accuracy))\w+\s*(?::\s*\w+)?\s*=\s*[\d.]",
        why="The caution banner cleared at 15 degrees while the calibration sheet "
            "wanted 10, so at 12 the banner left and the sheet still read amber "
            "(PR #186). What counts as a good compass is CompassAccuracy.goodDeg.",
        bad="private static let goodAccuracyThreshold: Double = 10",
        more_bad=("if headingAccuracy <= 10 { fire() }", "return acc < 15"),
        good="private static let goodAccuracyThreshold: Double = CompassAccuracy.goodDeg",
    ),
    SourceRule(
        id="no-allow-button",
        pattern=r"\"(?:Allow|Grant|Enable)\b[^\"\n.,\\]{0,30}\"",
        why="App Review rejected 1.0.0 under 5.1.1(iv) because the button before the "
            "system permission prompt read \"Allow permissions\" (PR #170). Use a "
            "neutral word such as Continue.",
        bad="Button(\"Allow permissions\") { ask() }",
        good="Button(\"Continue\") { ask() }",
    ),
    SourceRule(
        id="no-settings-path-copy",
        pattern=r"\"[^\"\n]*(?<!iOS )\bSettings\s*(?:→|›|>|->|▸)",
        why="Empty states sent people to \"Settings → Identity\", a section that no "
            "longer existed (PR #126). Open the screen from a button instead of "
            "describing the way to it.",
        bad="Text(\"Claim a handle in Settings → Identity to appear here.\")",
        good="Button(\"Claim a handle\") { claiming = true }",
    ),
    SourceRule(
        id="no-second-analytics-pipeline",
        pattern=r"\"[^\"\n]*(?:posthog\.com|/capture/?\"|/batch/?\"|/i/v0/e)",
        allow=("PostHogSessionReplay.swift",),   # the SDK's host setting
        why="A hand-rolled PostHog client next to the SDK gave one device two "
            "identities, so events and replays landed on different people (PR #84). "
            "Send events through Analytics.",
        bad="URL(string: \"https://us.i.posthog.com/capture/\")",
        good="Analytics.capture(\"catch\", [:])",
    ),
    # ---- ratchets: existing code may stay, new code may not add --------------
    SourceRule(
        id="raw-error-text",
        pattern=r"\blocalizedDescription\b",
        ratchet=True,
        why="Raw transport errors and developer strings reached the screen "
            "(\"The Internet connection appears to be offline\" on weak signal, "
            "PR #186). Map errors through ErrorCopy.",
        bad="Text(error.localizedDescription)",
        good="Text(ErrorCopy.message(for: error))",
    ),
    SourceRule(
        id="swallowed-save",
        pattern=r"\btry\?\s*\w+(\.\w+)*\.save\(\)",
        ratchet=True,
        why="`try? context.save()` lost a catch without telling anyone "
            "(PR #186). Handle the error.",
        bad="try? modelContext.save()",
        good="do { try modelContext.save() } catch { Log.ui.error(\"save failed\") }",
    ),
    SourceRule(
        id="count-next-to-plural-noun",
        pattern=r"\)\s+(catches|sightings|trophies|days)\b(?=[^\"\n]*\")",
        ratchet=True,
        why="\"1 catches\" / \"1 sightings\" shipped (PR #237). Use CountCopy.",
        bad="Text(\"\\(count) catches\")",
        good="Text(CountCopy.catches(count))",
    ),
    SourceRule(
        id="fixed-font-size",
        pattern=r"\.system\(\s*size:",
        ratchet=True,
        why="Fixed-size text ignored Dynamic Type and Bold Text (PRs #143 #362 "
            "#446). Use Brand fonts, which scale; AR HUD readouts and card "
            "artboards are the deliberate exceptions already in the baseline.",
        bad="Text(title).font(.system(size: 24, weight: .bold))",
        good="Text(title).brandDisplayFont()",
    ),
    SourceRule(
        id="whole-hangar-query",
        pattern=r"@Query\b",
        ratchet=True,
        why="An unfiltered @Query of every catch in a view froze launch and "
            "scrolling for big Hangars (1.2.0 launch hang, PRs #311 #474 "
            "#475). Whole-Hangar passes go off the main thread.",
        bad="@Query private var catches: [Catch]",
        good="let page = try await HangarDerivedCache.shared.page(0)",
    ),
    SourceRule(
        id="paused-timeline",
        pattern=r"\bTimelineView\(\s*\.animation\([^)]*paused",
        ratchet=True,
        why="A paused TimelineView redraws with its last tick, so an animation "
            "read from context.date froze half-way after a stall (PR #534). "
            "Draw the finished state from your own flag.",
        bad="TimelineView(.animation(minimumInterval: nil, paused: done)) { ctx in fade(ctx.date) }",
        good="if done { settled } else { TimelineView(.animation) { ctx in fade(ctx.date) } }",
    ),
    SourceRule(
        id="raw-error-description",
        # A log line is where the raw text belongs, so lines with Log. pass.
        pattern=r"(?m)^(?![^\n]*\bLog\.)[^\n]*(?:String\(\s*(?:describing|reflecting):\s*err(?:or)?\b|\\\(err(?:or)?\))",
        ratchet=True,
        why="A developer string (AccountError.notRegistered) could reach the AR pill "
            "and the leaderboard card (PR #186). Map errors through ErrorCopy; the "
            "raw text goes to Log.",
        bad="message = String(describing: error)",
        more_bad=("Text(\"Couldn't load: \\(error)\")",),
        good="Log.ui.error(\"load failed: \\(String(describing: error))\")",
    ),
    SourceRule(
        id="faded-text-colour",
        pattern=r"\bforeground(?:Style|Color)\([^\n]*\b(?:text(?:Primary|Secondary|Tertiary)|RP\.\w+)"
                r"\.opacity\(\s*0?\.[0-7]\d*\s*\)",
        ratchet=True,
        why="Catalog rows drew text in textTertiary at 38 to 48% opacity, too faint "
            "to read (PR #234). SmallTextContrastTests checks the named colours; "
            "fading one steps around it. Use textSecondary or textTertiary as is.",
        bad=".foregroundStyle(caught ? Brand.Color.textPrimary : Brand.Color.textTertiary.opacity(0.48))",
        good=".foregroundStyle(caught ? Brand.Color.textPrimary : Brand.Color.textSecondary)",
    ),
    SourceRule(
        id="plain-async-image",
        pattern=r"\bAsyncImage\(",
        ratchet=True,
        why="Hangar thumbnails drawn with a plain AsyncImage were centre-cropped away "
            "from the plane (PR #121). A catch photo goes through FocusThumbnail, "
            "which aims the crop; the uses in the baseline are remote photos.",
        bad="AsyncImage(url: catchRow.photoURL) { $0.resizable() } placeholder: { Color.clear }",
        good="FocusThumbnail(url: catchRow.photoURL, focus: catchRow.focus)",
    ),
    SourceRule(
        id="classifier-without-typecode",
        pattern=r"\bAircraftClassifier\.classify\(",
        ratchet=True,
        why="The AR overlay worked rarity out from the make and model text while the "
            "saved catch used the typecode first, so the two could show different "
            "tiers (PR #18). Use AircraftNaming.rarity and aircraftType by typecode; "
            "the text classifier is only their fallback.",
        bad="let (rarity, _) = AircraftClassifier.classify(manufacturer: m, model: d, operatorName: nil)",
        good="let rarity = AircraftNaming.rarity(forTypecode: typecode, icao24: hex, callsign: cs)",
    ),
    # ---- tests ---------------------------------------------------------------
    SourceRule(
        id="tests-no-runloop-spin",
        scope=TESTS,
        pattern=r"\bRunLoop\.(main|current)\.run\(",
        ratchet=True,
        why="Spinning the main run loop in a test stalls every @MainActor suite "
            "(one snapshot test took 178 s in CI, PR #486). Use "
            "`try? await Task.sleep(for:)`.",
        bad="RunLoop.main.run(until: Date().addingTimeInterval(0.4))",
        good="try? await Task.sleep(for: .milliseconds(400))",
    ),
    SourceRule(
        id="tests-vacuous-expect",
        scope=TESTS,
        pattern=r"#expect\(\s*true\s*[,)]",
        ratchet=True,
        why="A test that ends in #expect(true) cannot fail. A render-only "
            "snapshot passed while shared cards drew a yellow placeholder over "
            "the photo (PR #177). Assert something about the result.",
        bad="#expect(true, \"rendered\")",
        good="#expect(image.size.width > 0)",
    ),
    SourceRule(
        id="tests-no-standard-defaults",
        scope=TESTS,
        pattern=r"\bUserDefaults\.standard\b",
        ratchet=True,
        why="Tests sharing UserDefaults.standard passed locally and raced on CI "
            "(PRs #19 #32). Inject UserDefaults(suiteName:).",
        bad="UserDefaults.standard.set(true, forKey: \"k\")",
        good="let defaults = UserDefaults(suiteName: \"test-\\(UUID())\")!",
    ),
)


# --------------------------------------------------------------------------
# Swift source handling
# --------------------------------------------------------------------------

# One alternation, tried left to right at each position: a string literal is
# consumed whole (so the `//` in "https://…" is not a comment), then comments.
_TOKEN = re.compile(
    r'"""(?:\\.|[^\\])*?"""'      # multi-line string
    r'|"(?:\\.|[^"\\\n])*"'       # single-line string
    r"|//[^\n]*"                    # line comment
    r"|/\*(?:[^*]|\*(?!/))*\*/",    # block comment (nesting is not handled)
    re.S,
)


@functools.lru_cache(maxsize=None)   # several checks read the same files
def blank_comments(text: str) -> str:
    """Replace comments with spaces, keeping strings and line numbers.

    Good enough for regex rules; this is not a Swift parser.
    """
    def blank(match: re.Match[str]) -> str:
        token = match.group(0)
        if token.startswith('"'):
            return token
        return re.sub(r"[^\n]", " ", token)
    return _TOKEN.sub(blank, text)


def matches(rule: SourceRule, text: str, code: str | None = None) -> list[int]:
    """1-based line numbers where the rule matches `text`."""
    code = blank_comments(text) if code is None else code
    return [code.count("\n", 0, m.start()) + 1 for m in re.finditer(rule.pattern, code)]


def in_scope(rule: SourceRule, rel: str) -> bool:
    return fnmatch.fnmatch(rel, rule.scope) or fnmatch.fnmatch(rel, rule.scope.replace("/**/", "/"))


@dataclass
class Report:
    findings: list[str] = field(default_factory=list)
    counts: dict[str, dict[str, int]] = field(default_factory=dict)   # ratchet rule -> file -> count

    def add(self, text: str) -> None:
        self.findings.append(text)


def swift_files(root: Path) -> list[Path]:
    base = root / "ios/Tailspot"
    return sorted(p for p in base.rglob("*.swift") if "TailspotUITests" not in p.parts)


def check_sources(root: Path, baseline: dict[str, dict[str, int]], report: Report) -> None:
    files = [(p, p.relative_to(root).as_posix()) for p in swift_files(root)]
    texts = {rel: blank_comments(p.read_text(encoding="utf-8", errors="replace")) for p, rel in files}
    for rule in SOURCE_RULES:
        allowed_now: dict[str, int] = {}
        for rel, text in texts.items():
            if not in_scope(rule, rel):
                continue
            name = rel.rsplit("/", 1)[-1]
            if name in rule.allow:
                continue
            lines = matches(rule, text, code=text)
            if not lines:
                continue
            if rule.ratchet:
                allowed_now[rel] = len(lines)
                limit = baseline.get(rule.id, {}).get(rel, 0)
                if len(lines) > limit:
                    report.add(
                        f"{rel}:{lines[-1]}: [{rule.id}] {len(lines)} matches, baseline allows "
                        f"{limit}. {rule.why}"
                    )
            else:
                for line in lines:
                    report.add(f"{rel}:{line}: [{rule.id}] {rule.why}")
        if rule.ratchet:
            report.counts[rule.id] = allowed_now
            for rel, limit in baseline.get(rule.id, {}).items():
                now = allowed_now.get(rel, 0)
                if now < limit:
                    report.add(
                        f"{rel}: [{rule.id}] now has {now} matches, baseline still allows {limit}. "
                        "Lower it: python3 tools/guardrails/check.py --update-baseline"
                    )


# --------------------------------------------------------------------------
# Config rules
# --------------------------------------------------------------------------

PBXPROJ = "ios/Tailspot/Tailspot.xcodeproj/project.pbxproj"
INFO_PLIST = "ios/Tailspot/Info.plist"
SCHEME = "ios/Tailspot/Tailspot.xcodeproj/xcshareddata/xcschemes/Tailspot.xcscheme"
PACKAGE_RESOLVED = "ios/Tailspot/Tailspot.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"

# Info.plist keys that must exist. Each one was missing once, or is how the
# app passes App Review.
REQUIRED_PLIST_KEYS = {
    "NSCameraUsageDescription": "the camera prompt",
    "NSLocationWhenInUseUsageDescription": "the location prompt",
    "NSPhotoLibraryAddUsageDescription": "the share sheet's Save Image row (missing in PR #317)",
    "PostHogAPIKey": "analytics; without the key reference every build is silent (commit b882ffd5)",
}
# Keys pinned to a value.
PINNED_PLIST_VALUES = {
    "GCSupportsGameMode": False,      # Game Mode turned on over the camera (PR #514)
    "LSSupportsGameMode": False,
    "UISupportedInterfaceOrientations": ["UIInterfaceOrientationPortrait"],  # identify math assumes portrait
    "PostHogAPIKey": "$(POSTHOG_API_KEY)",
}
FORBIDDEN_PLIST_KEYS = {
    "UIRequiresFullScreen": "deprecated and ignored on the 26.2 floor (Xcode Cloud warning, PR #74)",
    "UISupportedInterfaceOrientations~ipad": "the app is iPhone-only (ASC validation failure, PR #87)",
}

# Text that must never be in a tracked file. Built from pieces so this file
# does not match itself.
SECRET_PATTERNS = {
    "PostHog project key": r"\bphc_[A-Za-z0-9]{32,}\b",
    # Header followed by real key material, so a test's placeholder passes.
    "private key block": r"-----BEGIN [A-Z ]*PRIVATE KEY-----(\\n|\s)*[A-Za-z0-9+/=]{48,}",
    "Fly token": r"\bFlyV1 fm[0-9]_[A-Za-z0-9+/=_-]{20,}",
    "GitHub token": r"\bgh[pousr]_[A-Za-z0-9]{36,}\b",
    "AWS access key": r"\bAKIA[0-9A-Z]{16}\b",
}
SECRET_SCAN_SKIP = ("backend/package-lock.json",)
# (pattern label, file) pairs that are public on purpose.
SECRET_SCAN_ALLOW = {
    # The website's PostHog token ships in the page; it can only write events.
    ("PostHog project key", "web/public/analytics.js"),
}
SECRET_SCAN_MAX_BYTES = 2_000_000

# Paths that must never be tracked.
FORBIDDEN_TRACKED = (
    ("ios/Tailspot/Tailspot.secrets.xcconfig", "the build-time secret file"),
    ("*.p8", "an Apple signing/API key"),
    ("*.env", "an environment file"),
    (".env*", "an environment file"),
    ("*.xcuserstate", "Xcode user state"),
    ("*/xcuserdata/*", "per-user Xcode data; both leaked schemes lived here (commit e40b027a)"),
    ("pulled-replays*/*", "recorded GPS sessions (nearly committed, PR #170 cleanup)"),
)


def setting_values(pbx: str, key: str) -> list[str]:
    return re.findall(rf"^\s*{re.escape(key)} = ([^;]+);", pbx, flags=re.M)


def check_project(root: Path, report: Report) -> None:
    pbx_path = root / PBXPROJ
    if not pbx_path.exists():
        report.add(f"{PBXPROJ}: missing. An ignored project file once kept the app out of git (commit 6751fe8e).")
        return
    pbx = pbx_path.read_text(encoding="utf-8")

    families = setting_values(pbx, "TARGETED_DEVICE_FAMILY")
    if not families or any(v.strip().strip('"') != "1" for v in families):
        report.add(
            f"{PBXPROJ}: TARGETED_DEVICE_FAMILY must be 1 in every configuration (found {sorted(set(families))}). "
            "A portrait-only build that targets iPad fails App Store Connect validation, and only the "
            "Xcode Cloud upload catches it (PR #87)."
        )

    builds = setting_values(pbx, "CURRENT_PROJECT_VERSION")
    if any(v.strip() != "1" for v in builds):
        report.add(
            f"{PBXPROJ}: CURRENT_PROJECT_VERSION must stay 1 (found {sorted(set(builds))}). Xcode Cloud "
            "rewrites it from CI_BUILD_NUMBER; a committed number makes App Store Connect drop builds."
        )

    # The app target is the one configured from Tailspot.xcconfig.
    app_blocks = re.findall(
        r"baseConfigurationReference = [0-9A-F]+ /\* Tailspot\.xcconfig \*/;\s*buildSettings = \{(.*?)\n\t\t\t\};",
        pbx, flags=re.S,
    )
    if len(app_blocks) != 2:
        report.add(f"{PBXPROJ}: expected the app target's Debug and Release blocks to use Tailspot.xcconfig, found {len(app_blocks)}.")
    versions = {v for block in app_blocks for v in setting_values(block, "MARKETING_VERSION")}
    if len(versions) != 1:
        report.add(
            f"{PBXPROJ}: MARKETING_VERSION differs between the app target's Debug and Release "
            f"({sorted(versions)}). Bump both blocks together."
        )
    for block in app_blocks:
        if "SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor" not in block:
            report.add(f"{PBXPROJ}: the app target must keep SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor; the code is written for it.")
            break

    if not (root / PACKAGE_RESOLVED).exists():
        report.add(f"{PACKAGE_RESOLVED}: missing. Xcode Cloud cannot resolve packages without the committed pin.")


def check_info_plist(root: Path, report: Report) -> None:
    path = root / INFO_PLIST
    try:
        plist = plistlib.loads(path.read_bytes())
    except Exception as error:  # noqa: BLE001 - any parse failure is the finding
        report.add(f"{INFO_PLIST}: cannot be read as a property list ({error}).")
        return
    for key, purpose in REQUIRED_PLIST_KEYS.items():
        if key not in plist or plist[key] in ("", None):
            report.add(f"{INFO_PLIST}: {key} is missing or empty. It is needed for {purpose}.")
    for key, value in PINNED_PLIST_VALUES.items():
        if key in plist and plist[key] != value:
            report.add(f"{INFO_PLIST}: {key} must be {value!r}, found {plist[key]!r}.")
        elif key not in plist:
            report.add(f"{INFO_PLIST}: {key} must be present and set to {value!r}.")
    for key, reason in FORBIDDEN_PLIST_KEYS.items():
        if key in plist:
            report.add(f"{INFO_PLIST}: remove {key}: {reason}.")


PRIVACY_MANIFEST = "ios/Tailspot/Tailspot/PrivacyInfo.xcprivacy"


def check_privacy_manifest(root: Path, report: Report) -> None:
    # The manifest once said collected data was not linked to the user and
    # listed Photos, which contradicted the App Store privacy answers
    # (launch readiness, PR #137). Events carry a device id, so every
    # collected type is linked; the app uploads no photos.
    path = root / PRIVACY_MANIFEST
    try:
        manifest = plistlib.loads(path.read_bytes())
    except Exception as error:  # noqa: BLE001 - any parse failure is the finding
        report.add(f"{PRIVACY_MANIFEST}: cannot be read as a property list ({error}).")
        return
    if manifest.get("NSPrivacyTracking") is not False:
        report.add(f"{PRIVACY_MANIFEST}: NSPrivacyTracking must be false; the app does not track across apps.")
    for entry in manifest.get("NSPrivacyCollectedDataTypes", []):
        kind = str(entry.get("NSPrivacyCollectedDataType", "?"))
        if entry.get("NSPrivacyCollectedDataTypeLinked") is not True:
            report.add(f"{PRIVACY_MANIFEST}: {kind} must be declared as linked to the user (events carry the device id).")
        if entry.get("NSPrivacyCollectedDataTypeTracking") is not False:
            report.add(f"{PRIVACY_MANIFEST}: {kind} must not be declared as used for tracking.")
        if "Photo" in kind:
            report.add(f"{PRIVACY_MANIFEST}: {kind} is declared as collected, but catch photos never leave the phone.")


def check_scheme(root: Path, report: Report) -> None:
    path = root / SCHEME
    if not path.exists():
        report.add(f"{SCHEME}: missing. Xcode Cloud needs the shared scheme ('scheme Tailspot does not exist').")
        return
    text = path.read_text(encoding="utf-8")
    if re.search(r"<EnvironmentVariable\b", text):
        report.add(
            f"{SCHEME}: the shared scheme must not carry environment variables. Both credential leaks "
            "rode in through a scheme's EnvironmentVariables (commit e40b027a, PR #57)."
        )


def tracked_files(root: Path) -> list[str]:
    out = subprocess.run(
        ["git", "ls-files", "-z"], cwd=root, check=True, capture_output=True
    ).stdout.decode("utf-8", errors="replace")
    return [f for f in out.split("\0") if f]


def check_tracked(root: Path, files: list[str], report: Report) -> None:
    for rel in files:
        name = rel.rsplit("/", 1)[-1]
        for glob, what in FORBIDDEN_TRACKED:
            if fnmatch.fnmatch(rel, glob) or fnmatch.fnmatch(name, glob):
                # The example file documents the format and holds no value.
                if name.endswith(".example.xcconfig") or name == ".env.example":
                    continue
                report.add(f"{rel}: must not be tracked ({what}).")
                break
    compiled = {label: re.compile(p) for label, p in SECRET_PATTERNS.items()}
    for rel in files:
        if rel in SECRET_SCAN_SKIP:
            continue
        path = root / rel
        try:
            if not path.is_file() or path.stat().st_size > SECRET_SCAN_MAX_BYTES:
                continue
            data = path.read_bytes()
        except OSError:
            continue
        if b"\0" in data[:4096]:
            continue
        text = data.decode("utf-8", errors="replace")
        for label, pattern in compiled.items():
            found = pattern.search(text)
            if found and (label, rel) not in SECRET_SCAN_ALLOW:
                line = text.count("\n", 0, found.start()) + 1
                report.add(f"{rel}:{line}: looks like a {label}. Secrets never go in tracked files; rotate it if it is real.")


def check_workflows(root: Path, report: Report) -> None:
    for path in sorted((root / ".github/workflows").glob("*.y*ml")):
        rel = path.relative_to(root).as_posix()
        text = path.read_text(encoding="utf-8")
        lines = text.splitlines()
        if not re.search(r"^permissions:", text, flags=re.M):
            report.add(
                f"{rel}: add a top-level `permissions:` block. Without one the token gets the "
                "repo-wide default, which is write on many scopes (CodeQL finding, PR #189)."
            )
        for number, line in enumerate(lines, 1):
            code = line.split(" #", 1)[0]
            used = re.search(r"^\s*-?\s*uses:\s*(\S+)", code)
            if used:
                action = used.group(1).strip("'\"")
                if action.startswith("./") or action.startswith("docker://"):
                    continue
                owner = action.split("/", 1)[0]
                ref = action.rsplit("@", 1)[1] if "@" in action else ""
                if not ref:
                    report.add(f"{rel}:{number}: `{action}` has no version. Pin it.")
                elif ref in ("main", "master", "latest", "HEAD"):
                    report.add(f"{rel}:{number}: `{action}` follows a moving branch. Pin a version (PR #378).")
                elif owner not in ("actions", "github") and not re.fullmatch(r"[0-9a-f]{40}", ref) \
                        and action.split("@")[0] not in PINNED_BY_TAG_OK:
                    report.add(
                        f"{rel}:{number}: third-party action `{action}` must be pinned to a full commit "
                        "SHA; a tag can be moved to different code (security audit, PR #378)."
                    )
            runs_on = re.search(r"^\s*runs-on:\s*(\S+)", code)
            if runs_on and runs_on.group(1).strip("'\"") == "macos-latest":
                report.add(
                    f"{rel}:{number}: use a numbered macOS image. `macos-latest` is a mixed pool and the "
                    "pinned Xcode is only on one of them (required check failed at random, PR #141)."
                )


# Third-party actions accepted on a version tag. Keep this short; each entry
# is code that runs with the job's token.
PINNED_BY_TAG_OK = ("maxim-lobanov/setup-xcode",)


def check_backend(root: Path, report: Report) -> None:
    path = root / "backend/package.json"
    if not path.exists():
        return
    package = json.loads(path.read_text(encoding="utf-8"))
    test_only = ("@electric-sql/pglite", "vitest", "@biomejs/biome", "drizzle-kit")
    for name in test_only:
        if name in package.get("dependencies", {}):
            report.add(
                f"backend/package.json: `{name}` belongs in devDependencies. The production image "
                "once shipped a WASM Postgres this way (v1 backend cleanup, 2026-07-12)."
            )


DARK_LOCK_FILE = "ios/Tailspot/Tailspot/TailspotApp.swift"


def check_dark_lock(root: Path, report: Report) -> None:
    # The lock that counts is the one on the app's root scene. A sheet that
    # sets its own dark scheme does not protect any other screen.
    path = root / DARK_LOCK_FILE
    text = blank_comments(path.read_text(encoding="utf-8", errors="replace")) if path.exists() else ""
    if not re.search(r"preferredColorScheme\(\s*\.dark\s*\)", text):
        report.add(
            f"{DARK_LOCK_FILE}: the root scene must set `.preferredColorScheme(.dark)`. The palette is "
            "dark only; without the lock, light mode shows white system chrome (PR #126)."
        )


# --------------------------------------------------------------------------
# Rules that need more of the source than one line
# --------------------------------------------------------------------------

# Views nothing opens. Found the day the check was written (2026-12-27); each
# is only used by its own #Preview. Delete the view, then its line here.
UNREACHABLE_VIEWS_KNOWN = {"TagRow", "CatchCardView", "SetsScreen"}

# Test containers created without TestContainerRetention, per file, all older
# than the rule. CatchBackfillTests keeps its own list, LargeHangarLaunch
# writes a store file with autosave off. Shrink only.
UNRETAINED_CONTAINERS_KNOWN = {
    "CatchBackfillTests.swift": 1,
    "LargeHangarLaunchBudgetTests.swift": 1,
}


def blank_strings(code: str) -> str:
    """Replace the inside of string literals with spaces (comments already gone)."""
    def blank(match: re.Match[str]) -> str:
        token = match.group(0)
        return token[0] + re.sub(r"[^\n]", " ", token[1:-1]) + token[-1]
    return _TOKEN.sub(blank, code)


def line_of(text: str, index: int) -> int:
    return text.count("\n", 0, index) + 1


def closing(code: str, start: int) -> int:
    """Index of the bracket that closes the one at `start`."""
    depth = 0
    for index in range(start, len(code)):
        if code[index] in "({[":
            depth += 1
        elif code[index] in ")}]":
            depth -= 1
            if depth == 0:
                return index
    return len(code) - 1


def modifiers_after(code: str, end: int) -> str:
    """The `.modifier(…) { … }` chain that follows the bracket at `end`."""
    index = end + 1
    start = index
    while True:
        name = re.compile(r"\s*\.\w+").match(code, index)
        if not name:
            return code[start:index]
        index = name.end()
        while True:
            bracket = re.compile(r"[ \t]*[({]").match(code, index)
            if not bracket:
                break
            index = closing(code, bracket.end() - 1) + 1


def debug_lines(code: str) -> tuple[str, str]:
    """(code only Debug compiles, everything else), line numbers kept in both."""
    debug: list[str] = []
    release: list[str] = []
    stack: list[str] = []
    for line in code.split("\n"):
        word = line.strip()
        directive = True
        if word.startswith("#if"):
            stack.append("debug" if re.fullmatch(r"#if\s+DEBUG", word)
                         else "release" if re.fullmatch(r"#if\s+!DEBUG", word) else "other")
        elif word.startswith("#else") and stack:
            stack[-1] = {"debug": "release", "release": "debug"}.get(stack[-1], "other")
        elif word.startswith("#endif") and stack:
            stack.pop()
        else:
            directive = False
        in_debug = "debug" in stack
        debug.append(line if in_debug and not directive else "")
        release.append(line if not in_debug and not directive else "")
    return "\n".join(debug), "\n".join(release)


_DECLARATION = re.compile(r"\b(?:func|var|let|class|struct|enum|case|typealias|protocol|actor)\s+(\w+)")


def check_debug_only_names(files: dict[str, str], report: Report) -> None:
    # A #Preview called a method that only exists under #if DEBUG. Previews
    # are compiled in every configuration, so the Release build failed, and CI
    # builds Debug only (PR #63).
    split = {rel: debug_lines(code) for rel, code in files.items()}
    everywhere: set[str] = set()
    for _, release in split.values():
        everywhere.update(_DECLARATION.findall(release))
    debug_only: dict[str, str] = {}
    for rel, (debug, _) in split.items():
        for match in _DECLARATION.finditer(debug):
            line = debug[debug.rfind("\n", 0, match.start()) + 1:match.start()]
            # Deeper than a type's own members it is a local name.
            if len(line) - len(line.lstrip()) <= 4 and match.group(1) not in everywhere:
                debug_only.setdefault(match.group(1), rel)
    for rel, (_, release) in split.items():
        for match in re.finditer(r"\.(\w+)\b|\b(\w+)\(", release):
            name = match.group(1) or match.group(2)
            if name in debug_only:
                report.add(
                    f"{rel}:{line_of(release, match.start())}: [debug-only-name] `{name}` exists only under "
                    f"#if DEBUG ({debug_only[name].rsplit('/', 1)[-1]}), so this does not compile in a Release "
                    "build. #Preview bodies are compiled in every configuration (PR #63). Wrap the use in #if DEBUG."
                )


def check_unreachable_views(files: dict[str, str], report: Report) -> None:
    # HangarSetsView was no longer opened by anything after a navigation
    # change, and shipped for months with the screens behind it (PR #361).
    without_previews = {
        rel: re.split(r"^#Preview\b", code, maxsplit=1, flags=re.M)[0] for rel, code in files.items()
    }
    used: dict[str, int] = {}
    for code in without_previews.values():
        for name in re.findall(r"(?<!struct )(?<!extension )\b[A-Z]\w+", code):
            used[name] = used.get(name, 0) + 1
    unreachable = set()
    for rel, code in files.items():
        for match in re.finditer(r"\bstruct\s+(\w+)\s*(?:<[^>{]*>)?\s*:[^{]*\bView\b", code):
            name = match.group(1)
            if used.get(name):
                continue
            unreachable.add(name)
            if name not in UNREACHABLE_VIEWS_KNOWN:
                report.add(f"{rel}:{line_of(code, match.start())}: [unreachable-view] nothing in the app opens "
                           f"`{name}`. Delete it, or wire it up (PR #361).")
    for name in sorted(UNREACHABLE_VIEWS_KNOWN - unreachable):
        report.add(f"tools/guardrails/check.py: `{name}` is reachable or gone; remove it from UNREACHABLE_VIEWS_KNOWN.")


def check_reduce_motion(files: dict[str, str], report: Report) -> None:
    # The split-flap, multi-catch, figure-8 and pulse animations all ignored
    # Reduce Motion (PR #126).
    for rel, code in files.items():
        moving = re.search(r"\.repeatForever\(|\bTimelineView\(\s*\.animation|\bCADisplayLink\(", code)
        if moving and not re.search(r"(?i)reduceMotion", code):
            report.add(f"{rel}:{line_of(code, moving.start())}: [reduce-motion] a continuous animation in a file that "
                       "never looks at Reduce Motion (PR #126). Read @Environment(\\.accessibilityReduceMotion) and "
                       "show the settled state when it is on.")


def check_icon_buttons(files: dict[str, str], report: Report) -> None:
    # The icon-only buttons on catch detail had no VoiceOver label (PR #126).
    for rel, code in files.items():
        for match in re.finditer(r"\blabel:\s*\{", code):
            end = closing(code, match.end() - 1)
            label = code[match.end():end]
            # `icon:` and friends: a helper that draws the symbol for the caller.
            if not re.search(r"\bImage\(|\b(?:icon|symbol|systemName|systemImage):", label) \
                    or re.search(r"\b(?:Text|Label)\(|\b(?:title|text|label):", label):
                continue
            if "accessibilityLabel" not in label + modifiers_after(code, end):
                report.add(f"{rel}:{line_of(code, match.start())}: [icon-button-label] an image-only button with no "
                           ".accessibilityLabel; VoiceOver reads the symbol's file name (PR #126).")


# Images that never need a session-replay mask: file -> (how many
# `Image(uiImage:)` it draws, why none of them is a user's photo on screen).
UNMASKED_IMAGES_KNOWN = {
    "CatchCardBack.swift": (1, "a licensed stock photo, passed in by snapshot tests"),
    "CatchShareCard.swift": (2, "drawn offscreen for the share image"),
    "CatchSharePhotoCard.swift": (1, "drawn offscreen for the share image"),
    "FocusThumbnail.swift": (2, "FocusedImage; its one caller, FocusThumbnail, masks it"),
    "YearWrappedPen.swift": (3, "drawn cloud and icon art"),
}


def check_photo_masks(files: dict[str, str], report: Report) -> None:
    # The share sheet's preview drew the finished card, the user's photo in
    # it, with no mask (fixed 2026-12-27). A bitmap on screen is masked in the
    # same member, or listed above with the reason.
    for rel, code in files.items():
        bare = []
        for match in re.finditer(r"\bImage\(uiImage:", code):
            # To the end of the enclosing member: the next declaration at
            # type-member indentation.
            end = re.search(r"\n(?: {4})?(?:private |static |fileprivate |@\w+ )*(?:func|var|struct|init)\b", code[match.end():])
            member = code[match.end():match.end() + end.start()] if end else code[match.end():]
            if "ReplayMask(" not in member:
                bare.append(line_of(code, match.start()))
        known, _reason = UNMASKED_IMAGES_KNOWN.get(rel.rsplit("/", 1)[-1], (0, ""))
        if len(bare) > known:
            report.add(f"{rel}:{bare[-1]}: [photo-mask] Image(uiImage:) with no .catchPhotoReplayMask(). If it can show "
                       "the user's photo, it must be masked from session replay. If it "
                       "cannot, add it to UNMASKED_IMAGES_KNOWN with the reason.")
        elif len(bare) < known:
            report.add(f"{rel}: {len(bare)} unmasked images, {known} listed; lower UNMASKED_IMAGES_KNOWN.")


def check_glass_container(files: dict[str, str], report: Report) -> None:
    # Bare .glassEffect siblings put their layer above the views next to them
    # and swallow the taps: Settings and rarity rows were dead (PR #127).
    for rel, code in files.items():
        glass = re.search(r"\.glassEffect\(", code)
        if glass and "GlassEffectContainer" not in code:
            report.add(f"{rel}:{line_of(code, glass.start())}: [bare-glass-effect] .glassEffect with no "
                       "GlassEffectContainer in the file. Bare glass swallows taps on its neighbours (PR #127). "
                       "Wrap the screen's content in a GlassEffectContainer.")


def check_write_only_settings(files: dict[str, str], report: Report) -> None:
    # A "public profile" toggle was stored and never read, so the app offered
    # a feature that did not exist (PR #108). A stored value whose only use is
    # its own toggle does nothing.
    everything = "\n".join(files.values())
    pattern = re.compile(r"@AppStorage\(\s*([^)]+?)\s*\)\s*(?:private\s+)?var\s+(\w+)")
    for rel, code in files.items():
        for match in pattern.finditer(code):
            key, name = match.groups()
            if everything.count(key) > 1 or len(re.findall(rf"\b{re.escape(key.split('.')[-1])}\b", everything)) > 2:
                continue
            uses = re.findall(rf"(?<![$\w]){re.escape(name)}\b", code)
            if len(uses) <= 1:
                report.add(f"{rel}:{line_of(code, match.start())}: [write-only-setting] nothing reads `{name}` "
                           f"({key}); the control that sets it does nothing (PR #108).")


def check_test_containers(files: dict[str, str], report: Report) -> None:
    # SwiftData's autosave timer fires after a per-test container is gone and
    # crashes the test host, which fails whatever is running at 0.000 s
    # (PR #163). TestContainerRetention keeps the container alive.
    for rel, code in files.items():
        name = rel.rsplit("/", 1)[-1]
        bare = []
        for match in re.finditer(r"\b(?:let|var)\s+(\w+)\s*(?::[^=\n]+)?=\s*try[!?]?\s+ModelContainer\(|(?<!\w)ModelContainer\(", code):
            variable = match.group(1)
            if variable is None:
                # `container = try ModelContainer(` in an init, or a bare call.
                before = re.search(r"(\w+)\s*=\s*try[!?]?\s+$", code[:match.start()])
                variable = before.group(1) if before else None
            end = closing(code, code.index("(", match.end() - 1))
            following = code.find("ModelContainer(", end)
            nearby = code[end:following if following > 0 else len(code)]
            kept = variable and re.search(
                rf"(?:TestContainerRetention\.retain|[rR]etained\w*\.append)\(\s*{re.escape(variable)}\s*\)", nearby)
            if not kept:
                bare.append(line_of(code, match.start()))
        known = UNRETAINED_CONTAINERS_KNOWN.get(name, 0)
        if len(bare) > known:
            report.add(f"{rel}:{bare[-1]}: [test-container-retention] a ModelContainer that is not passed to "
                       f"TestContainerRetention.retain ({len(bare)} in this file, {known} known). It can crash the "
                       "whole test run at random (PR #163).")
        elif len(bare) < known:
            report.add(f"{rel}: now has {len(bare)} unretained containers; lower UNRETAINED_CONTAINERS_KNOWN.")


def app_sources(root: Path) -> dict[str, str]:
    """Path -> code with comments and string contents blanked, app target only."""
    return _sources(root, "ios/Tailspot/Tailspot/", strings=False)


def _sources(root: Path, prefix: str, strings: bool) -> dict[str, str]:
    found = {}
    for path in swift_files(root):
        rel = path.relative_to(root).as_posix()
        if rel.startswith(prefix):
            code = blank_comments(path.read_text(encoding="utf-8", errors="replace"))
            found[rel] = code if strings else blank_strings(code)
    return found


def check_swift_structure(root: Path, report: Report) -> None:
    app = app_sources(root)
    check_debug_only_names(app, report)
    check_unreachable_views(app, report)
    check_reduce_motion(app, report)
    check_icon_buttons(app, report)
    check_glass_container(app, report)
    check_photo_masks(app, report)
    check_write_only_settings(_sources(root, "ios/Tailspot/Tailspot/", strings=True), report)
    check_test_containers(_sources(root, "ios/Tailspot/TailspotTests/", strings=False), report)


ASSETS = "ios/Tailspot/Tailspot/Assets.xcassets"


def check_colorsets(root: Path, report: Report) -> None:
    # AccentColor was an empty set, so alerts and the share sheet were tinted
    # iOS blue (PR #126). Xcode says nothing about it.
    for contents in sorted((root / ASSETS).rglob("*.colorset/Contents.json")):
        rel = contents.relative_to(root).as_posix()
        colors = json.loads(contents.read_text(encoding="utf-8")).get("colors", [])
        empty = [c for c in colors if not (c.get("color", {}).get("components") or c.get("color", {}).get("reference"))]
        if not colors or empty:
            report.add(f"{rel}: a colour set with no colour in it. The system falls back to its own "
                       "(iOS blue for AccentColor, PR #126).")
    if not (root / ASSETS / "AccentColor.colorset/Contents.json").exists():
        report.add(f"{ASSETS}/AccentColor.colorset: missing. System controls would be tinted iOS blue (PR #126).")


# --------------------------------------------------------------------------

def load_baseline() -> dict[str, dict[str, int]]:
    if not BASELINE.exists():
        return {}
    return json.loads(BASELINE.read_text(encoding="utf-8"))


def run(root: Path = ROOT, baseline: dict[str, dict[str, int]] | None = None) -> Report:
    report = Report()
    check_sources(root, load_baseline() if baseline is None else baseline, report)
    check_project(root, report)
    check_info_plist(root, report)
    check_scheme(root, report)
    check_privacy_manifest(root, report)
    check_tracked(root, tracked_files(root), report)
    check_workflows(root, report)
    check_backend(root, report)
    check_dark_lock(root, report)
    check_colorsets(root, report)
    check_swift_structure(root, report)
    return report


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--update-baseline", action="store_true",
                        help="lower baseline.json to today's counts (never raises a count)")
    args = parser.parse_args()

    baseline = load_baseline()
    if args.update_baseline:
        current = run(ROOT, baseline).counts
        lowered: dict[str, dict[str, int]] = {}
        for rule in SOURCE_RULES:
            if not rule.ratchet:
                continue
            old = baseline.get(rule.id, {})
            new = {
                rel: min(count, old.get(rel, count) if BASELINE.exists() else count)
                for rel, count in sorted(current.get(rule.id, {}).items())
                if not BASELINE.exists() or rel in old
            }
            lowered[rule.id] = new
        BASELINE.write_text(json.dumps(lowered, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        baseline = lowered
        print(f"Wrote {BASELINE.relative_to(ROOT)}")

    report = run(ROOT, baseline)
    for finding in report.findings:
        print(finding)
    if report.findings:
        print(f"\n{len(report.findings)} guardrail finding(s). Rules and reasons: tools/guardrails/check.py")
        return 1
    print(f"Guardrails: {len(SOURCE_RULES)} source rules and the config rules passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
