"""Run isolated negative controls in two disposable copies."""
import os
import shutil
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from tempfile import TemporaryDirectory

packages = Path(__file__).resolve().parents[2] / "ios" / "Packages"
# Each replacement changes one rule. A compile error never counts as detection.
cases = [
    ("partial", "DraftDisk", "try checkpoint(.partial)", "if !new { try data.prefix(split).write(to: file(id)) }; try checkpoint(.partial)", "interruptedReplacement"),
    ("opening", "DraftStore", "openings[identity]?.generation == generation", "openings[identity] != nil", "staleWritersAndDiscard"),
    ("revision", "DraftStore", "edit.revision <= prior.revision", "edit.revision == prior.revision", "staleWritersAndDiscard"),
    ("sameRevision", "DraftStore", "edit.revision <= prior.revision", "edit.revision < prior.revision", "staleWritersAndDiscard"),
    ("discardRevision", "DraftStore", "payload.revision == revision", "(payload.edit?.revision ?? 0) >= revision", "staleWritersAndDiscard"),
    ("epoch", "Record", "encoded(epoch)", "Data()", "roundTripAndIsolation"),
    ("path", "Record", 'Data("file".utf8), owner, path', 'Data("file".utf8), owner, Data(path.dropLast())', "roundTripAndIsolation"),
    ("machine", "Record", "Data(machine.utf8)", "Data()", "roundTripAndIsolation"),
    ("installation", "Record", 'Data("draft-v1".utf8), encoded(installation)', 'Data("draft-v1".utf8), Data()', "bindingAndTamper"),
    ("nonce", "Platform", "UInt8.random(in: .min ... .max, using: &random)", "UInt8.random(in: 0...0, using: &random)", "encryptedFramesHaveFreshNonces"),
    ("recordID", "Record", "info.id == id, info.version", "info.version", "bindingAndTamper"),
    ("signature", "Record", "try Platform.verified(envelope.signature, data: signed(envelope.header), key: index)\n            else", "index.count == 32\n            else", "bindingAndTamper"),
    ("tag", "Platform", "guard result == 1", "guard result >= 0", "attributedDamageAndMixedInventory"),
    ("keys", "Record", "material(index).isDisjoint(with: material(content))", "true", "refusesSharedKeys"),
    ("cleartext", "Record", "prefix + frame(location) + body", 'prefix + frame(location) + body + Data((payload.edit?.text ?? "").utf8)', "encryptedFramesHaveFreshNonces"),
    ("diagnostics", "Models", 'var description: String { "<private>" }', 'var description: String { (self as? Edit)?.text ?? "<private>" }', "privateDiagnosticsAndInventoryErrors"),
    ("generation", "Record", "keys.index[info.index] ?? .unavailableNow", "keys.index[keys.activeIndex] ?? .unavailableNow", "uncertainAcrossRotation"),
    ("alias", "Record", "aliases && header.destination == file", "false", "uncertainAcrossRotation"),
    ("unknown", "Inventory", "result.unattributed.append(failure)", "result.unreadable.append(failure)", "unknownDoesNotBlockOrOverwrite"),
    ("recovery", "DraftStore", "entry?.id == openings[identity]?.record", "true", "recoveredIndexRequiresReopen"),
    ("duplicates", "Inventory", "copies.count <= 1", "true", "unknownDoesNotBlockOrOverwrite"),
    ("inventory", "DraftStore", "try codec.inventory(disk.snapshot())", "try codec.inventory((try? disk.snapshot()) ?? [:])", "privateDiagnosticsAndInventoryErrors"),
    ("temporary", "DraftStore", "inventory.filter { $0.reason == .lost || $0.reason == .damaged }", "inventory", "temporaryLossAndExactConsent"),
    ("consent", "DraftStore", "guard await ask(shown)", "guard true", "temporaryLossAndExactConsent"),
    ("exact", "DraftStore", "guard try unreadableCopies() == approved.inventory", "guard try unreadableCopies().count == approved.inventory.count", "temporaryLossAndExactConsent"),
    ("mixedLoss", "DraftStore", "for item in approved.shown", "for item in approved.inventory", "mixedLossPreservesTemporaryCopies"),
    ("asking", "DraftStore", "!Task.isCancelled, try unreadableCopies() == inventory", "!Task.isCancelled", "changedWhileAsking"),
    ("spentGrant", "DraftStore", "consent = nil", "/* reused grant */", "failedDiscardConsumesConsentWithoutLeaking"),
    ("removal", "Uncertain", "try codec.belongs($0, to: scope)", "$0.version == 1", "selectiveRemoval"),
    ("unknownRemoval", "Uncertain", "to: scope) } ?? false", "to: scope) } ?? true", "selectiveRemoval"),
    ("reservation", "DraftStore", "Payload(edit: edit, pending: attempt)", "Payload(edit: edit, pending: nil)", "localConclusionAndLateMark"),
    ("mark", "DraftStore", "next.pending?.publishing = true", "next.pending?.publishing = false", "uncertainAcrossRotation"),
    ("admission", "DraftStore", "try snapshot.allow(identity, destination: destination, by: visitor)", "/* bypass admission */", "uncertainAcrossRotation"),
    ("recheck", "DraftStore", "try snapshot.allow(identity, destination: ref.destination, by: visitor, excluding: old.id)", "/* bypass recheck */", "publicationRechecksDestination"),
    ("notSent", "Inventory", "guard !ref.publishing else", "guard true else", "uncertainAcrossRotation"),
    ("evidence", "DraftStore", "evidence.attempt == ref, ref.publishing", "ref.publishing", "proofAndNewerEdit"),
    ("preparation", "DraftStore", "evidence.attempt == ref, ref.publishing", "evidence.attempt == ref", "localConclusionAndLateMark"),
    ("proofHash", "DraftStore", "version.sha256 != ref.sentHash", "false", "proofAndNewerEdit"),
    ("attempt", "Inventory", "value.pending == ref.attempt", "value.pending != nil", "proofAndNewerEdit"),
    ("pendingDiscard", "DraftStore", "payload.pending == nil", "true", "proofAndNewerEdit"),
    ("autosave", "DraftStore", "var pending = old?.payload?.pending", "var pending: Attempt?", "proofAndNewerEdit"),
    ("later", "DraftStore", "edit.revision == ref.revision", "edit.revision >= ref.revision", "proofAndNewerEdit"),
    ("base", "DraftStore", "            edit.base = version\n        }", "            edit.base = ref.base\n        }", "proofAndNewerEdit"),
]


choice_cases = [
    ("D1-deadlock", "DraftStore", "guard !copies.isEmpty, seen.count", "if copies.count > 1 { throw .reconciliationRequired }; guard !copies.isEmpty, seen.count", "chooseAndResume"),
    ("D1-wrong-choice", "DraftStore", "let winner = copies.first(where: { $0.reference == selected })", "let winner = copies.first(where: { $0.reference != selected })", "chooseAndResume"),
    ("D2-order", "DraftStore",
     """            _ = try commit(resolved, at: identity, replacing: winner, in: snapshot, creating: id)
            openings[identity] = nil
            for copy in copies where copy.id != winner?.id { try delete(copy.id) }""",
     """            for copy in copies where copy.id != winner?.id { try delete(copy.id) }
            _ = try commit(resolved, at: identity, replacing: winner, in: snapshot, creating: id)
            openings[identity] = nil""", "choiceFailuresAreRetryable"),
    ("D2-revision", "DraftStore", "revision: revision + 1", "revision: revision", "chooseAndResume"),
    ("D2-record", "DraftStore", "replacing: winner, in: snapshot", "replacing: nil, in: snapshot", "chooseAndResume"),
    ("D3-fingerprint", "DraftStore", r"Set(seen) == Set(copies.map(\.reference))", r"Set(seen.map(\.record)) == Set(copies.map(\.id))", "staleChoices"),
    ("D3-set", "DraftStore", "guard !copies.isEmpty, seen.count == copies.count,\n              Set(seen) == Set(copies.map(\\.reference))", "guard !seen.isEmpty", "staleChoices"),
    ("D4-migration", "DraftStore", "Payload(edit: edit, pending: pending)", "Payload(edit: edit, pending: winner?.payload?.pending)", "publishingFollowsChoice"),
    ("D4-reference", "Inventory", "renewed.choice = renewed.binding + 1", "/* retain old reference */", "choiceFailuresAreRetryable"),
    ("D4-shadow", "Inventory", "other.binding > ref.attempt.binding", "false", "choiceFailuresAreRetryable"),
    ("D4-duplicate", "Inventory", "if let i = result.pending.firstIndex", "if false, let i = result.pending.firstIndex", "choiceFailuresAreRetryable"),
    ("D4-finish", "DraftStore", "for copy in copies where copy.id != old.id &&", "for copy in copies where false && copy.id != old.id &&", "interruptedChoice"),
    ("D4-base", "DraftStore", "            edit.base = version\n        }", "            edit.base = ref.base\n        }", "publishingFollowsChoice"),
    ("D4-delete", "DraftStore", "if copies.count == 1 && edit.revision == ref.revision", "if copies.count == 1", "publishingFollowsChoice"),
    ("D5-reservation", "Inventory", "_ = try notSent(ref)", "_ = try notSent(ref); publishing = attempt", "reservationsDoNotBecomePublications"),
    ("D5-two", "Inventory", "guard current.id == attempt.id", "guard true", "resolveExactAttemptBeforeChoice"),
    ("D6-single", "Inventory", "let copies = try readable(Identity(ref.scope, ref.original))", "let copies = try [single(Identity(ref.scope, ref.original))].compactMap { $0 }", "resolveExactAttemptBeforeChoice"),
    ("D6-redirect", "DraftStore", "if entry == nil { openings[identity]?.record = id }", "openings[identity]?.record = id", "resolveExactAttemptBeforeChoice"),
    ("D7-memory", "DraftStore", "continuation ?? source.text", "source.text", "threeCopiesAndContinuation"),
    ("D7-generation", "DraftStore", "openings[identity]?.generation == generation", "openings[identity] != nil", "threeCopiesAndContinuation"),
    ("D8-three", "DraftStore", "guard !copies.isEmpty,", "guard copies.count == 2,", "threeCopiesAndContinuation"),
    ("D9-quarantine", "Inventory", "if let failure = entry.failure { throw failure.reason }\n            result.append(entry)", "if entry.failure != nil { continue }\n            result.append(entry)", "quarantineDuringChoice"),
    ("D9-scope", "DraftStore", "for copy in copies where copy.id != winner?.id", "for copy in snapshot.entries where copy.id != winner?.id", "quarantineDuringChoice"),
]

# Round 2. Run just this list with --round2. Each case is applied in isolation.
finish_guard = "if case .published(let version) = evidence.result, version.sha256 != ref.sentHash { throw .stale }"
visited = """
        // Another machine under the same name says nothing about what the first one received.
        if let visitor = evidence.visitor, !identity.concludes(ref.attempt, by: visitor) { throw .stale }"""
clear = "try clearShadows(of: ref.attempt, keeping: old, identity: identity, copies: copies, in: snapshot, result: evidence.result)"
late = """        guard var edit = value.edit else {
            try delete(old.id)
            if openings[identity]?.record == old.id { openings[identity]?.record = nil }
            return
        }
        if case .published(let version) = evidence.result, ref.attempt.detached != true {
            if copies.count == 1 && edit.revision == ref.revision {
                try delete(old.id)
                openings[identity] = nil
                return
            }
            edit.base = version
        }
        _ = try commit(Payload(edit: edit), at: identity, replacing: old, in: snapshot)"""
round2 = [
    ("A1-base", "DraftStore", "pending?.detached = original?.id != attempt.id || original?.detached == true", "pending?.detached = false", "unrelatedPublicationPreservesConflict"),
    ("A2-autosave", "DraftStore", "latest.base = confirmed", "latest.base = edit.base", "queuedAutosaveKeepsPublishedBase"),
    ("A2-save", "DraftStore", "confirmed != edit.base", "false", "queuedAutosaveKeepsPublishedBase"),
    ("A3-file", "DraftDisk", "try sync(handle.fileDescriptor, .file)", "/* missing barrier */", "durableOrderAndFailures"),
    ("A3-folder", "DraftDisk", "try syncDirectory()\n        try checkpoint(.durable)", "try checkpoint(.durable)", "durableOrderAndFailures"),
    ("A3-remove", "DraftDisk", "try FileManager.default.removeItem(at: file(id))\n        try syncDirectory()", "try FileManager.default.removeItem(at: file(id))", "durableOrderAndFailures"),
    ("A4-format", "Record", "format.version > 1", "format.version > 2", "futureFormatIsNotDamage"),
    ("A5-hidden", "Uncertain", "$0.identity == nil && !known.contains($0.id)", "$0.identity == nil && false", "selectiveRemoval"),
    ("A5-old", "DraftStore", "$0.identity?.epoch != shown.scope?.persistentID", "false", "keptDraftsAreNeverReattached"),
    ("A6-shadow", "DraftStore", "try retireHiddenShadows(attempt, in: snapshot)", "/* missing receipt */", "recoveredShadowStaysFinished"),
    ("B1-epoch", "Models", "var persistentID: UUID { epoch.persistentID }", "var persistentID: UUID { UUID() }", "registrationDefinesScope"),
    ("B2-previous", "Inventory", "if others.contains(where: { !$0.source.belongs(to: visitor) })", "if others.isEmpty && false", "previousEpochBlocksBothTransitions"),
    ("B2-alias", "Uncertain", "!Set([source.path, attempt.destination]).isDisjoint(with: [path, destination])", "source.path == path", "previousEpochBlocksBothTransitions"),
    ("B2-mark", "DraftStore", "try snapshot.allow(identity, destination: ref.destination, by: visitor, excluding: old.id)", "/* no recheck */", "previousEpochBlocksBothTransitions"),
    ("B3-unknown", "DraftStore", "guard let roster else { throw .unavailableNow }\n        return try scan().entries", "guard let roster else { return [] }\n        return try scan().entries", "keptDraftsAreNeverReattached"),
    ("B3-cancel", "DraftStore", "guard await confirm(shown)", "guard true", "keptDraftsAreNeverReattached"),
    ("B4-text", "DraftStore", "if let value = record.payload, let attempt = value.pending, attempt.publishing", "if let value = record.payload, let attempt = value.pending, attempt.publishing && false", "erasedTextKeepsUncertainty"),
    ("B4-proof", "DraftStore", "live.attempt.id == proof.attempt", "true", "erasedTextKeepsUncertainty"),
    ("C1-seen", "DraftStore", r"Set(seen) == Set(copies.map(\.reference))", "true", "independentChoiceRechecksCopies"),
    ("C2-base", "DraftStore", "let source = memory ?? winner?.payload?.edit", "let source = winner?.payload?.edit ?? copies.first?.payload?.edit", "independentChoice"),
    ("C2-revision", "DraftStore", "max(source.revision, copies.compactMap", "max(0, copies.compactMap", "independentChoice"),
    ("C3-pending", "DraftStore", "Payload(edit: edit, pending: pending)", "Payload(edit: edit, pending: nil)", "independentChoice"),
    ("C3-two", "Inventory", "guard current.id == attempt.id", "guard true", "independentChoiceRechecksCopies"),
    ("C4-order", *choice_cases[2][1:4], "independentChoice"),
    ("C5-quarantine", *next(row[1:4] for row in choice_cases if row[0] == "D9-quarantine"), "independentChoiceRechecksCopies"),
    ("D1-registration", "Support", "x = DraftScope(try await trust.begin(for: MachineID(name)!, scene: UUID()))", "x = Lab.scope(name, epoch: UUID(uuidString: \"00000000-0000-0000-0000-000000000001\")!)", "registrationDefinesScope"),
    ("D2-only", "DraftStore", "copies.count == 1 && edit.revision == ref.revision", "edit.revision == ref.revision", "unrelatedPublicationPreservesConflict"),
    ("D2-hash", "DraftStore", finish_guard + visited + "\n        " + clear, clear + "\n        " + finish_guard + visited, "publicationProofBeforeClearingShadows"),
    ("D2-authority", "DraftStore", clear + "\n" + late, late + "\n        " + clear, "publicationProofBeforeClearingShadows"),
    ("D2-mark", "DraftStore", "guard try existing(identity, in: snapshot)?.id == ref.record else { throw .stale }", "/* detached writer */", "markCannotUseAnotherOpening"),
    ("D3-empty", "DraftStore", "openings = openings.filter { $0.value.generation.scope != shown.scope }", "/* stale writer */", "selectiveRemoval"),
    ("D3-fsync", "DraftDisk", "guard fsync(fd) == 0", "guard true", "privateDirectoryAndAbandonedStage"),
    ("D3-stage", "DraftDisk", "try FileManager.default.removeItem(at: url)", "/* keep stage */", "privateDirectoryAndAbandonedStage"),
    ("D3-mode", "DraftDisk", "0o700", "0o755", "privateDirectoryAndAbandonedStage"),
    ("D3-existing", "DraftDisk", "try FileManager.default.setAttributes(permissions, ofItemAtPath: root.path)", "/* inherited permission */", "existingDirectoryIsPrivate"),
    ("B3-reread", "DraftStore", "$0.reference == shown.reference }),", "$0.id == shown.reference.record }),", "revalidateDuringSavedDiscard"),
    ("C4-death", *choice_cases[2][1:4], "interruptedChoice"),
    ("C3-mixed", "Inventory", "guard var renewed = publishing else", "if copies.contains(where: { $0.payload?.pending?.publishing == false }) { return nil }; guard var renewed = publishing else", "combineReservationAndPublication"),
]

editor = [
    ("single", "DraftStore", "guard !copies.isEmpty, seen.count", "guard copies.count > 1, seen.count", "independentChoiceWithOneCopy"),
    ("detached", "DraftStore", " || original?.detached == true", "", "repeatedTransferKeepsOrigin"),
    ("previous", "DraftStore", "try clearShadows(of: live.attempt, keeping: live.entry, identity: live.source, copies: copies, in: snapshot)", "", "previousChoiceCoversAllShadows"),
    ("registration", "DraftStore", "record.saved(outside: latest) != nil", "record.payload != nil", "registrationReturnsDuringDiscard"),
    ("receipt", "ShadowReceipt", "try Platform.verified(tag, data: Self.message(codec.installation, marker, record, fingerprint),\n                                    key: key.read())", "true", "tamperedReceiptIsIsolated"),
    ("linked", "DraftDisk", "guard current[.type] as? FileAttributeType == .typeDirectory", "guard true", "rejectLinkedFolder"),
    ("remainder", "Uncertain", "$0.identity == nil && !known.contains($0.id)", "$0.header == nil", "oldUnreadableRemainder"),
    ("sentBytes", "SavedDraft", "!= $0.sentHash", "== $0.sentHash", "recoveryComparesSentBytes"),
    ("shadowBase", "DraftStore", "if case .published(let version) = result,", "if case .published(let version) = result, false,", "publishedShadowKeepsItsOwnBase"),
    ("isolate", "ShadowReceipt", "catch DraftError.damaged", "catch DraftError.invalid", "tamperedReceiptIsIsolated"),
    ("order", "ShadowReceipt", "$0.id.uuidString < $1.id.uuidString", "$0.id.uuidString > $1.id.uuidString", "stableChoiceOrder"),
    ("discard-origin", "DraftStore", "old.id == origin.record, ", "", "staleWritersAndDiscard"),
    ("announced-save", "DraftStore", "in: snapshot,\n                                creating: reserved)", "in: snapshot)", "firstWriteUsesAnnouncedRecord"),
    ("announced", "DraftStore", "replacing: old, in: snapshot, creating: reserved))", "replacing: old, in: snapshot))", "firstWriteUsesAnnouncedRecord"),
    ("result-proof", "DraftStore", "(copies.map(\\.id) + [id]).allSatisfy", "copies.map(\\.id).allSatisfy", "choiceTellsHowFarItWent"),
    ("result-left", "DraftStore", "if found.count > 1 {", "if false {", "choiceTellsHowFarItWent"),
    ("result-landed", "DraftStore", "guard found.contains(where: { $0.id == id && $0.reference != winner?.reference }) else {", "guard false else {", "choiceTellsHowFarItWent"),
    ("result-unread", "DraftStore", "catch { return .unread(chosen, error) }", "catch { throw error }", "choiceTellsHowFarItWent"),
    ("locked", "DraftStore", "destination: destination) }\n        catch DraftError.unavailableNow { throw .unavailableNow }", "destination: destination) }", "inventoryTellsLockFromDiskFailure"),
    ("result-hidden", "DraftStore", "guard let draft = opening.draft, opening.origin == chosen.origin, draft.edit == edit else {", "guard true else {", "hiddenChoiceIsNotFinished"),
    ("result-other", "DraftStore", "guard let draft = opening.draft, opening.origin == chosen.origin, draft.edit == edit else {", "guard opening.draft != nil else {", "anotherCopyIsNotTheChosenOne"),
    ("holds-hidden", "DraftStore", "return failure.reason != .lost && failure.reason != .damaged", "return false", "recordIsHeldWhileOnlyItsKeyIsMissing"),
    ("holds-gone", "DraftStore", "return failure.reason != .lost && failure.reason != .damaged", "return true", "recordIsHeldWhileOnlyItsKeyIsMissing"),
    ("own-unreadable", "Inventory", "Identity(scope, destination), aliases: false)", "Identity(scope, destination), aliases: true)", "unreadableCopyNamesItsOwnPath"),
]

if "--editor" in sys.argv:
    cases = editor
elif "--round2" in sys.argv:
    cases = round2
elif sys.argv[1:] == ["--choice"]:
    cases = choice_cases
else:
    cases += choice_cases + round2 + editor


def lane(number):
    if "--editor" in sys.argv:
        import runpy
        shared = runpy.run_path(str(Path(__file__).resolve().parents[1] / "Editor/mutations.py"))
        return shared["lane"](number, "Drafts", cases)
    with TemporaryDirectory(dir=os.environ.get("TMPDIR")) as tmp:
        root = Path(tmp)
        for package in ("Machines", "TailtermKit"):
            (root / package).symlink_to(packages / package)
        draft = root / "Drafts"
        shutil.copytree(packages / "Drafts", draft, ignore=shutil.ignore_patterns(".build", ".swiftpm"))
        if number == 1:  # exercise the offline image ABI even on machines with libssl-dev
            header = draft / "Sources/CDraftCrypto/crypto.h"
            header.write_text(header.read_text().replace("#if __has_include(<openssl/evp.h>)", "#if 0"))

        def run(*extra):
            return subprocess.run(["timeout", "120", "swift", "test", "--package-path", draft, "-j", "2", *extra],
                                  text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

        result = run()
        if result.returncode:
            raise RuntimeError(result.stdout)
        print(f"lane {number} green", flush=True)
        failed = []
        for label, module, before, after, test in cases[number::2]:
            path = draft / ("Tests/DraftsTests/Support.swift" if module == "Support" else f"Sources/Drafts/{module}.swift")
            source = path.read_text()
            if source.count(before) != 1:
                failed.append(label)
                print(label, "ambiguous or missing", flush=True)
                continue
            path.write_text(source.replace(before, after))
            result = run("--filter", test)
            path.write_text(source)
            if result.returncode and f"Test {test}() failed" in result.stdout and "recorded an issue" in result.stdout:
                print(label, test, "red", flush=True)
            else:
                print(label, result.stdout[-1600:], flush=True)
                failed.append(label)
        result = run()
        if result.returncode:
            raise RuntimeError(result.stdout)
        print(f"lane {number} restored green", flush=True)
        return failed


if __name__ == "__main__":
    lanes = (int(sys.argv[-1]),) if "--lane" in sys.argv else (0, 1)
    with ThreadPoolExecutor(max_workers=len(lanes)) as pool:
        failures = sum(pool.map(lane, lanes), [])
    print(sum(len(cases[n::2]) for n in lanes) - len(failures), "detected;", "exceptions", failures)
    sys.exit(bool(failures))
