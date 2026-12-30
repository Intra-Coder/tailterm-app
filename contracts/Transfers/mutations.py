"""Swift 6.2/Linux. Pass the scratch path of a green swift test build.
Each mutation recompiles only its own source. Tests and dependencies are unchanged.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sources = Path(__file__).resolve().parents[2] / "ios/Packages/Transfers/Sources/Transfers"
build = (Path(sys.argv[1]) / "debug").resolve()
objects = (build / "TransfersPackageTests.product/Objects.LinkFileList").read_text().splitlines()
original = build / "TransfersPackageTests.xctest"

# test, source, correct text, defect
cases = [
    # TR1, TR2 and TR3
    ("progressAndConfirmedEnd", "Transfers", "bytes > total", "bytes > total + 1"),
    ("unknownAndShrinking", "Transfers", "bytes > total", "bytes >= total"),
    ("latestOnly", "Transfers", ".bufferingNewest(1)", ".unbounded"),
    ("latestOnly", "Transfers", "state.received = bytes", "state.attempt += 1; state.received = bytes"),
    ("unknownAndShrinking", "Transfers", "state.received == 0 ? nil : state.received", "state.received"),
    ("cannotShareWhileLeaving", "Previews", "if let closing = result.closing {",
     "await result.closing?.wait()\n                if let closing = result.closing {"),
    # TR4 through TR8
    ("waitsAndBack", "Transfers", "publish(.cancelling)", "publish(.idle)"),
    ("stuckCloseAndSameTap", "Transfers", "await closing?.waitUnlessCancelled()", "await closing?.wait()"),
    ("waitsAndBack", "Transfers", "self?.waiting(wait, id: id)", "self?.waiting(.approval, id: id)"),
    ("openSurvivesDrop", "Interface", "case .idle, .closed, .identityMismatch: false",
     "case .idle, .closed, .identityMismatch, .viewing: false"),
    ("sameTap", "Transfers", "if current?.destination == file.destination", "if false"),
    # TR9 through TR12
    ("visitReasonAndRetry", "Interface", "reason != .visit(.sftpUnavailable)", "true"),
    ("visitReasonAndRetry", "Transfers", "publish(.failed(.visit(end)))", "publish(.failed(.dropped))"),
    ("unavailableAndStaleViewer", "Transfers", "end = .failed(.cannotOpen)", "end = .idle"),
    ("visitReasonAndRetry", "Interface", "Falta espaço neste aparelho.", "Sem espaço."),
    # TR13 through TR17
    ("viewers", "Transfers", "publish(.viewing(viewing.viewer))", "publish(.ready)"),
    ("openSurvivesDrop", "Transfers", "if viewing != nil {", "if false {"),
    ("selectiveDelivery", "Delivery", "deliveries[url] = opening", "cache.remove(url)"),
    ("retrySharingLink", "Delivery", "shareState(.failed)\n            throw .download\n        }\n        deliveries",
     "shareState(.idle)\n            throw .download\n        }\n        deliveries"),
    ("retrySharingLink", "Delivery", ' + ".pdf"', ' + ""'),
    # TR18 and TR19
    ("appCleanup", "TransferCache", "state.pending.insert(Array(name.utf8CString))", "state.pending.removeAll()"),
    ("rejectOtherActions", "Transfers", "guard file.viewer != nil else { return }", "// allow other actions"),
    ("unavailableAndStaleViewer", "Delivery", "guard opening == viewing", "guard viewing != nil"),
    ("cannotShareWhileLeaving", "Transfers", "viewing = nil", "// viewer remains authorized"),
    ("noPrivateOutput", "Transfers", "let download = await cache.download", "print(state.name)\n        let download = await cache.download"),
    ("replaceAndCancel", "Transfers", "next = file", "if current == nil { next = file }"),
    ("lastBlock", "Transfers", "end = .closed", "end = .idle"),
    ("errorsAndRetry", "Interface", "case .permission: self = .permission", "case .permission: self = .download"),
    ("mismatchEndsVisit", "Transfers", "await identityChanged()", "return"),
    ("privatePublication", "TransferCache", "O_NOFOLLOW, 0o600", "O_NOFOLLOW, 0o644"),
    ("failClosed", "TransferCache", "try cache.privacy.excludeFromBackup(url)", "try? cache.privacy.excludeFromBackup(url)"),
    ("cleanOnlyOwnedDirectory", "TransferCache", "O_DIRECTORY | O_NOFOLLOW", "O_DIRECTORY"),
    ("killedProcess", "TransferCache", "if !Self.erase(handle, name, depth: 0)", "if false"),
    ("selectiveDelivery", "Delivery", "suggestedName: Self.suggestedName(state.name)", "suggestedName: state.name"),
    ("previewLimit", "Previews", "64 * 1024 * 1024", "64 * 1024 * 1024 + 1"),
    ("previewPool", "Previews", "active >= 4", "active >= 5"),
    ("cancelBatch", "TransferCache", "cache.removeName(partial)", "return"),
]


def run(binary, *filters):
    return subprocess.run([binary, "--testing-library", "swift-testing", *filters],
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30)


def check(case):
    test, module, before, after = case
    source = sources / (module + ".swift")
    text = source.read_text()
    assert text.count(before) == 1, test
    with tempfile.TemporaryDirectory() as temp:
        path = Path(temp)
        mutant = path / source.name
        mutant.write_text(text.replace(before, after))
        obj = path / "mutant.o"
        binary = path / "mutant.xctest"
        others = [p for p in sources.glob("*.swift") if p != source]
        subprocess.run(["swiftc", "-frontend", "-c", "-primary-file", mutant, *others,
                        "-parse-as-library", "-enable-testing", "-module-name", "Transfers",
                        "-swift-version", "6", "-I", build / "Modules", "-module-cache-path",
                        build / "ModuleCache", "-o", obj], check=True)
        changed = str(build / "Transfers.build" / (source.name + ".o"))
        assert objects.count(changed) == 1
        subprocess.run(["swiftc", "-o", binary, *[obj if p == changed else p for p in objects]], check=True)
        result = run(binary, "--filter", test)
        if result.returncode != 1 or f"Test {test}() failed" not in result.stdout:
            raise RuntimeError(f"{test} did not detect defect\n{result.stdout[-1200:]}")
        print(f"detected {test} ({before} -> {after})", flush=True)


def green():
    result = run(original)
    assert result.returncode == 0, result.stdout[-1500:]
    passed = set(re.findall(r"Test (\w+)\(\) passed", result.stdout))
    assert passed == {case[0] for case in cases}, passed
    print(f"green {len(passed)}", flush=True)


if __name__ == "__main__":
    green()
    with ThreadPoolExecutor(max_workers=2) as pool:
        list(pool.map(check, [c for c in cases if not sys.argv[2:] or c[0] in sys.argv[2:]]))
    green()
