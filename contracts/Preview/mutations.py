"""Swift 6.2 Linux. Keep SwiftPM's test runner and dependencies, relink only Preview.

Build an instrumented copy in a temporary directory, selecting one fault per
process. Neither the worktree nor the green binary is overwritten.
"""
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import subprocess
import sys
import tempfile

package = Path(__file__).resolve().parents[2] / "ios/Packages/Preview"
sources = package / "Sources/Preview"
build = Path(sys.argv[1] if len(sys.argv) > 1 else package / ".build").resolve() / "debug"
original = build / "PreviewPackageTests.xctest"

# test, source, expression, faulty expression
changes = [
    ("positionsAndBlocks", "Document", "Swift.max(0, lo - 1)", "0"),
    ("androidVectors", "Markdown", "kind = .alert(alert)", "kind = .quote"),
    ("tableCells", "Markdown", "kind = .cell(.right)", "kind = .cell(.left)"),
    ("inertHTML", "Markdown", "if type == MD_TEXT_HTML", "if false"),
    ("exactCode", "Document", "breaks.last?.lowerBound ?? 0", "text.utf8.count"),
    ("emptyAndHostile", "Markdown", "remaining >= 0", "true"),
    ("fullMiB", "Markdown", "text.utf8.count <= 1 << 20", "text.utf8.count < 1 << 20"),
    ("cancellationAndDeadline", "Markdown", "ContinuousClock.now >= deadline", "false"),
    ("latestDraft", "Session", "phase == .preparing && document != nil", "false"),
    ("reviewDestinations", "Markdown", "result += entity(bytes, length, image: image)", "result += string(bytes, length)"),
    ("honestReview", "Destinations", "visible = Self.visible(exact)", "visible = exact"),
    ("inactiveLinks", "Destinations", "address.unicodeScalars.count <= 8192", "true"),
    ("localImagesOnly", "Destinations", "!path.utf8.starts(with: [47, 47])", "true"),
    ("demandAndOccurrences", "Markdown", "alt: text.isEmpty ? nil : text", "alt: nil"),
    ("fourAndCancellation", "Images", "running.count < 4", "running.count < 5"),
    ("byteLimitAndProgress", "Images", "count <= Self.limit - received", "count < Self.limit - received"),
    ("refusalAndRecovery", "Images", "entry.kind == .file", "true"),
    ("honestReview", "Session", "state.review == nil", "true"),
    ("honestReview", "Destinations", "components.host", "components.user"),
    ("reviewDestinations", "Session", "confirmed ? review.exact : nil", "nil"),
    ("inactiveLinks", "Destinations", "hasScheme(address)", "true"),
    ("demandAndOccurrences", "Markdown", "link: image.link", "link: .none"),
    ("demandAndOccurrences", "Session", "case .ready: state.phase = .ready", "for image in state.document!.images { request(image) }"),
    ("refusalAndRecovery", "Images", "if case .unavailable = image { return false }", ""),
    ("byteLimitAndProgress", "Images", "next <= $0", "true"),
    ("positionsAndBlocks", "Markdown", "item.task_mark != 32", "false"),
    ("localImagesOnly", "Markdown", r'image ? "\0" : "�"', '"�"'),
    ("localImagesOnly", "Destinations", "!decoded.contains(0)", "true"),
    ("emptyAndHostile", "Markdown", "if builder.blocks.isEmpty", "if false"),
    # Five defects from the regression review, one process per defect.
    ("referenceGap", "md4c", "ctx->current_block->source_begin = lines[n].beg;", ""),
    ("stalePublication", "Session", "self.generation == generation", "true"),
    ("editCancelsRemovedPath", "Session", "cancel(except: visible)", ""),
    ("clearJoinsCancelledRead", "Session", "for job in work { await job.value }", ""),
    ("otherPathsUseFreeSlots", "Images", "running[path] == nil", "true"),
    ("otherPathsUseFreeSlots", "Images", "queue.firstIndex(where:", "queue.prefix(1).firstIndex(where:"),
    ("lateDrop", "Images", "connection != startedOn", "false"),
    ("imageRetryPolicy", "Images", "case .failed: return .unavailable(.failed)", "case .failed: return .unavailable(.refused)"),
    ("imageRetryPolicy", "Session", "failure.retryOnEdit", "true"),
    ("imageRetryPolicy", "Session", "failure.retryOnEdit", "false"),
    ("webSitesOnly", "Destinations", 'scheme == "http" || scheme == "https"', 'scheme != "mailto"'),
    ("webSitesOnly", "Destinations", "Self.webHost(address)", 'Self.webHost(address) ?? (name: "x", ascii: nil)'),
    ("webSitesOnly", "Destinations", 'String(address.unicodeScalars.prefix { $0 != ":" })', 'String(address.prefix { $0 != ":" })'),
    ("webSitesOnly", "Destinations", "inet_pton(AF_INET6, literal, &bytes) == 1", "true"),
    ("readingAnchors", "Document", "block.kind != .row", "false"),
    ("readingAnchors", "Document", "text.utf16.count", "0"),
    ("readingAnchors", "Markdown", "frame.fenced ? 1 : 0", "0"),
    ("looseItems", "Document", "runs.isEmpty", "false"),
    ("requestWhilePreparing", "Images", "state.phase == .ready || state.phase == .preparing", "state.phase == .ready"),
    ("readySurvivesDisconnect", "Images", "if case .unavailable = image { return false }", "return false"),
    # Round three, from the regression review.
    ("webSitesOnly", "Destinations", '$0 == "_"', "false"),
    ("webSitesOnly", "Destinations", r'!authority.contains("\\")', "true"),
    ("webSitesOnly", "Destinations", '!server.contains(":") || components.port != nil', "true"),
    ("honestReview", "Destinations", "max(0, 4 - hex.count)", "0"),
    ("waitingImageReturns", "Images", "for path in queue where !retained.contains(path) { state.images[path] = nil }", ""),
    ("deletedPositions", "Document", "previous < range.upperBound", "false"),
    ("imageRetryPolicy", "Session", "failure.retryOnEdit", "(failure.retryOnEdit || failure == .noSpace)"),
    ("imageRetryPolicy", "Session", "forgetSources(except: visible)", ""),
    ("undecodableSameFile", "Images", "source.size == entry.size", "false"),
    ("undecodableSameFile", "Images", "source.size == entry.size", "true"),
    ("undecodableSameFile", "Images", "source.modifiedAt == entry.modifiedAt", "true"),
    ("undecodableSameFile", "Images", "forgetSources()", ""),
    ("undecodableReports", "Images", "state.images[path] == .ready(file)",
     "state.phase == .ready && [.ready(file)].contains(state.images[path] ?? .idle)"),
    ("undecodableReports", "Images", "state.images[path] == .ready(file)",
     "state.document?.revision === image.revision && [.ready(file)].contains(state.images[path] ?? .idle)"),
    ("undecodableReports", "Images", "state.phase == .hidden", "false"),
    ("codeLinePositions", "Markdown", "frame.breaks.isEmpty", "false"),
    ("codeLinePositions", "Document", 'self.lines = lines.isEmpty ? [""] : lines',
     r"self.lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)"),
    ("exactCode", "Document", 'lines.isEmpty ? [""] : lines', "lines.filter { !$0.isEmpty }"),
    ("cancelledCopyReturns", "Images", "if attempts[path] == id { sources[path] = entry }", "sources[path] = entry"),
    ("nulPositions", "md4c", "str++;\n        size--;", "off++;"),
    ("initialProgress", "Session", "if images[path] == .loading(received: 0, total: nil) { return .starting }", ""),
    ("retryAfterEdit", "Session", ".milliseconds(300)", ".milliseconds(301)"),
    ("retryAfterEdit", "Session", "guard !Task.isCancelled else { return }", ""),
    ("retryAfterEdit", "Images", "demanded.insert(path)", ""),
    ("closeForgetsSources", "Session", "sources.removeAll()", ""),
    ("retryWhilePreparing", "Images", "state.phase == .preparing || delayed.contains(path)", "delayed.contains(path)"),
    # Round five, from the regression review.
    ("reconnectCancelsRetry", "Images", "cancelDelay()", ""),
    ("removedPathIsNotRetried", "Session", "demanded.formIntersection(visible)", ""),
    ("removedPathIsNotRetried", "Session", "visible.contains(path)", "true"),
    ("recheckKeepsFailure", "Session", "rechecks[path] = failure", ""),
    ("recheckAfterSlowAnalysis", "Session", "rechecks[path] = failure", ""),
    ("editDelaysUnrequestedRetry", "Session", "state.images[path] = .unavailable(failure)", ""),
    ("recheckedByEdit", "Session", "rechecks[$0] != nil", "false"),
    ("recheckedByEdit", "Session", "visible.contains($0.key)", "true"),
    ("recheckedByEdit", "Images", "state.rechecks.removeAll()", ""),
    ("reconnectShowsRunningRecheck", "Images", "state.rechecks.removeAll()", ""),
    ("nulInLanguage", "Markdown", 'nul: "�"', r'nul: "\0"'),
    ("undecodableAfterRemoval", "Images", "state.document?.images.contains(where: { $0.path == path }) != true", "false"),
    ("undecodableAfterRemoval", "Images", "sources[path] = nil", ""),
    ("editDelaysUnrequestedRetry", "Images", "if case .ready = result { state.rechecks[path] = nil }", ""),
    ("readyIsNotCheckedAgain", "Session", "if case .ready = image { return true }", ""),
]

def run(binary, test=None, index=None):
    cmd = [binary, "--testing-library", "swift-testing"]
    if test:
        cmd.extend(["--filter", test])
    result = subprocess.run(cmd, text=True, capture_output=True, timeout=40,
                            env=dict(os.environ, PREVIEW_FAULT=str(index)))
    output = result.stdout + result.stderr
    if test:
        if result.returncode != 1 or f"Test {test}(" not in output or "failed after" not in output:
            raise SystemExit(f"{test}: did not fail as expected\n{output[-1200:]}")
        print(f"RED {index} {test}", flush=True)
    else:
        if result.returncode or not all(f"Test {name}(" in output for name, *_ in changes):
            raise SystemExit(f"green run failed\n{output[-1600:]}")
        print("GREEN", flush=True)

def instrument(directory):
    files = {path.stem: path.read_text() for path in sources.glob("*.swift")}
    upstream = package / "Sources/CMarkdown/upstream"
    files["md4c"] = (upstream / "md4c.c").read_text()
    for index, (name, file, old, bad) in enumerate(changes):
        assert files[file].count(old) == 1, (name, old)
        key = f'fault == "{index}"'
        if file == "md4c":
            expr = f'if (!getenv("PREVIEW_FAULT") || strcmp(getenv("PREVIEW_FAULT"), "{index}")) {old}'
            if bad:
                expr = expr.removesuffix(old) + f"{{ {old} }} else {{ {bad} }}"
        elif old.startswith("if attempts["):
            expr = f"if {key} {{ {bad} }} else {{ {old} }}"
        elif old == "queue.firstIndex(where:":
            expr = f"({key} ? queue.prefix(1) : queue).firstIndex(where:"
        elif not bad:
            expr = f"if !({key}) {{ {old} }}"
        elif old.startswith("if case "):
            expr = f"if {key} {{ {bad} }}; {old}"
        elif old.startswith("case .failed:"):
            expr = f"case .failed: return {key} ? .unavailable(.refused) : .unavailable(.failed)"
        elif old.startswith("case .ready:"):
            expr = f"{old}; if {key} {{ {bad} }}"
        elif old.startswith("if "):
            expr = f"if !({key}) && ({old[3:]})"
        elif " += " in old:
            expr = f"if {key} {{ {bad} }} else {{ {old} }}"
        elif " = " in old:
            lhs, rhs = old.split(" = ")
            expr = f"{lhs} = {key} ? {bad.split(' = ')[1]} : {rhs}"
        elif ": " in old and old.split(": ")[0] in ("alt", "link", "nul", "omittingEmptySubsequences"):
            label, value = old.split(": ", 1)
            expr = f"{label}: {key} ? {bad.split(': ', 1)[1]} : ({value})"
        else:
            expr = f"({key} ? ({bad}) : ({old}))"
        files[file] = files[file].replace(old, expr)
    files["Fault"] = 'import Foundation\nlet fault = ProcessInfo.processInfo.environment["PREVIEW_FAULT"] ?? ""\n'
    # Compile a temporary translation unit against the unchanged pinned headers.
    c_source = directory / "md4c.c"
    c_source.write_text(files.pop("md4c"))
    c_object = directory / "md4c.o"
    subprocess.run(["clang", "-DTAILTERM_PREVIEW", "-I", upstream, "-c", c_source, "-o", c_object], check=True)
    for name, contents in files.items():
        (directory / (name + ".swift")).write_text(contents)

    objects = (build / "PreviewPackageTests.product/Objects.LinkFileList").read_text().splitlines()
    objects = [obj for obj in objects if "/Preview.build/" not in obj and not obj.endswith("/md4c.c.o")]
    objects.append(c_object)
    binary = directory / "faults"
    subprocess.run(["swiftc", "-j", "2", "-swift-version", "6", "-parse-as-library", "-module-name", "Preview", "-package-name", "preview",
                    "-I", build / "Modules", "-Xcc", "-fmodule-map-file=" + str(build / "CMarkdown.build/module.modulemap"),
                    *directory.glob("*.swift"), *objects, "-o", binary], check=True)
    return binary

with tempfile.TemporaryDirectory() as work:
    run(original)
    mutant = instrument(Path(work))
    # Two at a time: the faults are independent processes.
    with ThreadPoolExecutor(2) as pool:
        for _ in pool.map(lambda index: run(mutant, changes[index][0], index), range(len(changes))): pass
    run(original)
