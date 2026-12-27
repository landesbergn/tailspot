"""Container smoke test for tailspot.app: build the real image, ask it things.

    python3 -m unittest discover -s web/tests/container -v

Stdlib only. Needs docker. Builds web/Dockerfile with web/ as the context
(what `flyctl deploy` does from web/), runs it on a free local port and
checks real HTTP responses. web/tests/test_site.py reads the files; this
runs nginx, because every breakage below was invisible in the files:

  - nginx refused to start: an unknown directive on the preview, and an
    unquoted `{8}` in a `location ~` regex (PR #283)
  - CSS/JS never reached returning visitors for 7 days: `immutable` on
    filenames that don't change (commit e37b5b39)
  - the homepage, invite page and CSS/JS went out with no security headers:
    an `add_header` in a location drops the inherited ones (PR #378)
  - invite links did nothing in Instagram's browser, and pasted invites
    previewed as the App Store listing (PRs #314, #442): /c/CODE depends on
    the User-Agent
  - the www -> apex redirect must spare /.well-known/ and /c/

Routes come from the files in web/public, so a new page is covered without
touching this file. A new `location` block in nginx.conf that no route
reaches fails Coverage below until a route is added for it.

Without docker the container tests SKIP, loudly. With REQUIRE_DOCKER=1 (set
by the Web container workflow) they FAIL instead, so CI can never pass
without having run them.

This directory has no __init__.py on purpose: it keeps
`python3 -m unittest discover -s web/tests` from finding this file and
starting docker in the Web preview workflow.
"""

import atexit
import collections
import http.client
import json
import os
import pathlib
import re
import secrets
import shutil
import subprocess
import sys
import time
import unittest

WEB = pathlib.Path(__file__).resolve().parents[2]
PUBLIC = WEB / "public"

APEX = "tailspot.app"
WWW = "www.tailspot.app"
ASSOCIATION = "/.well-known/apple-app-site-association"
ONE_DAY = 86400

# The least security_headers.conf may hold. Everything else in that file is
# checked too; this stops a deleted line from passing quietly.
REQUIRED_SECURITY_HEADERS = {
    "X-Content-Type-Options",
    "X-Frame-Options",
    "Referrer-Policy",
    "Strict-Transport-Security",
}

IMAGE_SUFFIXES = {".ico", ".png", ".jpg", ".jpeg", ".svg", ".woff", ".woff2"}

# Invite codes: 6 or 8 characters from A-Z minus I, L, O plus 2-9.
VALID_CODES = ["K7M4QD", "k7m4qd", "K7M4QD2P", "K7M4QD/"]
INVALID_CODES = ["K7M4QD2O", "short", "K7M4QD2", "K7M4Q1", "K7M4QD2PA"]

_IPHONE = ("Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) "
           "AppleWebKit/605.1.15 (KHTML, like Gecko) ")

# Real browsers: these get the 302 to the App Store.
BROWSERS = {
    "iPhone Safari": _IPHONE + "Version/18.5 Mobile/15E148 Safari/604.1",
    "iPhone Chrome": _IPHONE + "CriOS/138.0.7204.156 Mobile/15E148 Safari/604.1",
    "Mac Chrome": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
                  "(KHTML, like Gecko) Chrome/138.0.0.0 Safari/537.36",
    "Android Chrome": "Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 "
                      "(KHTML, like Gecko) Chrome/138.0.0.0 Mobile Safari/537.36",
    "curl": "curl/8.7.1",
    "no User-Agent": None,
}

# Browsers built into other apps: the 302 does nothing in there, so they get
# invite.html and its buttons.
IN_APP_BROWSERS = {
    "Instagram": _IPHONE + "Mobile/15E148 Instagram 390.0.0.28.85 "
                 "(iPhone16,2; iOS 18_5; en_US; en; scale=3.00; 1290x2796; 753917260)",
    "Facebook": _IPHONE + "Mobile/15E148 [FBAN/FBIOS;FBAV/512.0.0.52.98;FBBV/735013399;"
                "FBDV/iPhone16,2;FBMD/iPhone;FBSN/iOS;FBSV/18.5;FBSS/3;FBLC/en_US;FBOP/5]",
    "Threads": _IPHONE + "Mobile/15E148 Barcelona 380.0.0.30.70 "
               "(iPhone16,2; iOS 18_5; en_US; en; scale=3.00; 1290x2796; 731048517)",
    "TikTok": _IPHONE + "Mobile/15E148 musical_ly_39.5.0 JsSdk/2.0 NetType/WIFI "
              "Channel/App Store ByteLocale/en Region/US BytedanceWebview/d8a21c6",
    "Snapchat": _IPHONE + "Mobile/15E148 Snapchat/13.40.0.36 (like Safari/8621.2.5.10.10, panda)",
    "X": _IPHONE + "Mobile/15E148 Twitter for iPhone/11.5",
    "LinkedIn": _IPHONE + "Mobile/15E148 [LinkedInApp]/9.31.2000",
}

# Link-preview fetchers: they get invite.html for its Open Graph tags.
PREVIEW_BOTS = {
    "Facebook": "facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)",
    "Twitterbot": "Twitterbot/1.0",
    "iMessage": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_11_1) AppleWebKit/601.2.4 "
                "(KHTML, like Gecko) Version/9.0.1 Safari/601.2.4 "
                "facebookexternalhit/1.1 Facebot Twitterbot/1.0",
    "WhatsApp": "WhatsApp/2.23.20.0 i",
    "Slack": "Slackbot-LinkExpanding 1.0 (+https://api.slack.com/robots)",
    "Discord": "Mozilla/5.0 (compatible; Discordbot/2.0; +https://discordapp.com)",
    "Telegram": "TelegramBot (like TwitterBot)",
    "LinkedIn": "LinkedInBot/1.0 (compatible; Mozilla/5.0; Apache-HttpClient +http://www.linkedin.com)",
}


# ---------------------------------------------------------------- helpers ---
# Pure functions over the files in web/. Checked without docker by the
# Helpers and Coverage classes below.

def internal_port():
    """The port Fly sends traffic to, from fly.toml."""
    ports = set(re.findall(r"^\s*internal_port\s*=\s*(\d+)", (WEB / "fly.toml").read_text(), re.M))
    if len(ports) != 1:
        raise AssertionError(f"fly.toml should name one internal_port, found {sorted(ports)}")
    return int(ports.pop())


def parse_security_headers(text):
    """[(name, value, has_always)] for every add_header line that isn't a comment."""
    found = []
    for line in text.splitlines():
        line = line.strip()
        if line.startswith("#"):
            continue
        m = re.match(r'add_header\s+(\S+)\s+"([^"]*)"\s*(always)?\s*;', line)
        if m:
            found.append((m.group(1), m.group(2), bool(m.group(3))))
    return found


def security_headers():
    """{name: value} that every response must carry, from security_headers.conf."""
    return {name: value for name, value, _ in
            parse_security_headers((WEB / "security_headers.conf").read_text())}


def public_files():
    """Every file under web/public as a posix path relative to it, dotfiles included."""
    return sorted(p.relative_to(PUBLIC).as_posix() for p in PUBLIC.rglob("*") if p.is_file())


def public_dirs():
    return sorted(p.relative_to(PUBLIC).as_posix() for p in PUBLIC.rglob("*") if p.is_dir())


def is_content_hashed(path):
    """True for names like style.3f9a1c2b.css: the only ones `immutable` is safe on."""
    return re.search(r"[.-][0-9a-f]{8,}\.[a-z0-9]+$", path.rsplit("/", 1)[-1]) is not None


# cache is one of: html, code, image, association, other.
#   html         no-cache + must-revalidate
#   code         no-cache (CSS/JS)
#   image        max-age of one day
#   association  no-cache + must-revalidate
#   other        nginx.conf states no intent; only "never long-cached" applies
Route = collections.namedtuple("Route", "path file status cache")


def cache_class(rel):
    if "/" + rel == ASSOCIATION:
        return "association"
    suffix = pathlib.PurePosixPath(rel).suffix.lower()
    if suffix == ".html":
        return "html"
    if suffix in (".css", ".js"):
        return "code"
    if suffix in IMAGE_SUFFIXES:
        return "image"
    return "other"


def routes():
    """One route per file in web/public, plus / and the extensionless page URLs."""
    out = []
    for rel in public_files():
        if rel == "404.html":
            # `internal` in nginx.conf: asking for it by name is itself a 404,
            # answered with this page.
            out.append(Route("/404.html", rel, 404, "other"))
        else:
            out.append(Route("/" + rel, rel, 200, cache_class(rel)))
    out.append(Route("/", "index.html", 200, "html"))
    for rel in public_files():
        if "/" not in rel and rel.endswith(".html") and rel != "404.html":
            # try_files $uri.html serves these from `location /`.
            out.append(Route("/" + rel[:-len(".html")], rel, 200, "other"))
    return out


def cache_directives(values):
    """All Cache-Control header lines of one response -> {directive: value-or-None}."""
    out = {}
    for value in values or []:
        for part in value.split(","):
            part = part.strip().lower()
            if part:
                key, _, val = part.partition("=")
                out[key.strip()] = val.strip() or None
    return out


Location = collections.namedtuple("Location", "modifier pattern")


def nginx_locations(text):
    """Every `location` block header in an nginx config, in file order."""
    out = []
    for line in text.splitlines():
        if line.lstrip().startswith("#"):
            continue
        m = re.match(r'\s*location\s+(?:(=|~\*|~|\^~)\s+)?(?:"([^"]+)"|(\S+))\s*\{', line)
        if m:
            out.append(Location(m.group(1) or "", m.group(2) or m.group(3)))
    return out


def pick_location(locations, path):
    """Which location nginx picks for a request path (before any internal redirect)."""
    for loc in locations:
        if loc.modifier == "=" and loc.pattern == path:
            return loc
    prefixes = [l for l in locations if l.modifier in ("", "^~") and path.startswith(l.pattern)]
    best = max(prefixes, key=lambda l: len(l.pattern), default=None)
    if best is not None and best.modifier == "^~":
        return best
    for loc in locations:
        if loc.modifier in ("~", "~*"):
            flags = re.I if loc.modifier == "~*" else 0
            if re.search(loc.pattern, path, flags):
                return loc
    return best


def app_store_id():
    """The App Store id, from the homepage's apple-itunes-app tag."""
    m = re.search(r'name="apple-itunes-app"\s+content="app-id=(\d+)',
                  (PUBLIC / "index.html").read_text(encoding="utf-8"))
    if not m:
        raise AssertionError("index.html has no apple-itunes-app tag to read the app id from")
    return m.group(1)


# ----------------------------------------------------------------- docker ---

def _run(cmd, timeout=60):
    return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          text=True, timeout=timeout)


def docker_problem():
    """None when docker can run containers, else a sentence saying why not."""
    if shutil.which("docker") is None:
        return "the docker command is not installed"
    try:
        info = _run(["docker", "info"], timeout=30)
    except (OSError, subprocess.TimeoutExpired) as e:
        return f"`docker info` did not run: {e}"
    if info.returncode != 0:
        return "`docker info` failed (is the daemon running?): " + info.stdout.strip()[-300:]
    return None


class _Site:
    """The one container every test class shares. Built on first use."""
    image = None
    container = None
    port = None
    started = False
    error = None        # the first start failure, raised again for later classes
    build_log = ""
    warned = False


def _teardown():
    """Remove the container and the image. Safe to call twice; never raises."""
    container, image = _Site.container, _Site.image
    _Site.container = _Site.image = None
    for cmd in ((["docker", "rm", "-f", "-v", container]) if container else None,
                (["docker", "rmi", "-f", image]) if image else None):
        if cmd:
            try:
                _run(cmd, timeout=60)
            except (OSError, subprocess.TimeoutExpired):
                pass


def _logs():
    if not _Site.container:
        return "(no container)"
    try:
        return _run(["docker", "logs", "--tail", "80", _Site.container]).stdout
    except (OSError, subprocess.TimeoutExpired) as e:
        return f"(could not read docker logs: {e})"


def _running():
    r = _run(["docker", "inspect", "-f", "{{.State.Running}} {{.RestartCount}}", _Site.container])
    return r.returncode == 0 and r.stdout.split()[:1] == ["true"]


def _start():
    # Registered before anything is created, so a failed build or a container
    # that never answers is still cleaned up. atexit covers Ctrl-C.
    atexit.register(_teardown)
    unittest.addModuleCleanup(_teardown)

    _Site.image = f"tailspot-www-smoke:{secrets.token_hex(6)}"
    # Same inputs as production: `flyctl deploy` runs from web/ with an empty
    # [build] section, so the Dockerfile is web/Dockerfile and the context web/.
    build = _run(["docker", "build", "-t", _Site.image, "-f", str(WEB / "Dockerfile"), str(WEB)],
                 timeout=600)
    _Site.build_log = build.stdout
    if build.returncode != 0:
        raise AssertionError("docker build failed:\n" + build.stdout[-4000:])

    port = internal_port()
    # No --rm: when nginx dies on a bad config the logs must still be there.
    # An empty host port lets docker pick a free one.
    run = _run(["docker", "run", "-d", "-p", f"127.0.0.1::{port}", _Site.image])
    if run.returncode != 0:
        raise AssertionError("docker run failed:\n" + run.stdout[-2000:])
    _Site.container = run.stdout.strip().splitlines()[-1]

    deadline = time.monotonic() + 40
    last = "no attempt yet"
    while True:
        if not _running():
            raise AssertionError(
                "the container stopped right after starting. nginx most likely "
                "rejected its config (see PR #283). Its output:\n" + _logs())
        if _Site.port is None:
            mapped = _run(["docker", "port", _Site.container, f"{port}/tcp"])
            m = re.search(r":(\d+)\s*$", mapped.stdout.strip().splitlines()[0]) if mapped.stdout.strip() else None
            if m:
                _Site.port = int(m.group(1))
        if _Site.port is not None:
            try:
                fetch("/")
                return
            except (OSError, http.client.HTTPException) as e:
                last = repr(e)
        if time.monotonic() > deadline:
            raise AssertionError(
                f"nothing answered on port {port} of the container within 40 s "
                f"(last error: {last}). Does nginx still listen on the "
                f"internal_port in fly.toml? Its output:\n" + _logs())
        time.sleep(0.25)


def site():
    """Start the container once; skip or fail when docker isn't there."""
    if _Site.started:
        if _Site.error:
            raise AssertionError(f"the container did not start earlier in this run: {_Site.error}")
        return _Site
    problem = docker_problem()
    if problem:
        banner = (
            "\n" + "!" * 78 + "\n"
            "!! CONTAINER SMOKE TEST NOT RUN: " + problem + "\n"
            "!! Nothing here checked that nginx starts, the security headers, the\n"
            "!! cache headers, the invite routes or the www redirect.\n"
            "!! CI runs it with REQUIRE_DOCKER=1 (Web container workflow).\n"
            + "!" * 78 + "\n")
        if os.environ.get("REQUIRE_DOCKER") == "1":
            raise AssertionError("REQUIRE_DOCKER=1 but docker is unavailable: " + problem)
        if not _Site.warned:      # once, not once per test class
            _Site.warned = True
            sys.stderr.write(banner)
            sys.stderr.flush()
        raise unittest.SkipTest("docker unavailable: " + problem)
    _Site.started = True
    try:
        _start()
    except BaseException as e:
        _Site.error = str(e)[:600] or repr(e)
        _teardown()
        raise
    return _Site


Response = collections.namedtuple("Response", "status headers body")


def fetch(path, ua=BROWSERS["iPhone Safari"], host=APEX, extra=None):
    """One GET against the container. Never follows redirects."""
    headers = {"Host": host, "Accept-Encoding": "identity", "Connection": "close"}
    if ua is not None:
        headers["User-Agent"] = ua
    headers.update(extra or {})
    conn = http.client.HTTPConnection("127.0.0.1", _Site.port, timeout=10)
    try:
        conn.request("GET", path, headers=headers)
        r = conn.getresponse()
        return Response(r.status, r.headers, r.read())
    finally:
        conn.close()


class ContainerCase(unittest.TestCase):
    maxDiff = None

    @classmethod
    def setUpClass(cls):
        site()

    def cache(self, response):
        return cache_directives(response.headers.get_all("Cache-Control"))

    def assertInvitePage(self, r, why):
        self.assertEqual(r.status, 200, why)
        self.assertTrue((r.headers.get("Content-Type") or "").startswith("text/html"), why)
        self.assertEqual(r.body, (PUBLIC / "invite.html").read_bytes(), why)

    def assertAppStoreRedirect(self, r, why):
        self.assertEqual(r.status, 302, why)
        location = r.headers.get("Location") or ""
        self.assertTrue(location.startswith("https://apps.apple.com/"), f"{why}: {location}")
        self.assertIn("id" + app_store_id(), location, why)
        self.assertIn("ct=Challenge%20Invite", location, why)


# ------------------------------------------------- checks without docker ---

class Helpers(unittest.TestCase):
    """The parsing this file leans on, against the real files. No docker."""

    def test_security_headers_conf_parses_to_the_full_set(self):
        parsed = parse_security_headers((WEB / "security_headers.conf").read_text())
        names = [name for name, _, _ in parsed]
        self.assertEqual(len(names), len(set(names)), "a header is set twice")
        self.assertLessEqual(REQUIRED_SECURITY_HEADERS, set(names),
                             "security_headers.conf lost a header this site must send")
        # Without `always`, nginx leaves the header off 404s and other errors.
        self.assertEqual([n for n, _, always in parsed if not always], [])
        self.assertRegex(security_headers()["Strict-Transport-Security"], r"max-age=\d{7,}")

    def test_ports_agree(self):
        port = internal_port()
        for name in ("fly.toml", "fly.preview.toml"):
            found = set(re.findall(r"^\s*internal_port\s*=\s*(\d+)", (WEB / name).read_text(), re.M))
            self.assertEqual(found, {str(port)}, name)
        self.assertRegex((WEB / "nginx.conf").read_text(), rf"(?m)^\s*listen\s+{port}\s*;")

    def test_routes_cover_every_public_file(self):
        found = routes()
        paths = {r.path for r in found}
        for rel in public_files():
            self.assertIn("/" + rel, paths)
        self.assertIn("/", paths)
        self.assertIn(ASSOCIATION, paths, "the dot-directory must be walked too")
        self.assertIn("/privacy", paths)
        for kind in ("html", "code", "image", "association"):
            self.assertTrue([r for r in found if r.cache == kind], f"no {kind} route found")
        for r in found:
            self.assertTrue((PUBLIC / r.file).is_file(), r)

    def test_cache_directives(self):
        self.assertEqual(cache_directives(["no-cache", "no-cache, must-revalidate"]),
                         {"no-cache": None, "must-revalidate": None})
        self.assertEqual(cache_directives(["Max-Age=86400, immutable"]),
                         {"max-age": "86400", "immutable": None})
        self.assertEqual(cache_directives(None), {})

    def test_content_hash_detection(self):
        self.assertTrue(is_content_hashed("/style.3f9a1c2b.css"))
        self.assertTrue(is_content_hashed("/app-0123456789abcdef.js"))
        for stable in ("/style.css", "/analytics.js", "/img/og-image.jpg",
                       "/16147985971573ef518b036a6f5d03b3.txt"):
            self.assertFalse(is_content_hashed(stable), stable)

    def test_user_agent_samples_are_distinct_audiences(self):
        # A sample that carries another audience's token would test nothing.
        self.assertEqual(set(BROWSERS) & set(IN_APP_BROWSERS), set())
        for ua in BROWSERS.values():
            self.assertNotRegex(ua or "", r"(?i)instagram|fba[nv]/|twitterbot|facebookexternalhit")


class Coverage(unittest.TestCase):
    """Every location block in nginx.conf is reached by a route below. No docker."""

    def test_every_location_block_is_exercised(self):
        locations = nginx_locations((WEB / "nginx.conf").read_text())
        self.assertGreaterEqual(len(locations), 6, "nginx.conf's location blocks did not parse")
        paths = [r.path for r in routes()] + ["/c/" + c for c in VALID_CODES]
        reached = {pick_location(locations, p) for p in paths}
        missed = [l for l in locations if l not in reached]
        self.assertEqual(missed, [], (
            "nginx.conf has a location block that no route in this test "
            "requests. Add a route (and what it should answer) to "
            "web/tests/container/test_container.py."))

    def test_invite_code_samples_match_the_invite_location(self):
        locations = nginx_locations((WEB / "nginx.conf").read_text())
        invite = [l for l in locations if l.pattern.startswith("^/c/")]
        self.assertEqual(len(invite), 1, "expected one /c/ location in nginx.conf")
        for code in VALID_CODES:
            self.assertEqual(pick_location(locations, "/c/" + code), invite[0], code)
        for code in INVALID_CODES:
            self.assertNotEqual(pick_location(locations, "/c/" + code), invite[0], code)


# ---------------------------------------------------- checks with docker ---

class Startup(ContainerCase):
    """PR #283: nginx crash-looped on a config it could not parse."""

    def test_nginx_accepts_its_config(self):
        r = _run(["docker", "exec", _Site.container, "nginx", "-t"])
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn("test is successful", r.stdout)

    def test_container_stays_up(self):
        self.assertTrue(_running(), "the container exited:\n" + _logs())
        self.assertEqual(fetch("/").status, 200)


class Content(ContainerCase):
    """The image holds the whole of web/public and serves each file as itself."""

    def test_every_file_is_served_byte_for_byte(self):
        for route in routes():
            with self.subTest(path=route.path):
                r = fetch(route.path)
                self.assertEqual(r.status, route.status)
                self.assertEqual(r.body, (PUBLIC / route.file).read_bytes())

    def test_content_types(self):
        # nosniff is on, so a wrong type on CSS or JS breaks the page outright.
        expected = {".html": ("text/html",), ".css": ("text/css",),
                    ".js": ("application/javascript", "text/javascript"),
                    ".svg": ("image/svg+xml",), ".png": ("image/png",),
                    ".jpg": ("image/jpeg",), ".xml": ("text/xml", "application/xml"),
                    ".txt": ("text/plain",)}
        for route in routes():
            want = expected.get(pathlib.PurePosixPath(route.path).suffix.lower())
            if want:
                with self.subTest(path=route.path):
                    got = (fetch(route.path).headers.get("Content-Type") or "").split(";")[0].strip()
                    self.assertIn(got, want)

    def test_unknown_path_is_the_404_page(self):
        for path in ("/no-such-page", "/no-such-page.html", "/no-such.css", "/img/no-such.png"):
            with self.subTest(path=path):
                r = fetch(path)
                self.assertEqual(r.status, 404)
                self.assertEqual(r.body, (PUBLIC / "404.html").read_bytes())


class SecurityHeaders(ContainerCase):
    """PR #378: pages went out with no security headers or HSTS.

    nginx inherits server-level add_header only into a location with none of
    its own, so one new `add_header` in a location silently drops all of
    these there. Every kind of response is asked for, not a sample.
    """

    def requests(self):
        code = "/c/" + VALID_CODES[0]
        out = [(r.path, {}) for r in routes()]
        out += [("/" + d + "/", {}) for d in public_dirs()]
        out += [("/no-such-page", {}), ("/no-such-page.html", {}), ("/no-such.css", {}),
                ("/img/no-such.png", {}), ("/c/" + INVALID_CODES[0], {})]
        out += [(code, {"ua": ua}) for ua in (BROWSERS["iPhone Safari"],
                                              IN_APP_BROWSERS["Instagram"],
                                              PREVIEW_BOTS["Facebook"])]
        out += [("/", {"host": WWW}), ("/privacy.html", {"host": WWW}),
                ("/style.css", {"host": WWW}), (ASSOCIATION, {"host": WWW}),
                (code, {"host": WWW}),
                (code, {"host": WWW, "ua": IN_APP_BROWSERS["Instagram"]})]
        return out

    def test_every_response_carries_every_header_once(self):
        want = security_headers()
        self.assertLessEqual(REQUIRED_SECURITY_HEADERS, set(want))
        for path, kwargs in self.requests():
            r = fetch(path, **kwargs)
            for name, value in want.items():
                with self.subTest(path=path, status=r.status, header=name,
                                  host=kwargs.get("host", APEX)):
                    self.assertEqual(r.headers.get_all(name), [value])


class Caching(ContainerCase):
    """Commit e37b5b39: `immutable` on stable filenames froze CSS/JS for 7 days."""

    def test_nothing_with_a_stable_filename_is_cached_for_long(self):
        for route in routes():
            if is_content_hashed(route.path):
                continue
            with self.subTest(path=route.path):
                cc = self.cache(fetch(route.path))
                self.assertNotIn("immutable", cc)
                self.assertLessEqual(int(cc.get("max-age") or 0), ONE_DAY)
                self.assertLessEqual(int(cc.get("s-maxage") or 0), ONE_DAY)

    def test_css_and_js_revalidate_every_time(self):
        for route in routes():
            if route.cache != "code":
                continue
            with self.subTest(path=route.path):
                r = fetch(route.path)
                cc = self.cache(r)
                self.assertIn("no-cache", cc)
                self.assertIn(cc.get("max-age"), (None, "0"))
                # "Revalidate" only works with a validator: unchanged -> 304.
                etag = r.headers.get("ETag")
                self.assertTrue(etag, "no ETag to revalidate against")
                again = fetch(route.path, extra={"If-None-Match": etag})
                self.assertEqual(again.status, 304)

    def test_html_revalidates_every_time(self):
        for route in routes():
            if route.cache != "html":
                continue
            with self.subTest(path=route.path):
                cc = self.cache(fetch(route.path))
                self.assertIn("no-cache", cc)
                self.assertIn("must-revalidate", cc)
                self.assertIn(cc.get("max-age"), (None, "0"))

    def test_images_cache_for_a_day(self):
        for route in routes():
            if route.cache != "image":
                continue
            with self.subTest(path=route.path):
                self.assertEqual(self.cache(fetch(route.path)).get("max-age"), str(ONE_DAY))


class InviteLinks(ContainerCase):
    """PRs #314 and #442: what /c/CODE answers depends on who is asking."""

    def test_browsers_go_to_the_app_store(self):
        for name, ua in BROWSERS.items():
            for code in VALID_CODES:
                with self.subTest(browser=name, code=code):
                    self.assertAppStoreRedirect(fetch("/c/" + code, ua=ua), name)

    def test_in_app_browsers_get_the_invite_page(self):
        # #442: Instagram's browser drops the 302, so a tap did nothing.
        for name, ua in IN_APP_BROWSERS.items():
            for code in VALID_CODES:
                with self.subTest(app=name, code=code):
                    self.assertInvitePage(fetch("/c/" + code, ua=ua), name)

    def test_link_preview_bots_get_the_invite_page(self):
        # #314: a pasted invite previewed as the App Store listing.
        for name, ua in PREVIEW_BOTS.items():
            for code in VALID_CODES:
                with self.subTest(bot=name, code=code):
                    self.assertInvitePage(fetch("/c/" + code, ua=ua), name)

    def test_invite_page_is_never_cached(self):
        r = fetch("/c/" + VALID_CODES[0], ua=IN_APP_BROWSERS["Instagram"])
        cc = self.cache(r)
        self.assertIn("no-cache", cc)
        self.assertIn("must-revalidate", cc)

    def test_invite_page_describes_an_invite_not_the_app_store(self):
        page = (PUBLIC / "invite.html").read_text(encoding="utf-8")
        self.assertIn('property="og:title"', page)
        self.assertIn("img/invite-preview.jpg", page)

    def test_codes_that_cannot_exist_are_a_404_for_everyone(self):
        for code in INVALID_CODES:
            for name, ua in (("Safari", BROWSERS["iPhone Safari"]),
                             ("Instagram", IN_APP_BROWSERS["Instagram"]),
                             ("Facebook bot", PREVIEW_BOTS["Facebook"])):
                with self.subTest(code=code, who=name):
                    r = fetch("/c/" + code, ua=ua)
                    self.assertEqual(r.status, 404)
                    self.assertEqual(r.body, (PUBLIC / "404.html").read_bytes())


class WwwRedirect(ContainerCase):
    """www -> apex for pages, but never for /.well-known/ or /c/ (universal links)."""

    def spared(self, path):
        return path.startswith("/.well-known/") or path.startswith("/c/")

    def test_every_other_route_redirects_to_the_apex(self):
        paths = [r.path for r in routes()] + ["/no-such-page", "/privacy.html?utm_source=x"]
        for path in paths:
            if self.spared(path):
                continue
            with self.subTest(path=path):
                r = fetch(path, host=WWW)
                self.assertEqual(r.status, 301)
                self.assertEqual(r.headers.get("Location"), "https://" + APEX + path)

    def test_association_file_is_served_on_www_with_no_redirect(self):
        r = fetch(ASSOCIATION, host=WWW)
        self.assertEqual(r.status, 200)
        self.assertIsNone(r.headers.get("Location"))
        self.assertEqual(r.body, (PUBLIC / ASSOCIATION.lstrip("/")).read_bytes())

    def test_invite_links_on_www_behave_as_on_the_apex(self):
        # invite.html's "Open in Tailspot" links to /c/CODE on the other host;
        # a 301 back to the apex would put the tap on the same host again.
        for code in VALID_CODES:
            with self.subTest(code=code, who="Safari"):
                self.assertAppStoreRedirect(fetch("/c/" + code, host=WWW), "www")
            with self.subTest(code=code, who="Instagram"):
                self.assertInvitePage(
                    fetch("/c/" + code, host=WWW, ua=IN_APP_BROWSERS["Instagram"]), "www")
            with self.subTest(code=code, who="iMessage"):
                self.assertInvitePage(
                    fetch("/c/" + code, host=WWW, ua=PREVIEW_BOTS["iMessage"]), "www")

    def test_other_hosts_are_not_redirected(self):
        for host in (APEX, "tailspot-www-preview.fly.dev", "localhost"):
            with self.subTest(host=host):
                self.assertEqual(fetch("/privacy.html", host=host).status, 200)


class AssociationFile(ContainerCase):
    """iOS ignores the file unless it is JSON, at this path, with no redirect."""

    def test_served_as_json_on_both_hosts(self):
        for host in (APEX, WWW):
            with self.subTest(host=host):
                r = fetch(ASSOCIATION, host=host)
                self.assertEqual(r.status, 200)
                content_type = (r.headers.get("Content-Type") or "").split(";")[0].strip()
                self.assertEqual(content_type, "application/json")
                self.assertIn("applinks", json.loads(r.body))
                cc = self.cache(r)
                self.assertIn("no-cache", cc)
                self.assertIn("must-revalidate", cc)


if __name__ == "__main__":
    unittest.main()
