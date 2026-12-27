#!/usr/bin/env python3
"""Known vulnerabilities in the pinned npm and Python packages.

    python3 tools/dependency_audit.py --report report.md
    python3 tools/dependency_audit.py --base origin/main     # only what a change adds

Reads every tracked package-lock.json and requirements file, and asks osv.dev
(which carries GitHub's and PyPI's advisories) about each exact version. Only
package names and versions are sent. Stdlib only.

Vulnerable pins sat in the backend and the eval tooling until someone looked
(2026-07-12, and again in the 2026-10-24 audit). Run by
.github/workflows/dependency-audit.yml on PRs that touch a lockfile.

Prints FINDINGS as its last line when there is something to report. With
--base, an advisory the base revision already has is not reported, so a pull
request is judged only on the packages it changes.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
API = "https://api.osv.dev/v1"
BATCH = 500
SEVERITIES = ("unrated", "low", "moderate", "high", "critical")

# (file, ecosystem, name, version) -> True when it only runs on a developer's machine
Pin = tuple[str, str, str, str]


def npm_pins(rel: str, text: str) -> dict[Pin, bool]:
    pins: dict[Pin, bool] = {}
    for path, entry in json.loads(text).get("packages", {}).items():
        if not path or "version" not in entry or entry.get("link"):
            continue
        name = entry.get("name") or path.rsplit("node_modules/", 1)[-1]
        pin = (rel, "npm", name, entry["version"])
        # The backend is the only lockfile that is deployed.
        dev = bool(entry.get("dev")) or not rel.startswith("backend/")
        pins[pin] = pins.get(pin, True) and dev
    return pins


def python_pins(rel: str, text: str) -> dict[Pin, bool]:
    return {(rel, "PyPI", m.group(1), m.group(2)): True
            for m in re.finditer(r"^([A-Za-z0-9._-]+)==([^\s;#]+)", text, flags=re.M)}


def git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def read_pins(revision: str | None) -> dict[Pin, bool]:
    listing = git("ls-tree", "-r", "--name-only", revision) if revision else git("ls-files")
    pins: dict[Pin, bool] = {}
    for rel in listing.splitlines():
        name = rel.rsplit("/", 1)[-1]
        reader = npm_pins if name == "package-lock.json" else \
            python_pins if re.fullmatch(r"requirements[\w.-]*\.txt", name) else None
        if reader:
            text = git("show", f"{revision}:{rel}") if revision else (ROOT / rel).read_text(encoding="utf-8")
            pins.update(reader(rel, text))
    return pins


def fetch(path: str, body: dict | None = None) -> dict:
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(f"{API}/{path}", data=data, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=60) as reply:
        return json.load(reply)


def advisories(pins: dict[Pin, bool], ask=fetch) -> dict[tuple[str, str, str], list[str]]:
    """(ecosystem, name, version) -> advisory ids, for the vulnerable ones."""
    wanted = sorted({pin[1:] for pin in pins})
    found: dict[tuple[str, str, str], list[str]] = {}
    for start in range(0, len(wanted), BATCH):
        part = wanted[start:start + BATCH]
        reply = ask("querybatch", {"queries": [
            {"package": {"ecosystem": eco, "name": name}, "version": version} for eco, name, version in part]})
        results = reply.get("results", [])
        if len(results) != len(part):
            raise RuntimeError(f"osv.dev answered {len(results)} of {len(part)} queries")
        for key, result in zip(part, results):
            ids = sorted(v["id"] for v in (result or {}).get("vulns", []))
            if ids:
                found[key] = ids
    return found


def one_per_problem(ids: list[str], ask=fetch) -> list[tuple[str, str, str]]:
    """(id, severity, summary), withdrawn ones and second names for the same problem dropped."""
    kept: list[tuple[str, str, str]] = []
    named: set[str] = set()
    for id_ in sorted(ids, key=lambda i: (not i.startswith("GHSA-"), i)):
        detail = ask(f"vulns/{id_}")
        names = {id_, *detail.get("aliases", [])}
        if detail.get("withdrawn") or names & named:
            continue
        named |= names
        severity = str(detail.get("database_specific", {}).get("severity", "unrated")).lower()
        summary = detail.get("summary") or detail.get("details", "").split("\n", 1)[0][:140]
        kept.append((id_, severity, summary))
    return kept


def render(pins: dict[Pin, bool], found: dict[tuple[str, str, str], list[str]], ask=fetch) -> tuple[str, int]:
    cache: dict[str, dict] = {}

    def cached(path: str) -> dict:
        if path not in cache:
            cache[path] = ask(path)
        return cache[path]

    sections: dict[bool, list[str]] = {False: [], True: []}
    for pin, dev in sorted(pins.items()):
        problems = one_per_problem(found.get(pin[1:], []), cached)
        if not problems:
            continue
        # One line per package: a single upgrade settles all its advisories.
        id_, severity, summary = max(problems, key=lambda p: SEVERITIES.index(p[1]) if p[1] in SEVERITIES else 0)
        more = f" (and {len(problems) - 1} more)" if len(problems) > 1 else ""
        sections[dev].append(f"- `{pin[2]}` {pin[3]} in `{pin[0]}`: {severity}, "
                             f"[{id_}](https://osv.dev/vulnerability/{id_}): {summary}{more}")
    lines = [f"Checked {len({p[1:] for p in pins})} package versions.", ""]
    for dev, title in ((False, "Deployed with the backend"), (True, "Development and local tools only")):
        if sections[dev]:
            lines += [f"## {title} ({len(sections[dev])})", "", *sections[dev], ""]
    return "\n".join(lines), sum(map(len, sections.values()))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--report", type=Path)
    parser.add_argument("--base", help="git revision; report only what this checkout adds to it")
    args = parser.parse_args()

    pins = read_pins(None)
    if not pins:
        raise RuntimeError("no lockfiles found")
    if args.base:
        before = {pin[1:] for pin in read_pins(args.base)}
        pins = {pin: dev for pin, dev in pins.items() if pin[1:] not in before}
    report, count = render(pins, advisories(pins))
    if args.report:
        args.report.write_text(report, encoding="utf-8")
    print(report)
    if count:
        print("FINDINGS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
