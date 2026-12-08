# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import unittest
from urllib.parse import quote

from mock_addon import VIDEO, RELEASE, DURATION_MS, semantic_response


class ProtocolTest(unittest.TestCase):
    origin = "http://127.0.0.1:8787"

    def get(self, service, route):
        return semantic_response(service, route.split("/"), self.origin)

    def test_catalog_matches_exact_escaped_search(self):
        found = self.get("video", "catalog/movie/mock/search=synthetic%20color.json")
        self.assertEqual(found["metas"], [VIDEO])
        page_two = self.get("video", "catalog/movie/mock/search=synthetic&skip=20.json")
        self.assertEqual(page_two["metas"], [])

    def test_timing_requires_the_release(self):
        route = "mirushin/v1/segments/movie/mock%3Afilm/"
        self.assertIsNone(self.get("timing", route + "release=other.json"))
        found = self.get("timing", route + f"release={quote(RELEASE)}&durationMs={DURATION_MS}.json")
        self.assertEqual(found["releaseId"], RELEASE)
        self.assertEqual(found["durationMs"], DURATION_MS)

    def test_schema_definitions_validate_examples(self):
        try:
            from jsonschema import Draft202012Validator, FormatChecker
        except ImportError:
            self.skipTest("Install jsonschema to validate the Extended definitions.")
        schema = json.loads((Path(__file__).parent.parent / "schemas/mirushin-v1.schema.json").read_text())
        Draft202012Validator.check_schema(schema)
        for service, definition, endpoint in [
            ("video", "capabilities", "capabilities.json"),
            ("manga", "catalog", "catalog/manga/shorts.json"),
            ("manga", "meta", "meta/manga/mock%3Acomic.json"),
            ("manga", "chapters", "chapters/manga/mock%3Acomic.json"),
            ("manga", "pages", "pages/manga/mock%3Achapter%3A1.json"),
            ("video", "streamDetails", "stream-details/movie/mock%3Afilm.json"),
            ("timing", "segments", f"segments/movie/mock%3Afilm/release={quote(RELEASE)}.json"),
        ]:
            with self.subTest(endpoint=endpoint):
                Draft202012Validator({**schema, "$ref": f"#/$defs/{definition}"},
                                     format_checker=FormatChecker()).validate(
                    self.get(service, "mirushin/v1/" + endpoint)
                )


if __name__ == "__main__":
    unittest.main()
