"""Offline checks. No running proxy or real app required."""
import re
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Resources"))
import gate


class GateTests(unittest.TestCase):
    def test_path_boundaries(self):
        for root in ["", str(Path.home())]:
            for app in ["Claude", "Gemini"]:
                path = f"{root}/Applications/{app}.app/Contents/MacOS/{app}"
                self.assertTrue(re.match(gate.pattern, path))
                self.assertFalse(re.match(gate.pattern, path.replace(".app/", "Beta.app/")))
        self.assertFalse(re.match(gate.pattern, "/Applications/Browser.app/Contents/MacOS/Browser"))

    def test_rule_ownership(self):
        rules = [dict(type="ProcessPathRegex", payload=gate.pattern, proxy="REJECT"),
                 dict(type="Match", proxy="GLOBAL")]
        self.assertTrue(gate.ours(rules))
        rules[0]["payload"] = ".*"
        self.assertFalse(gate.ours(rules))

    def test_ignore_foreign_rules_on_release(self):
        with patch.object(gate, "api", side_effect=[{}, {"rules": []}]) as api:
            self.assertEqual(gate.gate(False), "plain")
            self.assertEqual(api.call_count, 2)

    def test_never_drain_unrelated_connection(self):
        entry = {"metadata": {"processPath": "/Applications/Browser.app/Contents/MacOS/Browser"}}
        with patch.object(gate, "api", return_value={"connections": [entry]}) as api:
            gate.drain()
            api.assert_called_once_with("connections")


if __name__ == "__main__":
    unittest.main()
