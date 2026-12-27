"""Invariants between the FAA model-code map, the script that builds it and the catalog.

backend/tools/build-typecode-map.py validates its own output, but only when
someone runs it with the FAA download. These checks need no download, so they
run on every PR: a catalog change (a renamed or dropped designator) that would
break the next rebuild, or has already orphaned the committed map, fails here.

Stdlib only. Run: python3 -m unittest discover -s tools -p 'test_*.py' -v
"""
import json
import os
import runpy
import unittest
from pathlib import Path

ROOT = Path(os.environ.get('TAILSPOT_CATALOG_ROOT') or Path(__file__).resolve().parent.parent)
BUILD = runpy.run_path(str(ROOT / 'backend/tools/build-typecode-map.py'))
CAT = json.loads((ROOT / 'ios/Tailspot/Tailspot/AircraftTypes.json').read_text())
MAP = json.loads((ROOT / 'backend/data/faa-typecode-map.json').read_text())
XLSX = ROOT / 'tools/data/faa_aircraft_characteristics.xlsx'

# Family-rule targets the committed map never emits. Each is a rule that
# matched no FAA model when the map was last built: either no US plane of the
# type is registered under that maker's name, or the rule is shadowed by an
# earlier one. Not checked one by one (that needs the FAA download); listed so
# a NEW rule that matches nothing is noticed.
RULE_TARGETS_THE_MAP_NEVER_EMITS = {
    'A19N', 'A338', 'A35K', 'AT46', 'FA8X', 'G150', 'GALX', 'GOLF', 'J2',
    'RV10', 'RV3', 'TBM9',
}


def designators_not_in_catalog(cat, build, committed):
    named = ({tc for _, _, tc in build['FAMILY_RULES']} | set(build['OVERRIDES'].values())
             | {tc for _, _, tc in build['SPOT_CHECKS']} | set(committed.values()))
    return sorted(named - set(cat))


def rule_targets_never_emitted(build, committed):
    return {tc for _, _, tc in build['FAMILY_RULES']} - set(committed.values())


def failed_spot_checks(cat, build, xlsx):
    """The builder's own spot checks, against today's catalog instead of at build time."""
    valid = set(cat)
    xlsx_idx = build['build_model_index'](build['load_xlsx'](xlsx, valid), valid)
    doc_idx = build['build_model_index'](
        [(k, v.get('make', ''), v.get('model', '')) for k, v in cat.items()], valid)
    rules = build['compile_family_rules']()
    out = []
    for mfr, model, expected in build['SPOT_CHECKS']:
        got, _ = build['map_one'](mfr, model, rules, xlsx_idx, doc_idx)
        if got != expected:
            out.append(f'{mfr} {model}: expected {expected}, got {got}')
    return out


class FaaTypecodeMapTests(unittest.TestCase):
    maxDiff = None

    # Past bugs: registry typecodes with no catalog row (#528); a designator
    # renamed or dropped in the catalog while the map still points at it.
    def test_every_designator_the_map_names_is_a_catalog_row(self):
        self.assertEqual(designators_not_in_catalog(CAT, BUILD, MAP), [])

    # Past bugs: ATR, Pipistrel and Tecnam models with no typecode (#162); ten
    # Hughes 369 codes lost when the H500 row was renamed, because the builder
    # joins on display names (#495). A rename that breaks a spot-checked join
    # now fails on the PR that renames, not at the next rebuild.
    def test_builder_spot_checks_pass_against_the_catalog(self):
        self.assertTrue(XLSX.exists(), 'the FAA characteristics table is missing')
        self.assertGreaterEqual(len(BUILD['SPOT_CHECKS']), 20)
        self.assertEqual(failed_spot_checks(CAT, BUILD, XLSX), [])

    # Past bug: rules and overrides that matched nothing, unnoticed (#406, #495).
    def test_every_family_rule_target_is_emitted(self):
        self.assertEqual(sorted(rule_targets_never_emitted(BUILD, MAP) - RULE_TARGETS_THE_MAP_NEVER_EMITS), [],
                         'A family rule whose target is in no committed map entry: the rule '
                         'matches nothing, or the map was not rebuilt after the rule changed.')

    def test_per_code_overrides_are_in_the_committed_map(self):
        self.assertEqual({code: MAP.get(code) for code, tc in BUILD['OVERRIDES'].items()
                          if MAP.get(code) != tc}, {})

    def test_exception_list_holds_nothing_stale(self):
        self.assertEqual(sorted(RULE_TARGETS_THE_MAP_NEVER_EMITS - rule_targets_never_emitted(BUILD, MAP)), [])


if __name__ == '__main__':
    unittest.main()
