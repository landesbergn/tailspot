"""Whole-catalog invariants for AircraftTypes.json and the generator's rule tables.

Each check walks every catalog row or every rule, so it fails on the next
instance of a past mistake, not only on the airframe that was fixed. The lists
below are reviewed exceptions. `test_exception_lists_hold_nothing_stale` fails
when a line no longer describes the data, so the lists can only shrink.

Stdlib only. Run: python3 -m unittest discover -s tools -p 'test_*.py' -v

TAILSPOT_CATALOG_ROOT points the checks at another copy of the repo files (used
to replay a check against the tree before a past fix).
"""
import collections
import json
import os
import re
import runpy
import unittest
from pathlib import Path

ROOT = Path(os.environ.get('TAILSPOT_CATALOG_ROOT') or Path(__file__).resolve().parent.parent)
GEN = runpy.run_path(str(ROOT / 'tools/generate-aircraft-types.py'))
CAT = json.loads((ROOT / 'ios/Tailspot/Tailspot/AircraftTypes.json').read_text())

AIRLINER_TYPES = {'narrow', 'wide', 'regional'}
PREFIX_RULES = ('_REGIONAL_RE', '_WIDE_RE', '_NARROW_RE')

# --- Reviewed exceptions -----------------------------------------------------

# Real airliners (and airliner-sized freighters) that no exact set or prefix
# rule names: the generator types them from the DOC 8643 wake category.
AIRLINERS_TYPED_BY_WAKE_CATEGORY = {
    'A178', 'A743', 'AN72',                  # Antonov An-178, An-74, An-72
    'AJ27', 'C919',                          # Comac C909, C919
    'B37M', 'B38M', 'B39M', 'B3XM',          # 737 MAX
    'B712', 'BA11', 'DC10', 'L101',          # 717, One-Eleven, DC-10, TriStar
    'R721', 'R722',                          # re-engined 727s
    'BER2',                                  # Be-200 amphibian
    'MC23', 'SU95', 'YK40', 'YK42',          # MC-21, Superjet, Yak-40, Yak-42
    'T134', 'T154', 'T204', 'T334', 'IL62',  # Tupolevs, Il-62
    'A3ST', 'BLCF',                          # Beluga, Dreamlifter
}

# KNOWN DEFECTS, found 2026-12-26 and not fixed here: rows the wake-category
# fallback types as airliners that are not airliners. A catch shows the
# narrow-body badge, and the military ones are tiered Common instead of Epic.
# Fix in the generator (MIL set or a pin), then delete the line.
NOT_AIRLINERS_TYPED_AS_AIRLINERS = {
    'BER4': 'Beriev A-40 Albatross, military amphibian',
    'BT7': 'Boeing T-7 Red Hawk trainer',
    'GJ11': 'Hongdu GJ-11 combat drone',
    'KAAN': 'TAI Kaan fighter',
    'KF21': 'KAI KF-21 fighter',
    'KZLA': 'Baykar Kizilelma combat drone',
    'LTNG': 'BAC Lightning fighter',
    'M17': 'Myasishchev M-17 high-altitude reconnaissance',
    'M55': 'Myasishchev M-55 high-altitude research',
    'MG44': 'MiG 1.44 fighter prototype',
    'Q25': 'Boeing MQ-25 tanker drone',
    'Q4': 'Northrop Grumman MQ-4 Triton drone',
    'S37': 'Sukhoi Su-47 fighter prototype',
    'X47B': 'Northrop Grumman X-47B combat drone',
    'WB57': 'Martin WB-57 research aircraft (tier pinned Legendary, badge narrow)',
    'X59': 'Lockheed Martin X-59 research aircraft (tier pinned, badge narrow)',
    'WHK2': 'Scaled White Knight Two carrier aircraft',
    'SLCH': 'Scaled Stratolaunch carrier aircraft (tier pinned, badge wide)',
}

# Makers whose designators the airliner PREFIX rules may claim. A prefix that
# starts matching another maker's row is the over-broad-prefix mistake.
PREFIX_RULE_MAKES = {
    'ATR', 'Airbus', 'Antonov', 'Boeing', 'Bombardier', 'De Havilland Canada',
    'Douglas', 'Embraer', 'Ilyushin', 'McDonnell Douglas', 'Saab',
}

# KNOWN DEFECTS: prefix alternatives that match no catalog row (dead rules).
PREFIX_ALTERNATIVES_MATCHING_NOTHING = {
    ('_REGIONAL_RE', 'E70'),   # no E70x designator; the E170 is matched by E17
    ('_REGIONAL_RE', 'J41'),   # the Jetstream 41 is JS41
}

# One prefix alternative, more than one maker, on purpose.
PREFIX_FAMILIES_WITH_TWO_MAKERS = {
    'DH8[ABCD]$': {'De Havilland Canada', 'Bombardier'},   # the Q400 is Bombardier's
}

# Models that begin with their maker's name because that IS the model name.
MODEL_REPEATS_MAKE = {
    'DG1T', 'DG80',   # DG Flugzeugbau "DG 800": written without the hyphen for the Sets
    'EPIC', 'ESCA',   # Epic Aircraft "Epic LT", "Epic Escape"
    'H500',           # MD Helicopters "MD 500 / 530"
}

# The one model that keeps a parenthetical.
MODEL_WITH_PARENTHESES = {'BE9T'}   # "90 (F90) King Air"

# Registry designators that are not one aircraft type and stay out of the
# catalog on purpose (a row would rename their catches).
GENERIC_DESIGNATORS = {
    'ULAC', 'GLID', 'GLIM', 'BALL', 'GYRO', 'UHEL', 'SHIP', 'PARA', 'DRON',
    'ZZZZ', 'GND', 'TWR', 'SERV', 'EMER',
}

# A typecode the registry gives this many US planes needs a row or a line below.
FLEET_ROW_FLOOR = 10

# KNOWN DEFECTS: typecodes the registry emits that have no catalog row, so
# their catches score as an unknown type (10 points, Common).
TYPECODES_WITH_NO_ROW = {
    'S10S': 'Stemme S10 motor glider, 84 US planes',
    'FFLO': 'not identified, 72 US planes',
    'VFHC': 'not identified, 60 US planes',
    'PITA': 'Pitts, 39 US planes',
    'PK20': 'not identified, 36 US planes',
    'SB39': 'not identified, 35 US planes',
    'LAE1': 'not identified, 25 US planes',
    'KODI': 'Kodiak under its old designator (the row is K100), 21 US planes',
    'PITE': 'Pitts, 11 US planes',
    'QINT': 'not identified, 10 US planes',
    'BSC3': 'caught once; looks like a registry typo for BCS3 (A220-300)',
}

CORPORATE_MAKE = re.compile(
    r'\(\d+\)|^The |\b(Corp|Corporation|Inc|Incorporated|Company|Ltd|Llc|Gmbh)\b\.?$', re.I)


# --- Finders: pure functions over (catalog, generator), reused by the replays --

def rule_type(gen, code):
    """The type the exact sets and prefix rules give a code on their own."""
    return gen['aircraft_type'](code, {})


def prefix_alternatives(gen):
    """(rule name, alternative) for each branch of the three airliner prefix rules."""
    out = []
    for name in PREFIX_RULES:
        pattern = gen[name].pattern
        if not (pattern.startswith('^(') and pattern.endswith(')')):
            raise AssertionError(f'{name} is no longer ^(a|b|c): update prefix_alternatives')
        out += [(name, alt) for alt in pattern[2:-1].split('|')]
    return out


def airliners_typed_by_fallback(cat, gen):
    return sorted(c for c, e in cat.items()
                  if e['type'] in AIRLINER_TYPES and rule_type(gen, c) != e['type'])


def rows_disagreeing_with_rule_tables(cat, gen):
    return sorted(f"{c}: rules say {rule_type(gen, c)}, catalog says {e['type']}"
                  for c, e in cat.items()
                  if rule_type(gen, c) != 'ga' and rule_type(gen, c) != e['type'])


def dead_prefix_alternatives(cat, gen):
    return {(name, alt) for name, alt in prefix_alternatives(gen)
            if not any(re.match(f'^(?:{alt})', c) for c in cat)}


def prefix_rows_from_other_makers(cat, gen):
    return sorted(f"{c} ({cat[c]['make']} {cat[c]['model']}) matches {name}"
                  for c in cat for name in PREFIX_RULES
                  if gen[name].match(c) and cat[c]['make'] not in PREFIX_RULE_MAKES
                  and rule_type(gen, c) in AIRLINER_TYPES)


def prefix_families_with_mixed_makers(cat, gen):
    out = {}
    for _, alt in prefix_alternatives(gen):
        makes = {cat[c]['make'] for c in cat if re.match(f'^(?:{alt})', c)}
        if len(makes) > 1:
            out[alt] = makes
    return out


def rows_off_the_generators_tier(cat, gen):
    out = []
    for code, e in cat.items():
        expected = gen['aircraft_rarity'](code, {}, e['type'])
        # Helicopters are typed ga and default to Uncommon; the DOC 8643 field
        # that marks them is not bundled, so that one value is allowed for ga.
        if e['rarity'] != expected and not (e['type'] == 'ga' and e['rarity'] == 'uncommon'):
            out.append(f"{code}: generator says {expected}, catalog says {e['rarity']}")
    return sorted(out)


def name_pins_not_applied(cat, gen):
    return sorted(f"{code}: pinned {pin}, catalog has {(cat[code]['make'], cat[code]['model']) if code in cat else 'no row'}"
                  for code, pin in gen['OVERRIDES'].items()
                  if code not in cat or (cat[code]['make'], cat[code]['model']) != tuple(pin))


def models_repeating_the_make(cat):
    out = []
    for code, e in cat.items():
        make, model = e['make'].lower(), e['model'].lower()
        if model.startswith(make + ' ') or model.startswith(make.split()[0] + ' '):
            out.append(code)
    return sorted(out)


def corporate_makes(cat):
    return sorted({e['make'] for e in cat.values() if CORPORATE_MAKE.search(e['make'])})


def makes_spelled_two_ways(cat):
    spellings = collections.defaultdict(set)
    for e in cat.values():
        spellings[re.sub(r'[^a-z0-9]', '', e['make'].lower())].add(e['make'])
    return sorted(sorted(v) for v in spellings.values() if len(v) > 1)


def census_codes_with_no_row(cat, gen):
    caught = set(gen['CAUGHT_AIRFRAMES'])
    fleet = {c for c, n in gen['US_FLEET'].items() if n >= FLEET_ROW_FLOOR}
    return sorted((caught | fleet) - set(cat) - GENERIC_DESIGNATORS)


# --- Tests ---------------------------------------------------------------------

class CatalogInvariantTests(unittest.TestCase):
    maxDiff = None

    # Past bugs: ~55 military jets tagged narrow/wide (feat/guess-round-ui,
    # 2026-07-09); ~50 bizjets and 12 regionals typed narrow (4e6ab723);
    # warbird jets with the airliner badge (#329).
    def test_every_airliner_row_is_named_by_a_rule_or_reviewed(self):
        unreviewed = (set(airliners_typed_by_fallback(CAT, GEN))
                      - AIRLINERS_TYPED_BY_WAKE_CATEGORY - set(NOT_AIRLINERS_TYPED_AS_AIRLINERS))
        self.assertFalse(
            sorted(f"{c} ({CAT[c]['make']} {CAT[c]['model']}, {CAT[c]['type']})" for c in unreviewed),
            'Typed as an airliner only by wake category. Add the code to MIL / BIZ / REGIONAL '
            'in the generator, or to AIRLINERS_TYPED_BY_WAKE_CATEGORY if it really is one.')

    # Past bugs: heavy narrow-bodies typed wide (#211); catalog rows left on a
    # type the rule tables no longer give (#406).
    def test_catalog_types_agree_with_the_rule_tables(self):
        self.assertEqual(rows_disagreeing_with_rule_tables(CAT, GEN), [])

    # Past bug: prefix rules and overrides that matched nothing, unnoticed (#406).
    def test_every_prefix_alternative_matches_a_row(self):
        self.assertEqual(dead_prefix_alternatives(CAT, GEN) - PREFIX_ALTERNATIVES_MATCHING_NOTHING, set())

    # Past bug: over-broad airliner prefixes turned light aircraft into
    # airliners (A31, DH80, SF31 ... #406).
    def test_prefix_rules_claim_only_airliner_makers(self):
        self.assertEqual(prefix_rows_from_other_makers(CAT, GEN), [])

    # Past bug: DC-9 variants split across two makers, MD-11 under Boeing (#211).
    def test_one_maker_per_prefix_family(self):
        mixed = {alt: makes for alt, makes in prefix_families_with_mixed_makers(CAT, GEN).items()
                 if makes != PREFIX_FAMILIES_WITH_TWO_MAKERS.get(alt)}
        self.assertEqual(mixed, {})

    # Past bugs: tiers left behind by a generator change (#406, 2026-06-29
    # re-tier); a hand edit of the JSON that the next regeneration undoes.
    def test_every_tier_is_the_generators(self):
        self.assertEqual(rows_off_the_generators_tier(CAT, GEN), [])

    # Past bugs: dead overrides (#406); name pins for warbirds and the DA40
    # (#329, #504) that only work while the designator still exists.
    def test_every_name_pin_is_applied(self):
        self.assertEqual(name_pins_not_applied(CAT, GEN), [])

    # Past bugs: doubled brands and raw maker strings (v0.1.4 "THE BOEING
    # COMPANY", v0.2.0, 4430c39e's 57 names).
    def test_names_are_clean(self):
        self.assertEqual(sorted(set(models_repeating_the_make(CAT)) - MODEL_REPEATS_MAKE), [],
                         'model repeats its make')
        self.assertEqual(corporate_makes(CAT), [], 'make carries a corporate form or an ICAO (n) suffix')
        self.assertEqual(makes_spelled_two_ways(CAT), [], 'one maker spelled two ways')
        self.assertEqual(sorted(c for c, e in CAT.items()
                                if '(' in e['model'] and c not in MODEL_WITH_PARENTHESES), [],
                         'model keeps a parenthetical')
        for code, e in CAT.items():
            for field in ('make', 'model'):
                with self.subTest(code=code, field=field):
                    self.assertTrue(e[field].strip())
                    self.assertEqual(e[field], ' '.join(e[field].split()))

    # Past bug: 83 registry typecodes with no row, so glider catches scored as
    # an unknown type and read Common (#528).
    def test_census_typecodes_have_a_row(self):
        self.assertEqual(sorted(set(census_codes_with_no_row(CAT, GEN)) - set(TYPECODES_WITH_NO_ROW)), [],
                         'Caught, or registered to 10+ US planes, with no catalog row.')

    def test_exception_lists_hold_nothing_stale(self):
        fallback = set(airliners_typed_by_fallback(CAT, GEN))
        self.assertEqual(sorted(AIRLINERS_TYPED_BY_WAKE_CATEGORY - fallback), [])
        self.assertEqual(sorted(set(NOT_AIRLINERS_TYPED_AS_AIRLINERS) - fallback), [],
                         'fixed: delete the line')
        self.assertFalse(AIRLINERS_TYPED_BY_WAKE_CATEGORY & set(NOT_AIRLINERS_TYPED_AS_AIRLINERS))
        self.assertEqual(PREFIX_ALTERNATIVES_MATCHING_NOTHING - dead_prefix_alternatives(CAT, GEN), set())
        mixed = prefix_families_with_mixed_makers(CAT, GEN)
        self.assertEqual({a: m for a, m in PREFIX_FAMILIES_WITH_TWO_MAKERS.items() if mixed.get(a) != m}, {})
        self.assertEqual(sorted(MODEL_REPEATS_MAKE - set(models_repeating_the_make(CAT))), [])
        self.assertEqual(sorted(c for c in MODEL_WITH_PARENTHESES if '(' not in CAT.get(c, {}).get('model', '')), [])
        self.assertEqual(sorted(GENERIC_DESIGNATORS & set(CAT)), [])
        self.assertEqual(sorted(set(TYPECODES_WITH_NO_ROW) - set(census_codes_with_no_row(CAT, GEN))), [],
                         'has a row now, or left the census: delete the line')
        makes_in_use = {CAT[c]['make'] for c in CAT for name in PREFIX_RULES if GEN[name].match(c)}
        self.assertEqual(sorted(PREFIX_RULE_MAKES - makes_in_use), [])


if __name__ == '__main__':
    unittest.main()
