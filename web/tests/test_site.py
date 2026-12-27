"""Static checks for tailspot.app: SEO plumbing and the things it must not break.

    python3 -m unittest discover -s web/tests -v

Stdlib only, no network. Runs in the Web preview workflow before every
preview deploy. What it guards:
  - one h1, a unique title, description and canonical per indexable page
  - the catch counter never ships a number in the HTML
  - the JSON-LD parses, uses real schema.org types, and the FAQPage on
    how-it-works.html matches its visible FAQ word for word
  - the homepage stays one clean screen; the long copy lives on
    how-it-works.html, which every footer links to
  - robots.txt, sitemap.xml and the IndexNow key are consistent
  - the www -> apex redirect spares /.well-known/ and /c/ (universal links)
  - every button's text is readable on its background, no phone loses the hero
    photo, and Reduce Motion keeps the photo rotation
  - the apple-itunes-app tag, Open Graph tags and the invite routes survive
"""

import html
import html.parser
import json
import pathlib
import re
import sys
import unittest

WEB = pathlib.Path(__file__).resolve().parent.parent
PUBLIC = WEB / "public"
sys.path.insert(0, str(WEB / "tools"))
import sitemap  # noqa: E402  (web/tools/sitemap.py)

ORIGIN = "https://tailspot.app"


class InlineScripts(html.parser.HTMLParser):
    """The text of every <script> block in a page."""

    def __init__(self, text):
        super().__init__()
        self.scripts = []
        self._inside = False
        self.feed(text)

    def handle_starttag(self, tag, attrs):
        if tag == "script":
            self._inside = True
            self.scripts.append("")

    def handle_endtag(self, tag):
        if tag == "script":
            self._inside = False

    def handle_data(self, data):
        if self._inside:
            self.scripts[-1] += data


class Page(html.parser.HTMLParser):
    """Collects the head tags, headings and JSON-LD of one page."""

    def __init__(self, text):
        super().__init__(convert_charrefs=True)
        self.title = ""
        self.meta = {}        # name/property -> [content, ...]
        self.links = []       # (rel, href)
        self.h1 = 0
        self.jsonld = []
        self._in = None
        self._buf = []
        self.feed(text)

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag == "title":
            self._in, self._buf = "title", []
        elif tag == "meta":
            key = a.get("name") or a.get("property")
            if key:
                self.meta.setdefault(key, []).append(a.get("content", ""))
        elif tag == "link":
            self.links.append((a.get("rel"), a.get("href")))
        elif tag == "h1":
            self.h1 += 1
        elif tag == "script" and a.get("type") == "application/ld+json":
            self._in, self._buf = "ld", []

    def handle_data(self, data):
        if self._in:
            self._buf.append(data)

    def handle_endtag(self, tag):
        if self._in == "title" and tag == "title":
            self.title, self._in = "".join(self._buf).strip(), None
        elif self._in == "ld" and tag == "script":
            self.jsonld.append("".join(self._buf))
            self._in = None

    def canonicals(self):
        return [href for rel, href in self.links if rel == "canonical"]


def read(name):
    return (PUBLIC / name).read_text(encoding="utf-8")


def parse(name):
    return Page(read(name))


class IndexablePages(unittest.TestCase):
    def test_every_sitemap_page_has_its_own_canonical_title_and_description(self):
        titles, descriptions = set(), set()
        for filename, path in sitemap.PAGES.items():
            with self.subTest(page=filename):
                p = parse(filename)
                self.assertEqual(p.canonicals(), [ORIGIN + path])
                self.assertTrue(p.title)
                self.assertNotIn(p.title, titles, "duplicate <title>")
                titles.add(p.title)
                desc = p.meta.get("description", [])
                self.assertEqual(len(desc), 1, "one meta description")
                self.assertNotIn(desc[0], descriptions, "duplicate description")
                descriptions.add(desc[0])
                self.assertNotIn("noindex", " ".join(p.meta.get("robots", [])))

    def test_non_indexable_pages_stay_noindex_and_out_of_the_sitemap(self):
        for filename in ("404.html", "invite.html"):
            with self.subTest(page=filename):
                self.assertIn("noindex", parse(filename).meta.get("robots", [""])[0])
                self.assertNotIn(filename, sitemap.PAGES)

    def test_every_html_file_is_accounted_for(self):
        # A new page must be added to the sitemap or be deliberately noindex.
        for f in PUBLIC.glob("*.html"):
            with self.subTest(page=f.name):
                p = parse(f.name)
                self.assertTrue(
                    f.name in sitemap.PAGES or "noindex" in " ".join(p.meta.get("robots", [])),
                    "add it to web/tools/sitemap.py PAGES, or mark it noindex",
                )


class Homepage(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.src = read("index.html")
        cls.page = Page(cls.src)

    def test_one_h1(self):
        self.assertEqual(self.page.h1, 1)

    def test_counter_ships_no_number(self):
        # The count and its label are injected only after /v1/stats answers.
        m = re.search(r'<p class="hero-stat"[^>]*>(.*?)</p>', self.src, re.S)
        self.assertIsNotNone(m)
        text = re.sub(r"<[^>]+>", "", m.group(1)).strip()
        self.assertEqual(text, "", "the counter line must be empty in the served HTML")
        self.assertNotRegex(self.src, r'hero-stat-count">\s*\d')

    def test_stays_one_screen(self):
        # The long-form copy belongs on how-it-works.html, not here.
        self.assertNotIn('class="about', self.src)
        self.assertNotIn("faq-item", self.src)
        self.assertEqual(self.src.count("<main"), 0)

    def test_head_describes_the_app(self):
        self.assertIn("plane spotting game for iPhone", self.page.title)
        self.assertIn("ADS-B", self.page.meta["description"][0])

    def test_preserved_tags(self):
        self.assertEqual(self.page.meta.get("apple-itunes-app"), ["app-id=6773470079"])
        for key in ("og:title", "og:description", "og:type", "og:url", "og:image",
                    "twitter:card", "twitter:image"):
            with self.subTest(tag=key):
                self.assertTrue(self.page.meta.get(key), f"{key} missing")

    def test_no_render_blocking_scripts_in_head(self):
        head = self.src.split("</head>")[0]
        # Case-insensitive: HTML tag names are, so <SCRIPT> must not slip past.
        for tag in re.findall(r"<script\b[^>]*>", head, re.I):
            t = tag.lower()
            with self.subTest(tag=tag):
                self.assertTrue("defer" in t or "async" in t or "application/ld+json" in t)


# Every schema.org type and property the JSON-LD may use. Checked against the
# schema.org vocabulary (schemaorg-current-https.jsonld) when added; a new
# one goes here only after the same check.
SCHEMA_TYPES = {"MobileApplication", "Offer", "AggregateRating", "FAQPage", "Question", "Answer"}
SCHEMA_PROPERTIES = {
    "name", "alternateName", "description", "url", "image", "screenshot",
    "operatingSystem", "applicationCategory", "applicationSubCategory",
    "downloadUrl", "installUrl", "offers", "aggregateRating", "price",
    "priceCurrency", "ratingValue", "ratingCount", "bestRating", "worstRating",
    "mainEntity", "acceptedAnswer", "text",
}


class TierColours(unittest.TestCase):
    def test_match_the_app(self):
        """The site's tier colours are the app's Rarity.textTint."""
        swift = (WEB.parent / "ios/Tailspot/Tailspot/GameSystem.swift").read_text(encoding="utf-8")
        tint = swift[swift.index("var tint: Color"):swift.index("var textTint: Color")]
        text = swift[swift.index("var textTint: Color"):swift.index("var basePoints")]
        css = read("style.css")

        def app(block, tier):
            return re.search(rf"case \.{tier}:\s+return Color\(hex: 0x(\w{{6}})\)", block).group(1)

        def site(var):
            return re.search(rf"--{var}:\s+#(\w{{6}});", css).group(1)

        self.assertEqual(site("green"), app(tint, "uncommon"))
        self.assertEqual(site("violet"), app(text, "epic"))
        self.assertEqual(site("gold"), app(tint, "legendary"))


class HowItWorks(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.src = read("how-it-works.html")
        cls.page = Page(cls.src)

    def test_one_h1(self):
        self.assertEqual(self.page.h1, 1)

    def test_body_copy_is_in_the_html(self):
        text = re.sub(r"<[^>]+>", " ", self.src)
        for phrase in ("plane spotting game for iPhone", "catch real planes",
                       "identifies the planes overhead", "ADS-B", "Legendary",
                       "Challenges with friends", "iOS 26.2 or later"):
            with self.subTest(phrase=phrase):
                self.assertIn(phrase, text)

    def test_every_footer_links_here(self):
        # Every page with a site footer, this one and 404 included.
        for f in PUBLIC.glob("*.html"):
            src = f.read_text(encoding="utf-8")
            if '<footer class="site-footer">' not in src:
                continue
            footer = src.split('<footer class="site-footer">', 1)[1]
            with self.subTest(page=f.name):
                self.assertRegex(footer, r'href="/?how-it-works\.html"')


class StructuredData(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.home = [json.loads(b) for b in Page(read("index.html")).jsonld]
        cls.src = read("how-it-works.html")
        cls.hiw = [json.loads(b) for b in Page(cls.src).jsonld]
        cls.blocks = cls.home + cls.hiw
        cls.by_type = {b["@type"]: b for b in cls.blocks}

    def walk(self, node):
        if isinstance(node, dict):
            for k, v in node.items():
                if k == "@type":
                    self.assertIn(v, SCHEMA_TYPES)
                elif k != "@context":
                    self.assertIn(k, SCHEMA_PROPERTIES)
                self.walk(v)
        elif isinstance(node, list):
            for v in node:
                self.walk(v)

    def test_blocks_parse_and_use_known_schema_org_terms(self):
        self.assertEqual([b["@type"] for b in self.home], ["MobileApplication"])
        self.assertEqual([b["@type"] for b in self.hiw], ["FAQPage"])
        for b in self.blocks:
            self.assertEqual(b["@context"], "https://schema.org")
            self.walk(b)

    def test_mobile_application(self):
        app = self.by_type["MobileApplication"]
        for key in ("name", "description", "operatingSystem", "applicationCategory",
                    "offers", "downloadUrl", "image", "url"):
            self.assertIn(key, app)
        self.assertEqual(app["applicationCategory"], "GameApplication")
        self.assertIn("id6773470079", app["downloadUrl"])
        self.assertEqual(app["offers"]["price"], "0")
        self.assertEqual(app["url"], ORIGIN + "/")

    def test_faq_matches_the_visible_faq(self):
        visible = [
            (html.unescape(q).strip(), html.unescape(a).strip())
            for q, a in re.findall(
                r'<div class="faq-item">\s*<h3>(.*?)</h3>\s*<p>(.*?)</p>', self.src, re.S)
        ]
        self.assertGreaterEqual(len(visible), 3)
        ld = [(q["name"], q["acceptedAnswer"]["text"])
              for q in self.by_type["FAQPage"]["mainEntity"]]
        self.assertEqual(ld, visible)


# ── style.css, read as rules ─────────────────────────────────────────────────

def css_rules(text):
    """[(media query or "", selector, {property: value})] in source order."""
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    rules = []

    def walk(block, media):
        i = 0
        while (open_ := block.find("{", i)) >= 0:
            head = block[i:open_].split(";")[-1].strip()
            depth, j = 1, open_ + 1
            while depth:
                depth += {"{": 1, "}": -1}.get(block[j], 0)
                j += 1
            body = block[open_ + 1:j - 1]
            if head.startswith("@media"):
                walk(body, head[len("@media"):].strip())
            elif not head.startswith("@"):
                declarations = dict(
                    (part.strip() for part in line.split(":", 1)) for line in body.split(";") if ":" in line)
                for selector in head.split(","):
                    rules.append((media, " ".join(selector.split()), declarations))
            i = j

    walk(text, "")
    return rules


class Elements(html.parser.HTMLParser):
    """Every element as its path of (tag, classes, id) from the root."""

    VOID = {"area", "base", "br", "col", "hr", "img", "input", "link", "meta", "path", "source"}

    def __init__(self, text):
        super().__init__(convert_charrefs=True)
        self.stack, self.paths = [], []
        self.feed(text)

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        self.stack.append((tag, set((a.get("class") or "").split()), a.get("id")))
        self.paths.append(list(self.stack))
        if tag in self.VOID:
            self.stack.pop()

    def handle_startendtag(self, tag, attrs):
        self.handle_starttag(tag, attrs)
        if tag not in self.VOID:
            self.stack.pop()

    def handle_endtag(self, tag):
        for i in range(len(self.stack) - 1, -1, -1):
            if self.stack[i][0] == tag:
                del self.stack[i:]
                return


def specificity(selector):
    return (selector.count("#"), len(re.findall(r"[.\[]|(?<!:):(?!:)", selector)),
            len(re.findall(r"(?:^|\s)[a-z]", selector)))


def matches(selector, path):
    """Does a plain descendant selector match the last element of `path`?
    Selectors with states, attributes or combinators do not (not needed here)."""
    if re.search(r"[:\[>+~]", selector):
        return False

    def one(part, element):
        tag, classes, id_ = element
        name = re.match(r"[a-z][a-z0-9]*|\*", part)
        return ((not name or name.group(0) in ("*", tag))
                and set(re.findall(r"\.([\w-]+)", part)) <= classes
                and all(wanted == id_ for wanted in re.findall(r"#([\w-]+)", part)))

    parts = selector.split()
    if not one(parts[-1], path[-1]):
        return False
    rest = parts[:-1]
    for element in reversed(path[:-1]):
        if rest and one(rest[-1], element):
            rest = rest[:-1]
    return not rest


def luminance(hex_color):
    h = hex_color.lstrip("#")
    h = "".join(c * 2 for c in h) if len(h) == 3 else h
    channels = [int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    r, g, b = (c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4 for c in channels)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def contrast(a, b):
    hi, lo = sorted((luminance(a), luminance(b)), reverse=True)
    return (hi + 0.05) / (lo + 0.05)


class Styles(unittest.TestCase):
    """Three ways the stylesheet has broken the site. No browser: these read
    the cascade for the few elements concerned."""

    @classmethod
    def setUpClass(cls):
        cls.css = read("style.css")

    def value(self, rules, path, prop):
        """The colour `prop` ends up with, as #hex, or None."""
        best = max(((specificity(sel), i, decl[prop]) for i, (media, sel, decl) in enumerate(rules)
                    if not media and prop in decl and matches(sel, path)), default=None)
        if best is None:
            return None
        named = re.fullmatch(r"var\((--[\w-]+)\)", best[2])
        if not named:
            return best[2]
        return next(d[named.group(1)] for _, sel, d in rules if sel == ":root" and named.group(1) in d)

    def unreadable_buttons(self, css, pages):
        rules, found, seen = css_rules(css), [], 0
        for page, source in pages.items():
            for path in Elements(source).paths:
                if "btn" not in path[-1][1]:
                    continue
                seen += 1
                text = self.value(rules, path, "color")
                behind = self.value(rules, path, "background")
                if behind in (None, "none", "transparent"):   # an outline button sits on the page
                    behind = self.value(rules, [("body", set(), None)], "background")
                if contrast(text, behind) < 4.5:
                    found.append(f"{page}: {sorted(path[-1][1])} is {text} on {behind}")
        return found, seen

    def test_every_button_is_readable_where_it_sits(self):
        # `.content a` outranked .btn-primary and drew the support button cyan
        # on cyan (support page, 2026-07-21).
        pages = {f.name: f.read_text(encoding="utf-8") for f in PUBLIC.glob("*.html")}
        found, seen = self.unreadable_buttons(self.css, pages)
        self.assertEqual(found, [])
        self.assertGreaterEqual(seen, 5)
        broken = self.css.replace(".content a.btn-primary { color: #04121b; }", "")
        self.assertNotEqual(broken, self.css)
        self.assertEqual(len(self.unreadable_buttons(broken, pages)[0]), 1)

    # The shortest portrait viewport to support: an iPhone SE in Safari, whose
    # bars take about 115 of its 667 points (measured in PR #199).
    SHORTEST_PHONE = 553

    def hero_hidden_at(self, css):
        """The media queries that hide part of the hero photo on a real phone."""
        parts = {"hero-visual", "catch", "catch-frame", "catch-photo"}
        found = []
        for media, selector, decl in css_rules(css):
            if decl.get("display") != "none" and decl.get("visibility") != "hidden":
                continue
            if not parts & set(re.findall(r"\.([\w-]+)", selector.split()[-1])):
                continue
            for query in media.split(","):
                limit = re.search(r"max-height:\s*(\d+)px", query)
                if "landscape" not in query and (limit is None or int(limit.group(1)) >= self.SHORTEST_PHONE):
                    found.append(f"{selector} @media {query.strip()}")
        return found

    def test_no_phone_loses_the_hero_photo(self):
        # Hidden under a 700px viewport height, which is every iPhone once
        # Safari's bars are taken off (PR #199).
        self.assertIn('class="hero-visual', read("index.html"))
        self.assertEqual(self.hero_hidden_at(self.css), [])
        old = self.css + "@media (max-width: 820px) and (max-height: 700px), (max-height: 510px) { .hero-visual { display: none; } }"
        self.assertEqual(len(self.hero_hidden_at(old)), 1)

    def test_reduce_motion_keeps_the_photos_changing(self):
        # Reduce Motion stopped the rotation outright and later cut the fade to
        # a jump. The photos are content; a fade is the calm alternative (PR #200).
        reduced = [(sel, decl) for media, sel, decl in css_rules(self.css) if "reduced-motion" in media]
        blanket = any(sel == "*" and "none" in decl.get("transition", "") for sel, decl in reduced)
        for part in (".catch-photo", ".catch-meta"):
            with self.subTest(part=part):
                merged = {k: v for sel, decl in reduced if sel == part for k, v in decl.items()}
                if blanket:
                    self.assertIn("opacity !important", merged.get("transition-property", ""))
                    self.assertRegex(merged.get("transition-duration", ""), r"var\(--catch-[\w-]*fade\) !important")
        for name in ("--catch-fade", "--catch-meta-fade"):
            self.assertRegex(self.css, rf"{name}:\s*[1-9]\d*ms")
        # The rotation script must not look at the preference at all.
        scripts = InlineScripts(read("index.html")).scripts
        rotation = [s for s in scripts if "'.catch-photo'" in s]
        self.assertEqual(len(rotation), 1)
        # The catch counter shares the script block and may ask.
        self.assertNotIn("reduced-motion", rotation[0].split("'.hero-stat'")[0])


class CrawlFiles(unittest.TestCase):
    def test_robots_allows_everyone_and_lists_the_sitemap(self):
        lines = [l.split("#")[0].strip() for l in read("robots.txt").splitlines()]
        lines = [l for l in lines if l]
        self.assertIn("User-agent: *", lines)
        self.assertIn(f"Sitemap: {ORIGIN}/sitemap.xml", lines)
        # No Disallow with a value anywhere, so no bot (Bingbot, ClaudeBot,
        # Claude-SearchBot, OAI-SearchBot, GPTBot, PerplexityBot...) is blocked.
        for l in lines:
            if l.lower().startswith("disallow:"):
                self.assertEqual(l.split(":", 1)[1].strip(), "", l)

    def test_committed_sitemap_lists_exactly_the_public_pages(self):
        xml = read("sitemap.xml")
        locs = re.findall(r"<loc>(.*?)</loc>", xml)
        self.assertEqual(locs, [ORIGIN + p for p in sitemap.PAGES.values()])
        self.assertFalse([l for l in locs if "/c/" in l or "invite" in l or "404" in l])
        mods = re.findall(r"<lastmod>(.*?)</lastmod>", xml)
        self.assertEqual(len(mods), len(locs))
        for m in mods:
            self.assertRegex(m, r"^\d{4}-\d{2}-\d{2}$")

    def test_generator_output_has_the_same_shape(self):
        built = sitemap.build()
        self.assertEqual(re.findall(r"<loc>(.*?)</loc>", built),
                         re.findall(r"<loc>(.*?)</loc>", read("sitemap.xml")))

    def test_one_indexnow_key_file_that_names_itself(self):
        keys = [f for f in PUBLIC.glob("*.txt") if re.fullmatch(r"[0-9a-f]{32}", f.stem)]
        self.assertEqual(len(keys), 1)
        self.assertEqual(keys[0].read_text(), keys[0].stem)


class Nginx(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.conf = (WEB / "nginx.conf").read_text()

    def apex_redirect(self, host_and_uri):
        m = re.search(r'map "\$host\$uri" \$redirect_to_apex \{.*?"~\*(.*?)" 1;', self.conf, re.S)
        self.assertIsNotNone(m, "redirect map not found")
        # nginx's "~*" is case-insensitive PCRE; Python's re reads this pattern the same.
        return re.search(m.group(1), host_and_uri, re.I) is not None

    def test_www_redirects_to_apex(self):
        for path in ("/", "/privacy.html", "/support", "/style.css", "/img/og-image.jpg",
                     "/sitemap.xml", "/robots.txt"):
            with self.subTest(path=path):
                self.assertTrue(self.apex_redirect("www.tailspot.app" + path))
        self.assertIn("return 301 https://tailspot.app$request_uri;", self.conf)

    def test_universal_link_paths_are_never_redirected(self):
        for path in ("/.well-known/apple-app-site-association", "/c/K7M4QD", "/c/k7m4qd2x/"):
            with self.subTest(path=path):
                self.assertFalse(self.apex_redirect("www.tailspot.app" + path))

    def test_other_hosts_are_untouched(self):
        for host in ("tailspot.app", "tailspot-www-preview.fly.dev", "localhost"):
            with self.subTest(host=host):
                self.assertFalse(self.apex_redirect(host + "/privacy.html"))

    def test_invite_routes_survive(self):
        self.assertIn("location = /.well-known/apple-app-site-association", self.conf)
        self.assertIn('location ~* "^/c/([a-hj-km-np-z2-9]{6}|[a-hj-km-np-z2-9]{8})/?$"', self.conf)
        self.assertIn("rewrite ^ /invite.html last;", self.conf)
        self.assertIn("$in_app_browser", self.conf)


if __name__ == "__main__":
    unittest.main()
