"""Exercise the comparison with evaluated-setting fixtures."""
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from prova import compare, protection_source


class ProvaChecks(unittest.TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.release = Path(folder.name) / "release.json"
        self.prova = Path(folder.name) / "prova.json"
        self.device = {
            "CONFIGURATION": "Release",
            "PLATFORM_NAME": "iphonesimulator",
            "PRODUCT_BUNDLE_IDENTIFIER": "tech.intrador.tailterm",
            "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator",
            "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "",
            "SWIFT_OPTIMIZATION_LEVEL": "-O",
            "SWIFT_COMPILATION_MODE": "wholemodule",
            "TAILTERM_DISPLAY_NAME": "Tailterm",
            "TARGET_BUILD_DIR": "/Build/Products/Release-iphonesimulator",
        }
        self.simulator = dict(self.device, CONFIGURATION="Prova",
                              PRODUCT_BUNDLE_IDENTIFIER="tech.intrador.tailterm.prova",
                              SUPPORTED_PLATFORMS="iphonesimulator", TAILTERM_DISPLAY_NAME="Tailterm Prova",
                              TARGET_BUILD_DIR="/Build/Products/Prova-iphonesimulator")

    def compare(self, **drift):
        for path, settings in [(self.release, self.device), (self.prova, self.simulator | drift)]:
            path.write_text(json.dumps([{"target": "Tailterm", "buildSettings": settings}]))
        compare(self.release, self.prova)

    def test_release_settings_with_simulator_identity_and_paths_pass(self):
        self.compare()

    def test_drift_fails_even_for_an_allowed_path(self):
        for key, value in {
            "SWIFT_OPTIMIZATION_LEVEL": "-Onone",
            "SWIFT_COMPILATION_MODE": "singlefile",
            "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "TAILTERMTEST",
            "TARGET_BUILD_DIR": "/Another/Prova-iphonesimulator",
            "OTHER_SWIFT_FLAGS": "-D SAMPLE",
            "PRODUCT_BUNDLE_IDENTIFIER": "tech.intrador.tailterm",
        }.items():
            with self.subTest(key=key), self.assertRaises(SystemExit):
                self.compare(**{key: value})

    def test_device_protection_probe_uses_both_source_guards(self):
        source = protection_source()
        self.assertIn("requireDurableProtection()", source.split("enum DurableFile", 1)[1])
        self.assertIn("requireStorageProtection()", source.split("struct DeviceStorage", 1)[1])


if __name__ == "__main__":
    unittest.main()
