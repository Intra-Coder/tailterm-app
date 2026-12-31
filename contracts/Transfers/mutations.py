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
    ("pngPreflightChecksDeclaredDimensionsBeforePixels", "TransferImageLimits",
     "_ = try Dimensions(width: width, height: height)", "_ = (width, height)"),
    ("duplicatePDFShareIsRejectedBeforeAndDuringDelivery", "Delivery",
     "copying == nil, state.sharing != .delivering,", "state.sharing != .delivering,"),
    ("duplicatePDFShareIsRejectedBeforeAndDuringDelivery", "Delivery",
     "copying == nil, state.sharing != .delivering,", "copying == nil,"),

    ("thumbnailRoundsTheShorterSideUpBeforeCheckingBudget", "TransferImageLimits",
     "(side * shortest + longest - 1) / longest", "side * shortest / longest"),
    ("onePixelStripsKeepTheirWidthOrHeight", "TransferImageLimits",
     "min(Double(longest), Double(maximumThumbnailSide), fit * maximumZoom * Double(longest))",
     "min(Double(longest), fit * maximumZoom * Double(longest))"),
    ("limitsSourceSideIndependently", "TransferImageLimits",
     "width <= maximumSourceSide, height <= maximumSourceSide,", "width <= maximumSourceSide + 1, height <= maximumSourceSide,"),
    ("limitsSourcePixelsIndependently", "TransferImageLimits",
     "width * height <= maximumFramePixels", "width * height <= maximumFramePixels + 8000"),
    ("limitsEncodedBytesIndependently", "TransferImageLimits",
     "bytes <= maximumFileBytes", "bytes <= maximumFileBytes + 1"),
    ("rejectsZeroWidthOrHeightIndependently", "TransferImageLimits",
     "width > 0, height > 0", "width >= 0, height >= 0"),
    ("exifTranspositionFitsTheOrientedRaster", "TransferImageLimits",
     "let sideways = (5...8).contains(exif)", "let sideways = false"),
    ("gifAtFrameLimitAnimatesAndOneMoreKeepsFirst", "TransferGIF",
     "count > TransferImageLimits.maximumGIFFrames", "count >= TransferImageLimits.maximumGIFFrames"),
    ("gifScreenRecordingHasNoAggregatePixelLimit", "TransferGIF", "count += 1",
     "count += 1; if count * canvas.width * canvas.height > 128_000_000 { throw .exceedsLimits }"),
    ("gifKeepsCompleteFramesWithAnOptionalTrailer", "TransferGIF",
     "self.data = data.prefix(trailer)", "self.data = trailer > 0 ? data : data.prefix(trailer)"),
    ("gifKeepsCompleteFramesWithAnOptionalTrailer", "TransferGIF",
     "completed.append(0x3B)", "completed.append(0x00)"),
    ("gifChecksEachFrameSeparatelyFromItsCanvas", "TransferGIF",
     "if let badFrame { throw badFrame }", "_ = badFrame"),
    ("onlyNewestDistinctReplacementInstallsAfterTheOldLinkEnds", "SFTPTransferLink",
     "newest == key, ", ""),
    ("replacementNeedsAnActiveCallerAfterTheOldLinkEnds", "SFTPTransferLink",
     "!blocked,\n              pending[key]?.callers.contains(where: \\.active) == true", "!blocked"),

    ("specialImages", "SFTPTransfers", "case .other: return nil", "case .other: throw .notFile"),
    ("specialImages", "SFTPTransfers", "case .other: return nil", "case .other: kind = .folder"),
    ("specialImages", "SFTPTransfers", "case .file:", "case .file, .other:", "case .other: return nil", ""),
    ("invalidatedStat", "SFTPTransfers", "_ = checked.withLock { $0.removeValue(forKey: path) }", ""),
    ("waitingForPreviousDownload", "Transfers", "case .waitingForPrevious, .downloading", "case .downloading"),
    ("retryAfterSFTPDrop", "Transfers", "if case .failed = state.phase {",
     "if false {"),
    ("folderImages", "SFTPTransfers", "case .folder: kind = .folder", "case .folder: throw .notFile"),
    ("folderImages", "SFTPTransfers", "case .folder: kind = .folder",
     "case .folder: kind = .folder; checked.withLock { $0[path] = (RemotePath(bytes: resolved), self.source) }"),
    ("channelErrors", "SFTPTransfers", "case .access(.sftpUnavailable): .ended(.dropped)", ""),
    ("channelErrors", "SFTPTransfers", "case .declined, .cancelled", "case .cancelled",
     "case .trust, .unanswered", "case .trust, .declined, .unanswered"),
    ("emptyIntermediatePiece", "SFTPSource", "finished ? .success(.end) : .failure(.failed)", ".success(.end)"),
    ("cancelledCopyWarning", "Previews", "if await cache.remove(url) { report.failed = true }",
     "_ = await cache.remove(url); _ = report"),
    ("pinnedStat", "SFTPTransfers", "reset: { checked.withLock { $0.removeAll() } }", "reset: {}"),
    ("pinnedStat", "SFTPTransfers", "binding: { path in checked.withLock { $0.removeValue(forKey: path) } }",
     "binding: { path in checked.withLock { $0[path] } }"),
    ("waitingForPreviousDownload", "Transfers", "publish(.waitingForPrevious)", "publish(.downloading)"),
    ("waitingForPreviousDownload", "Transfers", "publish(reconnectFirst ? .reconnecting : .downloading)",
     "publish(reconnectFirst ? .reconnecting : .waitingForPrevious)"),
    ("renamedPreview", "Previews", "previews.individual[token] = removal", ""),
    ("sftpVisit", "Interface", "extension TransferState: PrivateTransfer {}", ""),
    ("sftpVisit", "Interface", "extension Opening: PrivateTransfer {}", ""),
    ("pinnedStat", "PreviewTransfers", "Mirror(self, children: [:])", 'Mirror(self, children: ["visit": visit])'),
    ("renamedPreview", "Previews", "guard batch === previews.batch else { return .failure(batch.reason) }", ""),
    ("renamedPreview", "Previews", "if Task.isCancelled {", "if false {"),
    ("renamedPreview", "Previews", "if await cache.remove(url) { report.failed = true }", "_ = cache; _ = report"),
    ("confirmedPieces", "SFTPSource", "finished = piece.last", "finished = true"),
    ("confirmedPieces", "SFTPSource", "finished = piece.last", "finished = false"),
    ("confirmedPieces", "SFTPSource", "handle.close()", "_ = handle"),
    ("confirmedPieces", "SFTPSource", "DispatchQueue(label: \"tailterm.download.close\").async {", "do {"),
    ("confirmedPieces", "Interface", "Mirror(self, children: [:])", 'Mirror(self, children: ["block": 1])'),
    ("interruptSFTP", "SFTPSource", "guard !closed, let handle", "guard let handle"),
    ("interruptSFTP", "SFTPSource", "guard !closed, !Task.isCancelled", "guard !Task.isCancelled",
     "guard !closed else { complete(.failure(.ended(.cancelled))); return }", ""),
    ("interruptSFTP", "SFTPSource", "await withCheckedContinuation { waiters.append($0) }", "return"),
    ("interruptSFTP", "SFTPSource", "if case .failure(.ended(.identityMismatch)) = reply { throw .ended(.identityMismatch) }", ""),
    ("interruptSFTP", "SFTPSource", "if case .failure = reply { beginRelease() }", "if case .failure = reply {}"),
    ("timedOutSFTPOpenDoesNotHoldTheNextDownload", "SFTPSource", "if !Task.isCancelled { await self?.expire() }", "_ = self"),
    ("sftpDeadlineReleasesAStuckClose", "SFTPSource", "guard expired || (!working && !releasing)", "guard !working && !releasing"),
    ("replacementNotifiesBeforePublishingAndKeepsReadyImage", "SFTPTransferLink", "await ending?.value", "_ = ending"),
    ("concurrentReplacementOfSameChannelsSharesOwnership", "SFTPTransferLink",
     "if let shared = pending[key]?.result", "if false, let shared = pending[key]?.result"),
    ("alreadyRejectedChannelsCannotBeInstalledBeforeTheCallerCloses", "SFTPTransferLink",
     "guard rejected[key]?.channels == nil else { return false }", ""),
    ("waitsAndBack", "Transfers", "return await results.next()",
     "let result = await results.next(); await work.value; return result"),
    ("noPrivateOutput", "SFTPTransfers", "return try await channels.openDownload", "print(String(decoding: path.bytes, as: UTF8.self)); return try await channels.openDownload"),
    ("noPrivateOutput", "SFTPSource", "finished = piece.last", "print(String(decoding: piece.bytes, as: UTF8.self)); finished = piece.last"),
    ("pinnedStat", "SFTPTransfers", "let physical = RemotePath(bytes: resolved)", "let physical = path"),
    ("pinnedStat", "SFTPTransfers", "current() === channels ? channels : nil", "current()"),
    ("pinnedStat", "SFTPTransfers", "Double($0)", "Double($0 + 1)"),
    ("pinnedStat", "SFTPTransfers", "info.size.flatMap(UInt64.init(exactly:))", "nil"),
    ("pinnedStat", "Previews", "pinned ?? source", "source"),
    ("sftpVisit", "SFTPSource", "Mirror(self, children: [:])", 'Mirror(self, children: ["reader": 1])'),
    ("sftpVisit", "SFTPTransfers", "case .failed(let reason): end(reason)", "case .failed: .dropped"),
    ("sftpVisit", "SFTPTransfers", "channels.openDownload(path.bytes)", "channels.openDownload([])"),
    ("channelErrors", "SFTPTransfers", "case .missing: .missing", "case .missing: .failed"),
    ("channelErrors", "SFTPTransfers", "case .permission: .permission", "case .permission: .failed"),
    ("channelErrors", "SFTPTransfers", ".tooManyLinks, .failed: .failed", ".tooManyLinks, .failed: .missing"),
    ("channelErrors", "SFTPTransfers", ".access(.wrongPurpose): .failed", ".access(.wrongPurpose): .permission"),
    ("channelErrors", "SFTPTransfers", ".unreachable: .unreachable", ".unreachable: .dropped"),
    ("channelErrors", "SFTPTransfers", ".trust(.mismatch): .identityMismatch", ".trust(.mismatch): .dropped"),
    ("channelErrors", "SFTPTransfers", ".machineRemoved: .cancelled", ".machineRemoved: .dropped"),
    ("channelErrors", "SFTPTransfers", ".approvalDenied: .approvalDenied", ".approvalDenied: .refused"),
    ("channelErrors", "SFTPTransfers", ".approvalExpired: .approvalExpired", ".approvalExpired: .refused"),
    ("channelErrors", "SFTPTransfers", ".sftpUnavailable: .sftpUnavailable", ".sftpUnavailable: .refused"),
    ("channelErrors", "SFTPTransfers", ".wrongPurpose: .refused", ".wrongPurpose: .dropped"),
    ("channelErrors", "SFTPTransfers", ".dropped: .dropped", ".dropped: .refused"),
    ("cleanupAcrossDrop", "Previews", "if previews.report.requested", "if true"),
    ("cleanupAcrossDrop", "Previews", "if result.cleanupFailed", "if false"),
    ("imageFailures", "TransferCache", "full || code == .ENOSPC", "code == .ENOSPC"),
    ("warningAfterDownloadPreparesCache", "TransferCache",
     "defer { if previous != state.warning { notify(state.warning) } }\n            try prepare",
     "_ = previous\n            try prepare"),
    ("closeBeforeFirstPDFRead", "Delivery", '"tailterm.transfers.pdf"', '"other.queue"'),
    ("blockAdmission", "Download", "guard await accept(UInt64(data.count))", "guard true"),
    ("blockAdmission", "Download", "guard await accept(UInt64(data.count))", "guard await accept(next)"),
    ("blockAdmission", "Download", "guard await accept", "try await output.append(data); guard await accept",
     "try await output.append(data)\n                count", "count"),
    ("blockAdmission", "Previews", "min(limit, 64 * 1024 * 1024)", "64 * 1024 * 1024"),
    ("blockAdmission", "Previews", "accept: accept,\n                                          lostIdentity",
     "accept: { _ in true },\n                                          lostIdentity"),
    ("blockAdmission", "TransferCache", "try cache.privacy.protect(url)", ""),
    ("blockAdmission", "TransferCache", "try cache.privacy.excludeFromBackup(url)", ""),
    ("blockAdmission", "PreviewTransfers", "throw .tooLarge", "throw .failed"),
    ("imageFailures", "PreviewTransfers", "throw .noSpace", "throw .failed"),
    ("imageFailures", "PreviewTransfers", "throw .missing", "throw .failed"),
    ("imageFailures", "PreviewTransfers", "throw .refused", "throw .failed"),
    ("imageFailures", "PreviewTransfers", "throw .dropped", "throw .failed"),
    ("imageFailures", "PreviewTransfers", "throw .failed", "throw .missing"),
    ("imageFailures", "PreviewTransfers", "await visit.send(.ended(.identityMismatch))", ""),
    ("imageFailures", "Previews", "if case .failure(.identityMismatch) = result.result", "if false"),
    ("freshCopies", "PreviewTransfers", "return try await metadata(path)",
     "return try await metadata(path).map { Entry(name: $0.name, kind: .file) }"),
    ("freshCopies", "Previews", "let token = UUID()", "if let url = previews.copies.first { return url }; let token = UUID()"),
    ("freshCopies", "Previews", "return report.failed", "return false"),
    ("freshCopies", "Previews", "previews.retired.append(contentsOf: previews.copies)", ""),
    ("freshCopies", "PreviewTransfers", "return await visit.clearPreviews()", "await visit.send(.close); return false"),
    ("interruptOne", "Previews", "previews.waiting.remove(at: index).resume(returning: false)", "_ = index"),
    ("interruptOne", "Previews", "if let closing = result.closing {", "if false, let closing = result.closing {"),
    ("markdownVisit", "Previews", "previews.individual[token]?.cancel()", ""),
    ("markdownVisit", "Previews", " + previews.individual.values", ""),
    ("markdownVisit", "Previews", "previews.batch.reason = reason",
     "previews.retired.append(contentsOf: previews.copies); previews.batch.reason = reason"),
    ("noPrivateOutput", "PreviewTransfers", "do { return try await visit.preview", "print(String(decoding: path.bytes, as: UTF8.self)); do { return try await visit.preview"),

    ("aSlowDiskLeavesOtherTransfersAndCancelRunning", "TransferCache",
     "nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }", ""),
    ("closeBeforeFirstPDFRead", "Delivery", "isolated deinit { close() }", ""),
    ("backDuringPDFRead", "Delivery", "return await cache.download(target, source: { _ in file })",
     "let result = await cache.download(target, source: { _ in file }); await file.close(); return result"),
    ("warningDuringCleanup", "TransferCache", "warning.load(ordering: .relaxed)", "cleanup.withLock { $0.warning }"),
    ("removalOutsideTask", "TransferCache", "await blocking { self.removeName(file.lastPathComponent) }",
     "self.removeName(file.lastPathComponent)"),
    ("independentPDFReaders", "Delivery",
     "nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }", ""),
    ("maintenanceOutsideTask", "TransferCache", "await blocking { self.start() }", "self.start()"),
    ("maintenanceOutsideTask", "TransferCache", "await blocking { self.retryCleanup() }",
     "let retry: () -> Void = self.retryCleanup; retry()"),
    ("sweepDuringCreation", "TransferCache", "            state.live.insert(Array(name.utf8CString))\n", "",
     "checkpoint(.created)", "checkpoint(.created)\n        _ = cleanup.withLock { $0.live.insert(Array(name.utf8CString)) }"),
    # TR1, TR2 and TR3
    ("progressAndConfirmedEnd", "Transfers", "bytes > total", "bytes > total + 1"),
    ("unknownAndShrinking", "Transfers", "bytes > total", "bytes >= total"),
    ("latestOnly", "Transfers", ".bufferingNewest(1)", ".unbounded"),
    ("latestOnly", "Transfers", "state.received = bytes", "state.attempt += 1; state.received = bytes"),
    ("unknownAndShrinking", "Transfers", "state.received == 0 ? nil : state.received", "state.received"),
    ("cannotShareWhileLeaving", "Previews", "if let closing = result.closing {",
     "await result.closing?.wait()\n                if let closing = result.closing {"),
    # TR4 through TR8
    ("aSlowDiskLeavesOtherTransfersAndCancelRunning", "Transfers", "publish(.cancelling)", "publish(.idle)"),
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
    ("openSurvivesDrop", "Transfers", "if viewing != nil || reconnecting {", "if reconnecting {"),
    ("selectiveDelivery", "Delivery", "deliveries[url] = opening", "await cache.remove(url)"),
    ("retrySharingLink", "Delivery", "shareState(.failed)\n            throw .preparationFailed\n        }\n        deliveries",
     "shareState(.idle)\n            throw .preparationFailed\n        }\n        deliveries"),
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
    ("cancelBatch", "TransferCache", "return cache.removeName(partial)", "return false"),
]


def run(binary, *filters):
    return subprocess.run([binary, "--testing-library", "swift-testing", *filters],
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=30)


def check(case):
    test, module, before, after, *extra = case
    target = module if module == "PreviewTransfers" else "Transfers"
    if module.startswith("SFTP"):
        target = "SFTPTransfers"
    source = sources.parent / target / (module + ".swift")
    text = source.read_text()
    assert text.count(before) == 1, test
    text = text.replace(before, after)
    if extra:
        old, new = extra
        assert text.count(old) == 1, test
        text = text.replace(old, new)
    with tempfile.TemporaryDirectory() as temp:
        path = Path(temp)
        mutant = path / source.name
        mutant.write_text(text)
        obj = path / "mutant.o"
        binary = path / "mutant.xctest"
        others = [p for p in source.parent.glob("*.swift") if p != source]
        subprocess.run(["swiftc", "-frontend", "-c", "-primary-file", mutant, *others,
                        "-parse-as-library", "-enable-testing", "-module-name", target,
                        "-package-name", "transfers", "-I", build / "CMarkdown.build",
                        "-swift-version", "6", "-I", build / "Modules",
                        "-I", sources.parents[2] / "Machines/Sources/COpenSSL", "-module-cache-path",
                        build / "ModuleCache", "-o", obj], check=True)
        changed = str(build / (target + ".build") / (source.name + ".o"))
        assert objects.count(changed) == 1
        subprocess.run(["swiftc", "-lcrypto", "-o", binary, *[obj if p == changed else p for p in objects]], check=True)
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
