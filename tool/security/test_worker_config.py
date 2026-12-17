"""Check the public Worker templates without reading local settings."""
import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]


class WorkerConfigTest(unittest.TestCase):
    def test_auth_uses_local_bindings(self):
        root = ROOT / "mirushin-auth"
        template = json.loads((root / "wrangler.jsonc").read_text())
        self.assertEqual(template["name"], "mirushin-auth-example")
        for key in ("account_id", "routes", "route", "env"):
            self.assertNotIn(key, template)
        self.assertEqual(template["kv_namespaces"], [
            {"binding": "WATCH_PARTY", "id": "replace-with-your-kv-namespace-id"}
        ])
        variables = template["vars"]
        self.assertEqual(variables["SHIKIMORI_REDIRECT_URI"], "https://auth.example.org/callback")
        self.assertEqual(variables["GOOGLE_WEB_CLIENT_ID"], "")
        self.assertEqual(variables["GOOGLE_DESKTOP_CLIENT_ID"], "")
        types = (root / "worker-configuration.d.ts").read_text()
        for name in variables:
            self.assertIn(f"{name}: string;", types)
        self.assertIn("--config wrangler.local.jsonc",
                      json.loads((root / "package.json").read_text())["scripts"]["deploy"])

    def test_airing_push_uses_example_namespace(self):
        template = json.loads((ROOT / "airing-push/wrangler.jsonc").read_text())
        self.assertEqual(template["name"], "mirushin-airing-push-example")
        self.assertNotIn("account_id", template)
        self.assertNotIn("vars", template)
        self.assertEqual(template["ratelimits"][0]["namespace_id"], "1")
