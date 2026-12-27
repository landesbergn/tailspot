"""Runs the two Xcode Cloud hooks on a copy of the real project.

    python3 -m unittest discover -s tools -p 'test_*.py' -v

Both hooks fail quietly when they are wrong: the build is green and what
reaches testers is not what was meant. Every archive once carried build number
1, so App Store Connect dropped all but the first (2026-05-26). Later every
TestFlight build shipped with no PostHog key and tester analytics were silent
(commit b882ffd5).
"""

import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

IOS = Path(__file__).resolve().parent.parent / "ios/Tailspot"
PBXPROJ = "Tailspot.xcodeproj/project.pbxproj"
KEY = "test-key-not-a-real-one"


class XcodeCloudScripts(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.dir)
        shutil.copytree(IOS / "ci_scripts", self.dir / "ci_scripts")
        (self.dir / PBXPROJ).parent.mkdir()
        shutil.copy(IOS / PBXPROJ, self.dir / PBXPROJ)

    def hook(self, name, **env):
        script = self.dir / "ci_scripts" / name
        self.assertTrue(os.access(script, os.X_OK), f"{name} is not executable, so Xcode Cloud skips it")
        base = {"PATH": os.environ["PATH"], "HOME": str(self.dir), "TMPDIR": tempfile.gettempdir()}
        # From another folder, as nothing promises the working directory.
        return subprocess.run([str(script)], cwd="/", env={**base, **env}, capture_output=True, text=True)

    def build_numbers(self):
        return re.findall(r"CURRENT_PROJECT_VERSION = ([^;]*);", (self.dir / PBXPROJ).read_text())

    def test_every_target_gets_the_build_number_and_nothing_else_changes(self):
        before = (self.dir / PBXPROJ).read_text()
        self.assertGreater(len(self.build_numbers()), 1)
        done = self.hook("ci_pre_xcodebuild.sh", CI_BUILD_NUMBER="142")
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(set(self.build_numbers()), {"142"})
        after = (self.dir / PBXPROJ).read_text()
        self.assertEqual(after.replace("CURRENT_PROJECT_VERSION = 142;", "CURRENT_PROJECT_VERSION = 1;"), before)

    def test_without_a_build_number_the_project_is_left_alone(self):
        self.assertEqual(self.hook("ci_pre_xcodebuild.sh").returncode, 0)
        self.assertEqual(set(self.build_numbers()), {"1"})

    def test_the_analytics_key_reaches_the_file_and_the_name_the_app_reads(self):
        done = self.hook("ci_post_clone.sh", POSTHOG_API_KEY=KEY)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        # Follow the app's own chain: Info.plist names a build setting, and
        # Tailspot.xcconfig includes the file that sets it.
        setting = re.search(r"<key>PostHogAPIKey</key>\s*<string>\$\((\w+)\)</string>",
                            (IOS / "Info.plist").read_text()).group(1)
        included = re.search(r'^#include\? "([^"]+)"', (IOS / "Tailspot.xcconfig").read_text(), re.M).group(1)
        written = (self.dir / included).read_text()
        self.assertRegex(written, rf"(?m)^{setting} = {KEY}$")
        self.assertNotIn(KEY, done.stdout + done.stderr, "the key must not be in the build log")

    def test_no_key_still_builds_and_says_so(self):
        done = self.hook("ci_post_clone.sh")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("Analytics disabled", done.stdout)
        self.assertEqual(list(self.dir.glob("*.xcconfig")), [])


if __name__ == "__main__":
    unittest.main()
