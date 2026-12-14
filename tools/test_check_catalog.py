"""Run: python3 -m unittest tools/test_check_catalog.py"""
import json, os, sys, unittest

sys.path.insert(0, os.path.dirname(__file__))
from check_catalog import problems

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def cat(*captions):
    return {"videos": [{"id": i, "caption": c, "category": "coastal", "lat": 1.0, "lng": 2.0}
                       for i, c in enumerate(captions, 1)]}


class CheckCatalogTest(unittest.TestCase):
    def test_real_okina_is_clean(self):
        self.assertEqual(problems(cat("Kaʻanapali Surf, Maui", "Hoʻokipa Beach")), [])

    def test_double_escaped_unicode_is_rejected(self):
        # What the R2 catalog actually contained: json "Ka\\u02bbanapali"
        bad = json.loads('{"videos":[{"id":48,"caption":"Ka\\\\u02bbanapali Surf, Maui"}]}')
        errs = problems(bad)
        self.assertEqual(len(errs), 1)
        self.assertIn("\\u02bb", errs[0])

    def test_swift_style_escape_is_rejected(self):
        self.assertTrue(problems(cat("Ka\\u{02BB}anapali")))

    def test_duplicate_ids_and_missing_caption(self):
        c = {"videos": [{"id": 1, "caption": "A"}, {"id": 1, "caption": ""}]}
        errs = problems(c)
        self.assertTrue(any("duplicate" in e for e in errs))
        self.assertTrue(any("missing caption" in e for e in errs))

    def test_control_characters_rejected(self):
        self.assertTrue(problems(cat("Maui​")))

    def test_shipped_catalog_is_clean(self):
        with open(os.path.join(ROOT, "catalog.json"), encoding="utf-8") as f:
            self.assertEqual(problems(json.load(f)), [])

    def test_hidden_video_69_is_gone(self):
        with open(os.path.join(ROOT, "catalog.json"), encoding="utf-8") as f:
            ids = {v["id"] for v in json.load(f)["videos"]}
        self.assertNotIn(69, ids)


if __name__ == "__main__":
    unittest.main()
