"""Tests for tools/dependency_audit.py, with osv.dev replaced by a table.

    python3 -m unittest discover -s tools -p 'test_*.py' -v
"""

import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dependency_audit as audit  # noqa: E402

LOCK = json.dumps({"packages": {
    "": {"name": "app", "version": "1.0.0"},
    "node_modules/fastify": {"version": "5.0.0"},
    "node_modules/a/node_modules/@scope/esbuild": {"version": "0.18.0", "dev": True},
}})

DETAILS = {
    "GHSA-aaaa": {"aliases": ["CVE-1"], "database_specific": {"severity": "HIGH"}, "summary": "Bad thing"},
    "CVE-1": {"aliases": ["GHSA-aaaa"], "summary": "Bad thing"},
    "GHSA-gone": {"withdrawn": "2026-01-01", "summary": "Never mind"},
    "GHSA-low": {"database_specific": {"severity": "LOW"}, "summary": "Small thing"},
}


def osv(table):
    def ask(path, body=None):
        if path == "querybatch":
            return {"results": [
                {"vulns": [{"id": i} for i in table.get((q["package"]["name"], q["version"]), [])]}
                for q in body["queries"]]}
        return DETAILS[path.removeprefix("vulns/")]
    return ask


class DependencyAudit(unittest.TestCase):
    def test_reads_nested_and_dev_packages(self):
        self.assertEqual(audit.npm_pins("backend/package-lock.json", LOCK), {
            ("backend/package-lock.json", "npm", "fastify", "5.0.0"): False,
            ("backend/package-lock.json", "npm", "@scope/esbuild", "0.18.0"): True})
        self.assertEqual(audit.python_pins("requirements.txt", "# torch==1\nnumpy==1.26.4  # why\nloguru>=0.7\n"),
                         {("requirements.txt", "PyPI", "numpy", "1.26.4"): True})

    def test_the_repo_has_pins_of_both_kinds(self):
        kinds = {(eco, dev) for (_, eco, _, _), dev in audit.read_pins(None).items()}
        self.assertEqual(kinds, {("npm", False), ("npm", True), ("PyPI", True)})

    def test_a_vulnerable_version_is_one_line_with_its_worst_advisory(self):
        pins = audit.npm_pins("backend/package-lock.json", LOCK)
        ask = osv({("fastify", "5.0.0"): ["CVE-1", "GHSA-aaaa", "GHSA-gone", "GHSA-low"]})
        report, count = audit.render(pins, audit.advisories(pins, ask), ask)
        self.assertEqual(count, 1)
        self.assertIn("Deployed with the backend (1)", report)
        self.assertIn("high, [GHSA-aaaa]", report)
        self.assertIn("(and 1 more)", report)

    def test_clean_and_withdrawn_only_report_nothing(self):
        pins = audit.npm_pins("backend/package-lock.json", LOCK)
        for table in ({}, {("fastify", "5.0.0"): ["GHSA-gone"]}):
            ask = osv(table)
            self.assertEqual(audit.render(pins, audit.advisories(pins, ask), ask)[1], 0)

    def test_a_short_answer_is_an_error_not_a_clean_bill(self):
        with self.assertRaises(RuntimeError):
            audit.advisories(audit.npm_pins("backend/package-lock.json", LOCK), lambda *_: {"results": []})


if __name__ == "__main__":
    unittest.main()
