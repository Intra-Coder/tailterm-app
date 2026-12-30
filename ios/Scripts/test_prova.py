"""Exercise Prova's build and file protection checks without Apple tools."""
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import unittest

from prova import APP, IOS, compare, driver_settings, protection_source


class ProvaChecks(unittest.TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.work = Path(folder.name)
        self.release = {
            "CONFIGURATION": "Release",
            "PLATFORM_NAME": "iphonesimulator",
            "PRODUCT_BUNDLE_IDENTIFIER": "tech.intrador.tailterm",
            "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator",
            "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "",
            "SWIFT_OPTIMIZATION_LEVEL": "-O",
            "SWIFT_COMPILATION_MODE": "wholemodule",
            "TAILTERM_DISPLAY_NAME": "Tailterm",
            "TARGET_BUILD_DIR": "/Build/Products/Release-iphonesimulator",
            # Xcode's derived setting shapes, with a synthetic DerivedData root.
            "FRAMEWORK_SEARCH_PATHS": (
                '"/Build/Products/Release-iphonesimulator" '
                '/Build/Products/Release-iphonesimulator/PackageFrameworks '
                '"/Build/Intermediates.noindex/Tailterm.build/Release.build/Frameworks"'
            ),
            "SWIFT_RESPONSE_FILE_PATH_normal_arm64": (
                "/Build/Intermediates.noindex/Tailterm.build/Release-iphonesimulator/Tailterm.build/"
                "Objects-normal/arm64/Tailterm.SwiftFileList"
            ),
            "TEMP_DIR": "/Build/Intermediates.noindex/Tailterm.build/Release-iphonesimulator/Tailterm.build",
            "TEMP_FILES_DIR": "/Build/Intermediates.noindex/Tailterm.build/Release.build/Tailterm.build",
            "TEMP_FILE_DIR": "/Build/Intermediates.noindex/Tailterm.build/Release.build/Tailterm.build",
        }
        self.prova = dict(self.release, CONFIGURATION="Prova", SWIFT_ACTIVE_COMPILATION_CONDITIONS="PROVA",
                          PRODUCT_BUNDLE_IDENTIFIER="tech.intrador.tailterm.prova",
                          SUPPORTED_PLATFORMS="iphonesimulator", TAILTERM_DISPLAY_NAME="Tailterm Prova")
        for key in ("TARGET_BUILD_DIR", "FRAMEWORK_SEARCH_PATHS", "SWIFT_RESPONSE_FILE_PATH_normal_arm64",
                    "TEMP_DIR", "TEMP_FILES_DIR", "TEMP_FILE_DIR"):
            self.prova[key] = self.release[key].replace("Release", "Prova")
        self.device = dict(self.release, PLATFORM_NAME="iphoneos")

    def compare(self, *, device=None, package_optimization="-O", prova_login="-D PROVA", **drift):
        for name, app in [("ReleaseSimulator", self.release), ("ReleaseDevice", self.device | (device or {})),
                          ("Prova", self.prova | drift)]:
            (self.work / f"{name}.json").write_text(json.dumps([{"target": APP, "buildSettings": app}]))
            path = self.work / f"{name}.log"
            machine_optimization = package_optimization if name == "Prova" else "-O"
            login = prova_login if name == "Prova" else ""
            path.write_text(f"""    builtin-SwiftDriver -- swiftc -module-name Tailterm -O -whole-module-optimization {login}
    builtin-SwiftDriver -- swiftc -module-name Machines {machine_optimization} -D SWIFT_PACKAGE -D RELEASE -Xcc -DCLANG_ONLY -wmo
    builtin-SwiftDriver -- swiftc -module-name TailtermUITests -Onone
""")
            modules = driver_settings(path)
            self.assertEqual(modules["Machines"]["conditions"], ["RELEASE", "SWIFT_PACKAGE"])
            (self.work / f"{name}.swift.json").write_text(json.dumps(modules))
        compare(self.work)

    def test_release_settings_with_simulator_identity_and_paths_pass(self):
        self.compare()

    def test_drift_fails_even_for_an_allowed_path(self):
        for key, value in {
            "SWIFT_OPTIMIZATION_LEVEL": "-Onone",
            "SWIFT_COMPILATION_MODE": "singlefile",
            "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "TAILTERMTEST",
            "TARGET_BUILD_DIR": "/Another/Prova-iphonesimulator",
            "FRAMEWORK_SEARCH_PATHS": self.prova["FRAMEWORK_SEARCH_PATHS"].replace("/PackageFrameworks", "/OtherFrameworks"),
            "OTHER_SWIFT_FLAGS": "-D SAMPLE",
            "PRODUCT_BUNDLE_IDENTIFIER": "tech.intrador.tailterm",
        }.items():
            with self.subTest(key=key), self.assertRaises(SystemExit):
                self.compare(**{key: value})

    def test_device_protection_probe_uses_both_source_guards(self):
        sources = protection_source()
        self.assertIn("enum DurableFile", sources["Machines"])
        self.assertIn("struct DeviceStorage", sources[APP])
        self.assertIn("requireCompleteProtection()\n            throw Failure.unchanged",
                      sources["Machines"].split("enum DurableFile", 1)[1])
        self.assertIn("requireCompleteProtection()\n            throw StorageFailure.load",
                      sources[APP].split("struct DeviceStorage", 1)[1])

    def test_unlisted_differences_print_one_line_per_setting_with_both_values(self):
        changed = self.prova["FRAMEWORK_SEARCH_PATHS"].replace("/Frameworks", "/OtherFrameworks")
        with self.assertRaises(SystemExit) as result:
            self.compare(FRAMEWORK_SEARCH_PATHS=changed, OTHER_SWIFT_FLAGS="-D SAMPLE")
        self.assertEqual(str(result.exception).splitlines()[1:], [
            "FRAMEWORK_SEARCH_PATHS: Release=" + json.dumps(self.release["FRAMEWORK_SEARCH_PATHS"])
            + " Prova=" + json.dumps(changed),
            'OTHER_SWIFT_FLAGS: Release=null Prova="-D SAMPLE"',
        ])

    def test_unoptimized_machines_package_is_rejected(self):
        with self.assertRaisesRegex(SystemExit, 'Machines: ReleaseDevice=.*"-O".*Prova=.*"-Onone"'):
            self.compare(package_optimization="-Onone")

    def test_device_only_release_overrides_are_rejected(self):
        for key, value in [
            ("SWIFT_OPTIMIZATION_LEVEL", "-Onone"),
            ("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "DEVICE_ONLY"),
        ]:
            with self.subTest(key=key), self.assertRaises(SystemExit):
                self.compare(device={key: value})

    def test_login_condition_only_in_prova(self):
        for conditions in ("", "DEBUG PROVA", "PROVA EXTRA"):
            with self.assertRaises(SystemExit):
                self.compare(SWIFT_ACTIVE_COMPILATION_CONDITIONS=conditions)
        with self.assertRaises(SystemExit):
            self.compare(prova_login="")
        with self.assertRaises(SystemExit):
            self.compare(prova_login="-D PROVA -D OTHER")
        self.device["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = "PROVA"
        with self.assertRaises(SystemExit):
            self.compare()

    def test_archive_rejects_bypassing_the_switch(self):
        import shutil
        if not shutil.which("swift"):
            self.skipTest("The script-only container has no Swift compiler")
        from archive_login import check
        source = (IOS / "App/MachineServices.swift").read_text()
        check(source, [])
        for old, new in [("let enabled = false", "let enabled = true"), ("if enabled && product", "if product")]:
            with self.assertRaisesRegex(SystemExit, "SSH login enabled in archived Release"):
                check(source.replace(old, new), [])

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
        hosts = self.work / "hosts"
        hosts.write_bytes(b"")
        with patch.object(network, "guard"), patch.object(network, "HOSTS", hosts), \
                patch.object(network, "admin") as admin, patch.object(network, "bound_socket", side_effect=PermissionError), \
                patch.object(network.subprocess, "Popen") as start:
            inventory = start.return_value
            inventory.poll.return_value = None
            with self.assertRaises(PermissionError):
                network.probe(self.work, "iPhone")
            start.assert_called_once_with(["xcrun", "simctl", "list", "-j"], stdout=network.subprocess.PIPE)
            inventory.communicate.assert_not_called()
            inventory.kill.assert_called_once_with()
            admin.assert_called_with("/sbin/ifconfig", "lo0", "-alias", network.ADDRESS)

    def test_direct_clang_overlaps_inventory_only(self):
        import prova_network as network
        from threading import Event
        from unittest.mock import MagicMock, patch
        events = []
        inventory = MagicMock(returncode=0)
        compiling = Event()
        developer = self.work

        def communicate(timeout):
            self.assertTrue(compiling.wait(5))
            events.append("inventory")
            return b"{}", None

        def run(command, **options):
            if command[1] == "-isysroot":
                self.assertEqual(command[0], developer / "Toolchains/XcodeDefault.xctoolchain/usr/bin/clang")
                self.assertEqual(command[2], developer / "Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk")
                self.assertEqual(options["timeout"], 150)
                events.append("clang")
                compiling.set()
            else:
                events.append(command[2])
                if command[2] == "spawn":
                    self.assertEqual(options["timeout"], 180)
                if command[2] == "create":
                    options["stdout"].write("simulator")
                if command[2] == "bootstatus":
                    self.assertEqual(options["timeout"], 240)
            return MagicMock(returncode=0)

        inventory.communicate.side_effect = communicate
        with patch.dict(network.os.environ, DEVELOPER_DIR=str(developer)), \
                patch.object(network, "guard"), patch.object(network, "network") as setup, \
                patch.object(network.subprocess, "Popen", return_value=inventory), \
                patch.object(network.subprocess, "check_output", return_value=b"device runtime"), \
                patch.object(network.subprocess, "run", side_effect=run):
            setup.return_value.__enter__.return_value.accept.return_value = (MagicMock(), None)
            network.probe(developer, "iPad")
        self.assertEqual(events, ["clang", "inventory", "reserve", "create", "bootstatus", "spawn"])

    def test_lookup_failure_explains_each_exit(self):
        import prova_network as network
        from unittest.mock import patch
        for code, reason in enumerate(("no addresses", "non-IPv4", "other than 100.64.0.1", "port 22"), 1):
            with patch.object(network.subprocess, "run") as run:
                run.return_value.returncode = code
                with self.assertRaisesRegex(SystemExit, f"lookup exit {code}: .*{reason}"):
                    network.lookup("simulator", "lookup")

    def test_inventory_allows_a_cold_simulator_service_in_ci(self):
        import runpy
        from unittest.mock import patch
        inventory = runpy.run_path(str(Path(__file__).with_name("simulator-owner.py")))["inventory"]
        for ci in ["true", "false"]:
            with patch.dict("os.environ", CI=ci), patch("subprocess.check_output", return_value=b'{"devices":{}}') as read:
                self.assertEqual(inventory(), [])
                self.assertEqual(read.call_args.kwargs["timeout"], 60)

    def test_network_restores_hosts_and_alias_on_failure(self):
        import prova_network as network
        from unittest.mock import patch, call
        hosts = self.work / "hosts"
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

    def test_protection_probe_marks_the_complete_class_checks(self):
        for module, source in protection_source().items():
            with self.subTest(module=module):
                self.assertIn("as? FileProtectionType == .complete else {\n            requireCompleteProtection()",
                              source)

    def test_complete_protection_functions_reject_all_three_bypasses(self):
        protect = Path("Packages/Machines/Sources/Machines/DurableFile.swift")
        probe = Path("App/Protection/DeviceStorage.swift")
        marker = "        let marker = url(file)"
        requirement = "        #if !targetEnvironment(simulator)"
        for changed, before, after in [
            (protect, "        #if os(iOS)\n        var file = url",
             '        if ProcessInfo.processInfo.environment["RELAXED"] != nil { return }\n'
             "        #if os(iOS)\n        var file = url"),
            (probe, marker, marker + '\n        if UserDefaults.standard.bool(forKey: "RELAXED") { return }'),
            (probe, requirement, requirement + "\n        #if !RELAXED"),
        ]:
            with self.subTest(after=after):
                for path in (protect, probe):
                    target = self.work / path
                    target.parent.mkdir(parents=True, exist_ok=True)
                    source = (IOS / path).read_text()
                    if path == changed:
                        self.assertIn(before, source)
                        source = source.replace(before, after, 1)
                        if after.endswith("#if !RELAXED"):
                            source = source.replace("        #endif\n        _ = try Data(contentsOf: marker)",
                                                    "        #endif\n        #endif\n        _ = try Data(contentsOf: marker)", 1)
                    target.write_text(source)
                with self.assertRaisesRegex(SystemExit, "Unexpected protection function"):
                    protection_source(self.work)

    def test_release_and_prova_require_keychain_and_reject_test_storage_and_runner(self):
        app = self.work / "Tailterm.app"
        app.mkdir()
        binary = app / "Tailterm"
        resource = app / "Resource"
        transport = "tailterm.local/transport.NewConnection TransportDialer"
        for variant in ([], ["release"]):
            command = [str(IOS / "Scripts/test-code.sh"), str(app), "absent", *variant]
            binary.write_text(transport)
            missing = subprocess.run(command, capture_output=True, text=True, timeout=5)
            self.assertIn("Device Keychain service missing", missing.stderr)
            self.assertNotEqual(missing.returncode, 0)
            binary.write_text(transport + " tech.intrador.tailterm.device")
            for marker in ("TrustMemory", "InMemoryTrustStorage", "SimulatorProbe", "DiskTrustFixture",
                           "TAILTERM_PROTECTION_TEST", "test.tailterm.", "TailtermUITests"):
                resource.write_text(marker)
                self.assertNotEqual(subprocess.run(command, capture_output=True, timeout=5).returncode, 0, marker)
            resource.unlink()
            self.assertEqual(subprocess.run(command, capture_output=True, timeout=5).returncode, 0)


if __name__ == "__main__":
    unittest.main()
