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

    def test_network_refuses_a_local_mac(self):
        import prova_network
        from unittest.mock import patch
        local = {"RUNNER_OS": "macOS", "GITHUB_ACTIONS": "true", "GITHUB_REPOSITORY": "Intra-Coder/tailterm-app",
                 "PROVA_RUNNER": "self-hosted"}
        with patch.object(prova_network.sys, "platform", "darwin"), patch.dict(prova_network.os.environ, local, clear=True):
            with self.assertRaises(SystemExit):
                prova_network.guard()

    def test_socket_is_transferred_before_listen(self):
        import prova_network as network
        from unittest.mock import patch
        run = network.subprocess.run

        def unprivileged(command, **options):
            self.assertEqual(command[:6], ["sudo", "-n", "/usr/bin/python3", "-I", "-S", "-c"])
            self.assertIn('bound.bind(("100.64.0.1", 22))', command[-1])
            helper = command[-1].replace('("100.64.0.1", 22)', '("127.0.0.1", 0)')
            return run([network.sys.executable, "-I", "-S", "-c", helper], **options)

        with patch.object(network, "guard"), patch.object(network.os, "geteuid", return_value=501), \
                patch.object(network.subprocess, "run", side_effect=unprivileged):
            with network.bound_socket() as listener:
                self.assertEqual(listener.getsockname()[0], "127.0.0.1")
                self.assertNotEqual(listener.getsockname()[1], 0)
                listener.listen()
                listener.settimeout(3)
                with network.socket.create_connection(listener.getsockname(), timeout=3):
                    connection, _ = listener.accept()
                    connection.close()

    def test_port_failure_stops_the_inventory_before_boot(self):
        import prova_network as network
        from unittest.mock import patch
        hosts = self.release.parent / "hosts"
        hosts.write_bytes(b"")
        with patch.object(network, "guard"), patch.object(network, "HOSTS", hosts), \
                patch.object(network, "admin") as admin, patch.object(network, "bound_socket", side_effect=PermissionError), \
                patch.object(network.subprocess, "Popen") as start:
            inventory = start.return_value
            inventory.poll.return_value = None
            with self.assertRaises(PermissionError):
                network.probe(self.release.parent, "iPhone")
            start.assert_called_once_with(["xcrun", "simctl", "list", "-j"], stdout=network.subprocess.PIPE)
            inventory.communicate.assert_not_called()
            inventory.kill.assert_called_once_with()
            admin.assert_called_with("/sbin/ifconfig", "lo0", "-alias", network.ADDRESS)

    def test_lookup_compiles_during_boot_and_runs_afterwards(self):
        import prova_network as network
        from unittest.mock import MagicMock, patch
        events = []
        inventory, boot = MagicMock(), MagicMock()
        inventory.communicate.return_value = (b"{}", None)
        inventory.returncode = 0

        def start(command, **options):
            events.append(command[2])
            return inventory if command[2] == "list" else boot

        def run(command, **options):
            events.append(command[2])
            if command[2] == "create":
                options["stdout"].write("simulator")

        def wait(timeout):
            if timeout != 5:
                events.append("ready")
            return 0

        boot.wait.side_effect = wait
        with patch.object(network, "guard"), patch.object(network, "network") as setup, \
                patch.object(network.subprocess, "Popen", side_effect=start), \
                patch.object(network.subprocess, "check_output", return_value=b"device runtime"), \
                patch.object(network.subprocess, "run", side_effect=run):
            setup.return_value.__enter__.return_value.accept.return_value = (MagicMock(), None)
            network.probe(self.release.parent, "iPad")
        self.assertEqual(events, ["list", "reserve", "create", "bootstatus", "iphonesimulator", "ready", "spawn"])

    def test_network_restores_hosts_and_alias_on_failure(self):
        import prova_network as network
        from unittest.mock import patch, call
        hosts = self.release.parent / "hosts"
        hosts.write_bytes(b"")
        with patch.object(network, "guard"), patch.object(network, "HOSTS", hosts), \
                patch.object(network, "admin") as admin, patch.object(network, "bound_socket") as socket:
            socket.return_value.__enter__.return_value.getsockname.return_value = (network.ADDRESS, 22)
            with self.assertRaisesRegex(RuntimeError, "lookup failed"):
                with network.network():
                    raise RuntimeError("lookup failed")
            socket.return_value.__enter__.return_value.listen.assert_called_once_with()
            self.assertEqual(admin.call_args_list[-2:], [
                call("/usr/bin/tee", str(hosts), data=b""),
                call("/sbin/ifconfig", "lo0", "-alias", network.ADDRESS),
            ])

    def test_device_protection_probe_uses_both_source_guards(self):
        source = protection_source()
        self.assertIn("requireDurableProtection()", source.split("enum DurableFile", 1)[1])
        self.assertIn("requireStorageProtection()", source.split("struct DeviceStorage", 1)[1])


if __name__ == "__main__":
    unittest.main()
