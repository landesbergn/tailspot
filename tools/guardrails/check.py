#!/usr/bin/env python3
"""Repo guardrails: cheap checks for mistakes this repo has already made.

    python3 tools/guardrails/check.py                    # check, exit 1 on a finding
    python3 tools/guardrails/check.py --update-baseline  # after REMOVING old matches

Stdlib only, no network, about a second. Runs in the Linux "Scope and catalog
tests" job on every pull request (.github/workflows/tests.yml), so it gates
every change, including ones that skip the simulator suite.

Every rule here comes from a bug that shipped; the rule's `why` names it. Two
kinds of rule:

  Source rules   a regular expression over Swift source with comments blanked
                 out. Most enforce "this is done in ONE place": deleting a
                 catch, talking to PostHog, reading the Keychain. A rule
                 names the files allowed to match; everywhere else a match is
                 a finding.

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
        pattern=r"\"[^\"\n]*\b(OpenSky|Pok[eé]mon|Pok[eé]dex)\b",
        why="Settings named OpenSky as the data source weeks after it was "
            "removed (2026-07-08), and Pokémon trademarks sat in UI copy before "
            "beta (2026-06-10). Neither belongs in a string the user can see.",
        bad="Text(\"Live positions from OpenSky\")",
        good="Text(\"Live positions from the Tailspot feed\")",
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
