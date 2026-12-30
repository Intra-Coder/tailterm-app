"""test-packages.sh with a fake swift: one package stops, one fails, and the last still runs."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SWIFT = """#!/bin/bash
[[ $1 == package && $* == *Beta* ]] && sleep 60
if [[ $* == *RemoteScreen*--show-bin-path* ]]; then ${SHOW_PATH:-echo /built}; exit; fi
[[ $1 == test ]] || exit 0
case "$*" in
  *Alpha*)
    echo '◇ Test run started.'
    echo '◇ Test quick() started.'
    echo '◇ Test each(_:) started.'
    echo '◇ Test case passing 1 argument n → 1 to each(_:) started.'
    echo '◇ Test stuck() started.'
    echo '✔ Test quick() passed after 0.001 seconds.'
    echo '✔ Test each(_:) with 1 test case passed after 0.001 seconds.'
    sleep 60 ;;
  *Beta*) exit 1 ;;
esac
"""


class Packages(unittest.TestCase):
    def test_a_package_that_stops(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            for name in ("Alpha", "Beta", "Gamma"):
                (root / "Packages" / name).mkdir(parents=True)
                (root / "Packages" / name / "Package.swift").touch()
            (root / "bin").mkdir()
            (root / "bin/swift").write_text(SWIFT)
            (root / "bin/swift").chmod(0o755)
            result = subprocess.run(
                ["bash", str(Path(__file__).with_name("test-packages.sh")), str(root / "Packages")],
                env=dict(os.environ, PATH=f"{root}/bin:{os.environ['PATH']}", PACKAGE_SCRATCH=str(root / "build"),
                         PACKAGE_BUILD_LIMIT="2s", PACKAGE_TEST_LIMIT="2s"),
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30)
        output = result.stdout
        self.assertEqual(result.returncode, 1, output)
        self.assertRegex(output, "::error file=.*Alpha/Package.swift::The tests of .*Alpha did not end in 2s")
        self.assertIn("Still open:\n  stuck()\n::endgroup::", output)
        self.assertRegex(output, "::error file=.*Beta/Package.swift::Missing .* or no answer in 2s")
        self.assertRegex(output, "::error file=.*Beta/Package.swift::Tests failed")
        self.assertRegex(output, r"Gamma: build \d+ s, tests \d+ s, status 0")

    def screen(self, client, show="echo /built"):
        """RemoteScreen alone, with this script in place of the client check of PrivateRoute."""
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            for folder in ("Packages/RemoteScreen", "contracts/PrivateRoute", "bin"):
                (root / folder).mkdir(parents=True)
            (root / "Packages/RemoteScreen/Package.swift").touch()
            (root / "contracts/PrivateRoute/check-client.sh").write_text(client)
            (root / "bin/swift").write_text(SWIFT)
            (root / "bin/swift").chmod(0o755)
            result = subprocess.run(
                ["bash", str(Path(__file__).resolve().with_name("test-packages.sh")), "Packages"], cwd=root,
                env=dict(os.environ, PATH=f"{root}/bin:{os.environ['PATH']}", PACKAGE_SCRATCH=str(root / "build"),
                         PACKAGE_BUILD_LIMIT="2s", SHOW_PATH=show),
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30)
        return result.returncode, result.stdout

    def test_the_client_check_of_private_route(self):
        code, output = self.screen('echo "client of $1"')
        self.assertEqual(code, 0, output)
        self.assertIn("client of /built/Modules\n", output)
        code, output = self.screen("exit 1")
        self.assertEqual(code, 1, output)
        self.assertIn("::The client check of PrivateRoute failed", output)

    def test_the_folder_of_modules_that_never_comes(self):
        for show in ("sleep 20", "false"):
            with self.subTest(show):
                code, output = self.screen('echo "client of $1"', show)
                self.assertEqual(code, 1, output)
                self.assertRegex(output, "::error file=.*RemoteScreen/Package.swift::No folder of modules .* no answer in 2s")
                self.assertNotIn("client of", output)
                self.assertRegex(output, r"RemoteScreen: build \d+ s, tests \d+ s, status 0")


if __name__ == "__main__":
    unittest.main()
