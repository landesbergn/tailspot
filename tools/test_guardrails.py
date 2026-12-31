"""Tests for tools/guardrails/check.py.

    python3 -m unittest discover -s tools -p 'test_*.py' -v

Two jobs. First, the repo itself must pass the guardrails. Second, every
guardrail must be able to fail: each source rule is run against its own `bad`
and `good` samples, and each config rule against a copy of the real file with
the mistake put back. A check that cannot fire is worse than no check (the
doc-staleness hook that never ran, 2026-11-13).
"""

import importlib.util
import plistlib
import re
import shutil
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
_spec = importlib.util.spec_from_file_location("guardrails_check", ROOT / "tools/guardrails/check.py")
check = importlib.util.module_from_spec(_spec)
import sys  # noqa: E402
sys.modules[_spec.name] = check   # dataclasses looks the module up by name
_spec.loader.exec_module(check)


_slow_spec = importlib.util.spec_from_file_location("slow_tests", ROOT / "tools/guardrails/slow_tests.py")
slow_tests = importlib.util.module_from_spec(_slow_spec)
_slow_spec.loader.exec_module(slow_tests)


class RepoIsClean(unittest.TestCase):
    def test_the_repo_passes_every_guardrail(self):
        report = check.run()
        self.assertEqual(report.findings, [], "\n" + "\n".join(report.findings))


class SourceRules(unittest.TestCase):
    def test_every_rule_flags_its_bad_sample_and_accepts_its_good_one(self):
        for rule in check.SOURCE_RULES:
            with self.subTest(rule=rule.id):
                for bad in (rule.bad, *rule.more_bad):
                    self.assertTrue(check.matches(rule, bad), f"{rule.id} does not flag: {bad}")
                self.assertFalse(check.matches(rule, rule.good), f"{rule.id} flags its own fix: {rule.good}")

    def test_rule_ids_are_unique_and_explained(self):
        ids = [rule.id for rule in check.SOURCE_RULES]
        self.assertEqual(len(ids), len(set(ids)))
        for rule in check.SOURCE_RULES:
            with self.subTest(rule=rule.id):
                self.assertGreater(len(rule.why), 40, "say which bug the rule comes from and what to do instead")
                re.compile(rule.pattern)

    def test_allowed_files_exist(self):
        # A funnel file that was renamed would silently allow nothing, or
        # worse, leave the rule guarding a name nobody uses.
        names = {p.name for p in check.swift_files(ROOT)}
        for rule in check.SOURCE_RULES:
            for allowed in rule.allow:
                with self.subTest(rule=rule.id, file=allowed):
                    self.assertIn(allowed, names)

    def test_comments_do_not_count_and_strings_do(self):
        rule = next(r for r in check.SOURCE_RULES if r.id == "no-print")
        self.assertFalse(check.matches(rule, "// print(\"x\")\n/* print(1) */ let a = 1"))
        self.assertEqual(check.matches(rule, "let url = \"https://a.b\"; print(url)"), [1])
        self.assertEqual(check.matches(rule, "let a = 1\n\nprint(a)"), [3])

    def test_baseline_only_names_ratchet_rules_and_real_files(self):
        ratchets = {rule.id for rule in check.SOURCE_RULES if rule.ratchet}
        baseline = check.load_baseline()
        self.assertEqual(set(baseline) - ratchets, set())
        for rule_id, files in baseline.items():
            for rel, count in files.items():
                with self.subTest(rule=rule_id, file=rel):
                    self.assertTrue((ROOT / rel).exists())
                    self.assertGreater(count, 0)

    def test_ratchet_fails_above_and_below_the_baseline(self):
        rule = next(r for r in check.SOURCE_RULES if r.id == "swallowed-save")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = root / "ios/Tailspot/Tailspot"
            app.mkdir(parents=True)
            (app / "A.swift").write_text("try? ctx.save()\ntry? ctx.save()\n")
            rel = "ios/Tailspot/Tailspot/A.swift"

            def findings(limit):
                report = check.Report()
                check.check_sources(root, {rule.id: {rel: limit}} if limit else {}, report)
                return [f for f in report.findings if rule.id in f]

            self.assertEqual(findings(2), [])
            self.assertEqual(len(findings(1)), 1)   # a new match
            self.assertEqual(len(findings(0)), 1)   # a file the baseline never allowed
            self.assertEqual(len(findings(3)), 1)   # baseline left too high


class StructureRules(unittest.TestCase):
    """Each rule on a small program: the past mistake is found, the fix is accepted."""

    def found(self, fn, code, name="A.swift", strings=False):
        report = check.Report()
        code = check.blank_comments(code)
        fn({f"ios/{name}": code if strings else check.blank_strings(code)}, report)
        # The lists of known cases name real files, which this sample is not.
        return [f for f in report.findings if f.startswith(f"ios/{name}:")]

    def assertCatches(self, fn, bad, good, **kw):
        self.assertEqual(len(self.found(fn, bad, **kw)), 1, bad)
        self.assertEqual(self.found(fn, good, **kw), [], good)

    def test_debug_only_name_in_a_preview(self):   # PR #63
        center = "final class Center {\n    #if DEBUG\n    func debugSample() {}\n    #endif\n}\n"
        preview = "#Preview {\n    Screen(Center().debugSample())\n}\n"
        self.assertCatches(check.check_debug_only_names,
                           center + preview, center + "#if DEBUG\n" + preview + "#endif\n")
        # An #else branch that offers the same name makes it safe.
        both = center.replace("#endif", "#else\n    func debugSample() {}\n    #endif")
        self.assertEqual(self.found(check.check_debug_only_names, both + preview), [])

    def test_view_nothing_opens(self):   # PR #361
        view = "struct OldSets: View {\n    var body: some View { X() }\n}\n"
        preview = "#Preview { OldSets() }\n"
        self.assertCatches(check.check_unreachable_views, view + preview,
                           view + "func open() { OldSets() }\n" + preview)

    def test_endless_animation_without_reduce_motion(self):   # PR #126
        moving = "withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { on = true }"
        self.assertCatches(check.check_reduce_motion, moving, "if !reduceMotion { " + moving + " }")

    def test_icon_button_without_a_label(self):   # PR #126
        for label in ('Image(systemName: "trash")', 'chromePillBody(icon: "trash", tint: red)'):
            button = f"Button {{ go() }} label: {{ {label} }}\n    .buttonStyle(.plain)\n"
            self.assertCatches(check.check_icon_buttons, button,
                               button + '    .accessibilityLabel("Delete catch")\n')
        self.assertEqual(self.found(check.check_icon_buttons,
                                    'Button { go() } label: { Image(systemName: "x"); Text("Close") }'), [])

    def test_bare_glass_effect(self):   # PR #127
        row = "Row().glassEffect(.regular, in: .capsule)"
        self.assertCatches(check.check_glass_container, row, "GlassEffectContainer { " + row + " }")

    def test_user_photo_without_a_replay_mask(self):   # share sheet, 2026-12-27
        image = "    private var preview: some View {\n        Image(uiImage: ui).resizable()\n    }\n"
        masked = image.replace(".resizable()", ".resizable().catchPhotoReplayMask()")
        self.assertCatches(check.check_photo_masks, image, masked)
        # A mask in the next member does not cover this one.
        self.assertTrue(self.found(check.check_photo_masks, image + masked))

    def test_setting_nothing_reads(self):   # PR #108
        stored = '@AppStorage("tailspot.profile.public") private var publicProfile = true\nToggle("Public", isOn: $publicProfile)\n'
        self.assertCatches(check.check_write_only_settings, stored,
                           stored + "if publicProfile { upload() }\n", strings=True)

    def test_container_that_is_not_retained(self):   # PR #163
        make = "let box = try ModelContainer(for: Catch.self, configurations: config)\n"
        keep = "TestContainerRetention.retain(box)\n"
        self.assertCatches(check.check_test_containers, make, make + keep)
        # The second container's retention does not cover the first.
        self.assertEqual(len(self.found(check.check_test_containers, make + make + keep)), 1)


class SlowTests(unittest.TestCase):
    def test_a_test_over_the_budget_fails_and_a_suite_total_does_not(self):   # PR #486
        log = ("✔ Test renderReveals() passed after 178.014 seconds.\n"
               "✔ Test fillSheet(_:) with 2 test cases passed after 22.657 seconds.\n"
               '✘ Test "slow and broken" failed after 91.0 seconds with 1 issue.\n'
               '✔ Suite "Catch card fills the screen" passed after 408.8 seconds.\n'
               "✔ Test run with 2432 tests in 261 suites passed after 711.390 seconds.\n")
        slow, seen = slow_tests.over_budget(log)
        self.assertEqual([name for name, _ in slow], ["renderReveals()", '"slow and broken"'])
        self.assertEqual(seen, 3)


class ConfigRules(unittest.TestCase):
    """Each test copies the real file, puts one past mistake back, and expects a finding."""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp)
        for rel in (check.PBXPROJ, check.INFO_PLIST, check.SCHEME, check.PACKAGE_RESOLVED):
            target = self.tmp / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(ROOT / rel, target)

    def edit(self, rel, old, new, count=1):
        path = self.tmp / rel
        text = path.read_text()
        self.assertIn(old, text, f"{rel} no longer contains {old!r}; update this test")
        path.write_text(text.replace(old, new, count))

    def findings(self, fn, *args):
        report = check.Report()
        fn(self.tmp, *args, report)
        return report.findings

    def test_untouched_copies_pass(self):
        self.assertEqual(self.findings(check.check_project), [])
        self.assertEqual(self.findings(check.check_info_plist), [])
        self.assertEqual(self.findings(check.check_scheme), [])

    def test_ipad_device_family_is_flagged(self):   # PR #87
        self.edit(check.PBXPROJ, "TARGETED_DEVICE_FAMILY = 1;", 'TARGETED_DEVICE_FAMILY = "1,2";')
        self.assertTrue(any("TARGETED_DEVICE_FAMILY" in f for f in self.findings(check.check_project)))

    def test_committed_build_number_is_flagged(self):
        self.edit(check.PBXPROJ, "CURRENT_PROJECT_VERSION = 1;", "CURRENT_PROJECT_VERSION = 42;")
        self.assertTrue(any("CURRENT_PROJECT_VERSION" in f for f in self.findings(check.check_project)))

    def test_version_bumped_in_one_block_only_is_flagged(self):
        pbx = (self.tmp / check.PBXPROJ).read_text()
        version = re.search(r"MARKETING_VERSION = ([0-9.]+);", pbx).group(1)
        self.edit(check.PBXPROJ, f"MARKETING_VERSION = {version};", "MARKETING_VERSION = 99.0.0;")
        self.assertTrue(any("MARKETING_VERSION" in f for f in self.findings(check.check_project)))

    def test_missing_package_pin_is_flagged(self):
        (self.tmp / check.PACKAGE_RESOLVED).unlink()
        self.assertTrue(any("Package.resolved" in f for f in self.findings(check.check_project)))

    def write_plist(self, change):
        path = self.tmp / check.INFO_PLIST
        plist = plistlib.loads(path.read_bytes())
        change(plist)
        path.write_bytes(plistlib.dumps(plist))

    def test_missing_save_to_photos_string_is_flagged(self):   # PR #317
        self.write_plist(lambda p: p.pop("NSPhotoLibraryAddUsageDescription"))
        self.assertTrue(any("NSPhotoLibraryAddUsageDescription" in f for f in self.findings(check.check_info_plist)))

    def test_landscape_is_flagged(self):
        self.write_plist(lambda p: p["UISupportedInterfaceOrientations"].append("UIInterfaceOrientationLandscapeLeft"))
        self.assertTrue(any("UISupportedInterfaceOrientations" in f for f in self.findings(check.check_info_plist)))

    def test_game_mode_and_full_screen_keys_are_flagged(self):   # PRs #514, #74
        self.write_plist(lambda p: p.update({"GCSupportsGameMode": True, "UIRequiresFullScreen": True}))
        found = "\n".join(self.findings(check.check_info_plist))
        self.assertIn("GCSupportsGameMode", found)
        self.assertIn("UIRequiresFullScreen", found)

    def test_hardcoded_analytics_key_is_flagged(self):
        self.write_plist(lambda p: p.update({"PostHogAPIKey": "phc_literal"}))
        self.assertTrue(any("PostHogAPIKey" in f for f in self.findings(check.check_info_plist)))

    def test_scheme_environment_variables_are_flagged(self):   # the two credential leaks
        self.edit(check.SCHEME, "</LaunchAction>",
                  '<EnvironmentVariables><EnvironmentVariable key = "K" value = "v" isEnabled = "YES"/>'
                  "</EnvironmentVariables></LaunchAction>")
        self.assertEqual(len(self.findings(check.check_scheme)), 1)

    def test_secret_shaped_text_and_forbidden_paths_are_flagged(self):
        samples = {
            "notes.md": "key: phc_" + "a1B2" * 10,
            "deploy.sh": "FlyV1 fm2_" + "abcdEFGH1234" * 3,
            "key.txt": "-----BEGIN PRIVATE KEY-----\n" + "MIIEvQIBADANBgkqhkiG9w0BAQEF" * 3,
            "ios/Tailspot/Tailspot.secrets.xcconfig": "POSTHOG_API_KEY = x",
            "AuthKey_ABCDEFGHIJ.p8": "x",
            "ios/Tailspot/Tailspot.xcodeproj/xcuserdata/n.xcuserdatad/xcschemes/Tailspot.xcscheme": "<Scheme/>",
        }
        for rel, text in samples.items():
            path = self.tmp / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        found = self.findings(check.check_tracked, list(samples))
        for rel in samples:
            with self.subTest(file=rel):
                self.assertTrue(any(f.startswith(rel) for f in found), found)
        # Placeholders and the example file are fine.
        ok = {"ios/Tailspot/Tailspot.secrets.example.xcconfig": "POSTHOG_API_KEY =",
              "t.ts": 'APNS_KEY_P8: "-----BEGIN PRIVATE KEY-----\\nnot actually a key\\n-----END PRIVATE KEY-----"'}
        for rel, text in ok.items():
            (self.tmp / rel).write_text(text)
        self.assertEqual(self.findings(check.check_tracked, list(ok)), [])

    def workflow_findings(self, text):
        folder = self.tmp / ".github/workflows"
        folder.mkdir(parents=True, exist_ok=True)
        (folder / "w.yml").write_text(text)
        return self.findings(check.check_workflows)

    def test_workflow_rules(self):
        good = ("name: w\non: push\npermissions:\n  contents: read\njobs:\n  a:\n    runs-on: macos-26\n    steps:\n"
                "      - uses: actions/checkout@v4\n"
                "      - uses: superfly/flyctl-actions/setup-flyctl@fc53c09e1bc3be6f54706524e3b82c4f462f77be # 1.5\n")
        self.assertEqual(self.workflow_findings(good), [])
        cases = {
            "permissions": good.replace("permissions:\n  contents: read\n", ""),                       # PR #189
            "macos-latest": good.replace("macos-26", "macos-latest"),                                  # PR #141
            "full commit SHA": good.replace("@fc53c09e1bc3be6f54706524e3b82c4f462f77be # 1.5", "@master"),  # PR #378
            "moving branch": good.replace("actions/checkout@v4", "actions/checkout@main"),
        }
        for expected, text in cases.items():
            with self.subTest(case=expected):
                found = "\n".join(self.workflow_findings(text))
                self.assertTrue(expected in found or "Pin" in found, found)

    def test_privacy_manifest_must_say_linked_and_no_photos(self):   # PR #137
        target = self.tmp / check.PRIVACY_MANIFEST
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(ROOT / check.PRIVACY_MANIFEST, target)
        self.assertEqual(self.findings(check.check_privacy_manifest), [])
        manifest = plistlib.loads(target.read_bytes())
        manifest["NSPrivacyCollectedDataTypes"][0]["NSPrivacyCollectedDataTypeLinked"] = False
        manifest["NSPrivacyCollectedDataTypes"].append({
            "NSPrivacyCollectedDataType": "NSPrivacyCollectedDataTypePhotosorVideos",
            "NSPrivacyCollectedDataTypeLinked": True, "NSPrivacyCollectedDataTypeTracking": False})
        target.write_bytes(plistlib.dumps(manifest))
        self.assertEqual(len(self.findings(check.check_privacy_manifest)), 2)

    def test_dark_lock_must_be_on_the_root_scene(self):   # PR #126
        app = self.tmp / check.DARK_LOCK_FILE
        app.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(ROOT / check.DARK_LOCK_FILE, app)
        self.assertEqual(self.findings(check.check_dark_lock), [])
        app.write_text(app.read_text().replace(".preferredColorScheme(.dark)", ""))
        # A sheet elsewhere that sets its own scheme does not count.
        (app.parent / "Sheet.swift").write_text("view.preferredColorScheme(.dark)")
        self.assertEqual(len(self.findings(check.check_dark_lock)), 1)

    def test_empty_colour_set_is_flagged(self):   # PR #126
        shutil.copytree(ROOT / check.ASSETS, self.tmp / check.ASSETS,
                        ignore=shutil.ignore_patterns("*.png", "*.jpg", "*.pdf"))
        self.assertEqual(self.findings(check.check_colorsets), [])
        accent = self.tmp / check.ASSETS / "AccentColor.colorset/Contents.json"
        accent.write_text('{"colors": [{"idiom": "universal"}], "info": {"version": 1}}')
        self.assertEqual(len(self.findings(check.check_colorsets)), 1)

    def test_test_only_package_in_production_dependencies_is_flagged(self):
        folder = self.tmp / "backend"
        folder.mkdir()
        (folder / "package.json").write_text('{"dependencies": {"@electric-sql/pglite": "1"}}')
        self.assertEqual(len(self.findings(check.check_backend)), 1)


if __name__ == "__main__":
    unittest.main()
