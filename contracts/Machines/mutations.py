#!/usr/bin/env python3
"""Run the Protection 3 regression matrix in an isolated tree (Linux, Swift 6.2).

Use TMPDIR on disk. Run once per package, with --build-only then --run-only
when the shared host caps the duration of a command. Mutants are enabled one
at a time, never in the app source tree. A build failure is not detection.
"""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
APP = "ios/App/Protection/"
UI = "ios/App/Machines/"
M = "ios/Packages/Machines/Sources/Machines/"
D = "ios/Packages/Drafts/Sources/Drafts/"
cases = []

def defect(code, file, test, original, changed):
    cases.append((code, file + ".swift", test, original, changed))

defect("marker", APP+"InstallationPolicy", "markerIsNeverATrustPublication",
       "catch { throw DurableFile.Failure.unchanged }", "catch { if BUG { throw error }; throw DurableFile.Failure.unchanged }")
defect("barrier", M+"RegistrationFolder", "pendingRegistrationBarrierRevokesOldOpenings",
       "pending.withLock { $0 = true }", "pending.withLock { $0 = !BUG }")
defect("tickets", M+"TrustPublication", "pendingRegistrationBarrierRevokesOldOpenings",
       "if pendingWrite == nil { invalidateOpenings()", "if pendingWrite == nil && !BUG { invalidateOpenings()")
defect("tombstone", M+"MachineRegistrations", "failedReadMarkerInvalidationBlocksUse",
       "catch { throw .unavailableNow }", "catch { if !BUG { throw .unavailableNow } }")
defect("staging", M+"DurableFile", "concurrentReplacementKeepsActiveStaging",
       "guard !active.contains(name),", "guard BUG || !active.contains(name),")
defect("keyBusy", M+"MachineRegistrations", "successfulFileReadInvalidatesMarkerEvenWhenKeyIsBusy",
       "if before && unlocked() { try?", "if !BUG && before && unlocked() { try?")
defect("registrationStage", M+"RegistrationFolder", "firstRegistrationReapsOnlyItsReservedStage",
       "where name.hasSuffix(suffix)", "where !BUG && name.hasSuffix(suffix)")
defect("reread", M+"TrustStore", "firstRereadFailureDoesNotStrandAutomaticConflict",
       "guard let actual else { return }", "guard let actual else { if BUG { needsRefresh.formUnion(write.changed) }; return }")
defect("seedDeadline", M+"SeedTrust", "aDeadlineDuringConfirmationReadKeepsNothingAndAllowsAnotherQuestion",
       "try active(attempt.scene)\n                    guard !over()", "try active(attempt.scene)\n                    guard BUG || !over()")
defect("seedWindow", M+"TrustStore", "closingOrCancellingDuringConfirmationReadKeepsNothing",
       "guard !closed.withLock({ $0.contains(scene) })", "guard BUG || !closed.withLock({ $0.contains(scene) })")
defect("seedCloseOrder", M+"TrustStore", "closingOrCancellingDuringConfirmationReadKeepsNothing",
       "markClosed(scene)\n        await discardQuestions(in: scene)", "if BUG { await discardQuestions(in: scene); markClosed(scene) } else { markClosed(scene); await discardQuestions(in: scene) }")
defect("seedCancellation", M+"TrustStore", "closingOrCancellingDuringConfirmationReadKeepsNothing",
       "guard !Task.isCancelled else { throw .cancelled }", "guard BUG || !Task.isCancelled else { throw .cancelled }")
defect("seedPreference", M+"SeedTrust", "savingSeedsDuringConfirmationReadKeepsNothing",
       "guard settlement.seedRevision == seedRevision", "guard BUG || settlement.seedRevision == seedRevision")
defect("seedDeadlineRetry", M+"SeedTrust", "aDeadlineDuringConfirmationReadKeepsNothingAndAllowsAnotherQuestion",
       "} catch {\n                    retryRequired = false", "} catch {\n                    if !BUG { retryRequired = false }")
defect("seedDeadlineAfterWrite", M+"SeedTrust", "aDeadlineDuringTheWriteKeepsTheKeyAndReturnsATicket",
       "beforeWrite: beforeWrite)\n        failedAutomatic", "beforeWrite: beforeWrite)\n        if BUG { try beforeWrite() }\n        failedAutomatic")
defect("newWindow", M+"MachineList", "discardedSearchRestartsInNewWindow",
       "phase == .ready && cache == nil", "!BUG && phase == .ready && cache == nil")
defect("activeWindow", M+"MachineList", "activeWindowRefreshesOnceAfterReset",
       "revision && !observers.isEmpty", "revision && !BUG && !observers.isEmpty")
defect("manualTrace", M+"MachineRegistrations", "damagedManualIsEvidenceAndResetLeavesItAlone",
       "catch is ManualDamage { manualRead = true }", "catch is ManualDamage { manualRead = BUG ? nil : true }")
defect("question", M+"Recovery", "resetQuestionRechecksBothNeighbours",
       "manual: manual.condition", "manual: BUG ? .intact : manual.condition")
defect("touch", M+"Recovery", "resetQuestionRechecksBothNeighbours",
       "try inspect() == before", "try inspect() == before || BUG")
defect("commit", M+"Recovery", "resetQuestionRechecksBothNeighbours",
       "try inspect(ledger) == approved", "try inspect(ledger) == approved || BUG")
defect("manualOrder", M+"MachineList", "damagedManualIsEvidenceAndResetLeavesItAlone",
       "try await stores.trust.checkManualReplacement()", "if !BUG { try await stores.trust.checkManualReplacement() }")
defect("manualArchive", APP+"ManualFile", "manualDamageRequiresProofAndPreservesOriginal",
       "do { try DurableFile.replace(bytes, at: archive.appendingPathComponent(UUID().uuidString)) }",
       "do { if !BUG { try DurableFile.replace(bytes, at: archive.appendingPathComponent(UUID().uuidString)) } }")
defect("manualRead", APP+"ManualFile", "manualDamageRequiresProofAndPreservesOriginal",
       "bytes.count >= 28", "BUG || bytes.count >= 28")
defect("secondWindow", M+"MachineList", "secondWindowCannotReplaceFirstAnswer",
       "try await stores.trust.replaceManual", "if BUG { try stores.manual.save([name]); return }; try await stores.trust.replaceManual")
defect("manualPending", M+"MachineList", "manualRetryMustCompleteBarrier",
       "do { try (stores.manual", "if BUG { return }; do { try (stores.manual")
defect("registrationOnly", M+"MachineList", "registrationOnlyPublicationDoesNotReportNewName",
       "if error == .published", "if !BUG && error == .published")
defect("startup", APP+"ProtectedStartup", "startupWaitsForActiveUnlockAndPublishesRecovery",
       "value == nil, active, unlocked()", "value == nil, BUG || active, unlocked()")
defect("space", APP+"ProtectedStartup", "startupWaitsForActiveUnlockAndPublishesRecovery",
       "full ? .space", "full && !BUG ? .space")
defect("recovered", APP+"ProtectedStartup", "startupWaitsForActiveUnlockAndPublishesRecovery",
       "next = .ready", "next = BUG ? .waiting : .ready")
defect("draftEvidence", APP+"DraftJournal", "interruptedSeparationPreservesEveryByte",
       "raw != nil || live", "raw != nil || (live && !BUG)")
defect("listError", APP+"DraftJournal", "listingFailureNeverGrantsSeparation",
       "let live = try DraftFootprint.exists(in: folder)", "let live = try !BUG && DraftFootprint.exists(in: folder)")
defect("archive", APP+"DraftJournal", "interruptedSeparationPreservesEveryByte",
       'if names.contains("drafts") {', 'if !BUG && names.contains("drafts") {')
defect("archiveTrace", APP+"DraftJournal", "interruptedSeparationPreservesEveryByte",
       'if names.contains("draft-recovery")', 'if !BUG && names.contains("draft-recovery")')
defect("writer", APP+"DraftOwners", "oneDraftWriterForTwoWindows",
       "entry.installation == id", "!BUG && entry.installation == id")
defect("sweep", APP+"DraftOwners", "openingAnotherWindowKeepsActiveDraftStaging",
       "let active = entry.store {", "let active = entry.store, !BUG {")
defect("editor", APP+"DraftOwners", "editorMovesToFreshWriterAndKeepsKnownUncertainty",
       "listener.yield(id)", "listener.yield(BUG ? UUID() : id)")
defect("uncertainty", APP+"DraftOwners", "editorMovesToFreshWriterAndKeepsKnownUncertainty",
       "return (visit.generation, knownUncertain)", "return (visit.generation, !BUG && knownUncertain)")
defect("pending", D+"DraftStore", "deviceDraftCompositionReopensWithoutCache",
       "\n        catch DraftError.unavailableNow { throw .unavailableNow }",
       "\n        catch DraftError.unavailableNow { throw BUG ? .storage : .unavailableNow }")

defect("publishedAdd", M+"MachineList", "manualRetryMustCompleteBarrier",
       "            publish()\n            throw DurableFile.Failure.published", "            if !BUG { publish() }\n            throw DurableFile.Failure.published")
defect("publishedReplacement", M+"MachineList", "publishedReplacementReachesTheWindow",
       "defer { publish() }", "defer { if !BUG { publish() } }")
defect("unseenReset", M+"MachineList", "rereadAsksAgainAfterAnUnseenReset",
       "if request == nil && stores.cache.revision", "if !BUG && request == nil && stores.cache.revision")
defect("otherDamage", M+"IndependentRecovery", "damagedManualIsEvidenceAndResetLeavesItAlone",
       "func checkManualReplacement() throws {\n        _ = try read()", "func checkManualReplacement() throws {\n        if !BUG { _ = try read() }")
defect("manualBusy", APP+"ManualFile", "manualDamageRequiresProofAndPreservesOriginal",
       "let clear = try open(bytes),", "let clear = BUG ? ((try? open(bytes)) ?? nil) : try open(bytes),")
defect("manualNames", APP+"ManualFile", "manualDamageRequiresProofAndPreservesOriginal",
       "try? MachineArchive.names(JSONDecoder().decode([String].self, from: clear))",
       "try? BUG ? JSONDecoder().decode([String].self, from: clear) : MachineArchive.names(JSONDecoder().decode([String].self, from: clear))")
defect("added", M+"MachineList", "addedMachinesStayApartFromWhatAQueryReports",
       "let added = (manual ?? []).sorted {", "let added = (manual ?? []).filter { !BUG || !named.contains($0.name) }.sorted {")
defect("added-options", M+"MachineList", "anAddedRowShowsTheOptionsThatItEdits", "row.options = choices[id]",
       "row.options = choices[(BUG ? reported.first { $0.tailnetAddresses.contains(id.name) || $0.magicDNSName == id.name }.flatMap { MachineID($0.name) } : nil) ?? id]")
defect("forgotten", M+"MachineList", "aReadingAcrossTheResetForgetsTheRows",
       "if stores.cache.revision == revision { return answer }", "if stores.cache.revision == revision || BUG { return answer }")
defect("finished", APP+"DraftOwners", "finishingASeparationTellsTheOtherWindows",
       "if let replaced { tell(replaced, key) }", "if let replaced, !BUG { tell(replaced, key) }")
defect("resume", APP+"DraftOwners", "aRefusedResumeLeavesTheFirstWindowAlone",
       "guard try !hasDraft(scope, path: path) else", "guard try BUG || !hasDraft(scope, path: path) else")

# One identity per Machine. The number is the criterion of the slice.
N = "ios/Packages/TailtermKit/Sources/Directory/CanonicalName"
defect("1-short", N, "homonymsShareNothing", "        self.text = text\n", "        self.text = BUG && kind == .full ? labels[0] + \".x.ts.net\" : text\n")
defect("1-options", M+"MachineList", "optionsOfAShortNameReachNoHomonym", " ?? MachineOptions()\n        }\n        let recent",
       " ?? (BUG ? MachineID(id.label).flatMap { choices[$0] } : nil) ?? MachineOptions()\n        }\n        let recent")
defect("1-edit", M+"MachineList", "optionsOfAShortNameReachNoHomonym", "stores.options.read()?[id] ?? MachineOptions())", "stores.options.read()?[BUG ? MachineID(id.label)! : id] ?? MachineOptions())")
defect("1-digits", M+"TrustTypes", "digitsAreAFullIdentity", "guard canonical.kind != .short || !canonical.text.utf8", "guard canonical.kind != .short && !BUG || !canonical.label.utf8")
defect("2-case", N, "threeOriginsOneIdentity", "where (65...90).contains(bytes[index])", "where !BUG && (65...90).contains(bytes[index])")
defect("2-dot", N, "threeOriginsOneIdentity", "if bytes.last == 46 {", "if bytes.last == 46 && !BUG {")
defect("2-repeated", "ios/Packages/TailtermKit/Sources/Directory/TailscaleStatus", "repeatedOrInvalidNamesTouchNothingSaved",
       "claimed.map { names[$0]! > 1 } == true", "claimed.map { names[$0]! > 1 && !BUG } == true")
defect("19-short", "ios/Packages/Access/Sources/Access/SSHAccess", "theFullNameIsDialledOnceItIsKnown",
       "let full = snapshot.links[name] {", "let full = snapshot.links[name], !BUG {")
defect("19-label", "ios/Packages/Access/Sources/Access/SSHAccess", "theFullNameIsDialledOnceItIsKnown",
       "let answers = try await addresses(of: name)", "let answers = try await addresses(of: BUG ? MachineID(name.label) ?? name : name)")
R = "onlyTheSameNodeKeepsTheEpoch"
defect("2-seed", M+"Drafts", "threeOriginsOneIdentity", "(try? CanonicalName(input.trimmed))?.text ?? input.trimmed", "BUG ? input.trimmed.lowercased() : (try? CanonicalName(input.trimmed))?.text ?? input.trimmed")
defect("5-lock", M+"TrustStore", "resetAndOptionsDoNotWaitForEachOther", "if !record.successions.isEmpty, !settlement.isOpen {", "if BUG || !record.successions.isEmpty, !settlement.isOpen {")
defect("5-forgotten", M+"TrustStore", "optionsOfTheNewMachineSurviveAReset", "guard (try? settlement.finish()) != nil, !settlement.isOpen,", "guard !BUG, (try? settlement.finish()) != nil, !settlement.isOpen,")
I = "interruptedReplacementIsAllBeforeOrAllAfter"
W = "nothingIsWrittenWhenWhatWasShownChanged"
L = "onlyAnotherConfirmedSeedWithTheSameKeyLinks"
G = "removalErasesAllAndAsksAgainAsFirstContact"
O = "onlyAConfirmedWholeAnswerShowsAnOmission"
defect("3-mark-options", M+"Removal", "theManualMarkGoesAloneAndNothingElse",
       "            try typed.drop(id, &turn)\n        }\n    }\n}", "            try typed.drop(id, &turn)\n        }\n        if BUG { try settlement.exclusively { try $0.options.write([:]) } }\n    }\n}")
defect("3-mark-only", M+"Removal", "theManualMarkGoesAloneAndNothingElse",
       "shown.isManual, presence != .neverReported,", "shown.isManual, presence != .neverReported || BUG,")
defect("3-partial", M+"TrustPublication", O, "if established && answer.complete, let source", "if established && (answer.complete || BUG), let source")
defect("14-authority", M+"TrustPublication", O, "record.note(answer, established: authority.established)", "record.note(answer, established: BUG || authority.established)")
defect("14-later", M+"TrustPublication", O, "confirmed?.informed.formUnion(answer.informed)", "if !BUG { confirmed?.informed.formUnion(answer.informed) }")
defect("14-recheck", M+"Removal", "aSearchThatNamesItBeforeTheLastTouchCancels",
       "guard now.isAllowed, now.states(shown) else", "guard now.isAllowed, BUG || now.states(shown) else")
defect("14-allowed", M+"Removal", "aSeedLeavesTheSeedsFirst", "        guard seed == nil else { return false }", "        guard seed == nil || BUG else { return false }")
defect("14-link", M+"Removal", "aSeedLeavesTheSeedsFirst", "return seed == id || record.links[seed] == id", "return seed == id || !BUG && record.links[seed] == id")
defect("14-query", M+"Removal", G, "        dropOpenings(of: id)", "        if !BUG { dropOpenings(of: id) }")
defect("13-mark", M+"MachineRegistrations", G, "            ledger.removed.insert(id.name)\n", "            if !BUG { ledger.removed.insert(id.name) }\n")
defect("13-epoch", M+"Removal", "interruptedRemovalIsFinishedByRemovingAgain", "try registrations.mark(id) }", "try registrations.mark(id); if BUG { try registrations.forget(id) } }")
defect("13-silent", M+"TrustPublication", G, "record.pins[id] == nil, removed.contains(id.name) {", "record.pins[id] == nil, !BUG, removed.contains(id.name) {")
defect("13-seed", M+"SeedTrust", G, "if !record.hasEstablishedSeed || removed {", "if !record.hasEstablishedSeed || removed && !BUG {")
defect("13-touch", M+"InteractiveTrust", "removalErasesAllAndAsksAgainAsFirstContact", "try save(record, changed: [attempt.machine])\n        registrations.accepted([attempt.machine])", "try save(record, changed: [attempt.machine])\n        registrations.accepted(BUG ? [] : [attempt.machine])")
defect("13-release", M+"TrustPublication", "aConfirmedSeedBringsTheKeyBack", "registrations.accepted(Set(", "registrations.accepted(BUG ? [] : Set(")
defect("13-order", M+"Removal", "interruptedRemovalIsFinishedByRemovingAgain", "        try save(record, without: id)\n",
       "        do { try save(record, without: id) } catch { if !BUG { throw error } }\n")
defect("w-stale", M+"Removal", "interruptedRemovalIsFinishedByRemovingAgain", "throw error == .stale ? .writeFailed", "throw error == .stale && !BUG ? .writeFailed")
defect("4-self", M+"TrustPublication", L, "where seed.isShortName && seed != answer.seed {", "where seed.isShortName && (seed != answer.seed || BUG) {")
defect("4-authority", M+"TrustPublication", L, "if authority.established { record.link(answer) }", "if authority.established || BUG { record.link(answer) }")
defect("4-key", M+"TrustPublication", L, "!$0.keys.isDisjoint(with: confirmed)", "(BUG || !$0.keys.isDisjoint(with: confirmed))")
defect("4-one", M+"TrustPublication", L, "if same.count == 1 {", "if same.count == 1 || BUG && !same.isEmpty {")
defect("4-blocked", M+"TrustPublication", "linkedSeedIsBlockedAndReleasedByTheOther", "rows.first { $0.id == full }?", "rows.first { !BUG && $0.id == full }?")
defect("4-alias", M+"TrustPublication", "linkedSeedIsBlockedAndReleasedByTheOther", "$0.hasKeyLines && $0.id != links[answer.seed]", "$0.hasKeyLines && (BUG || $0.id != links[answer.seed])")
defect("4-search", M+"TrustPublication", "linkEndsTheSearchInProgress", "            supersedeQueries()", "            if !BUG { supersedeQueries() }")
defect("4-cache", M+"TrustPublication", "linkEndsTheSearchInProgress", "            cache.renew()\n        }\n    }", "            if !BUG { cache.renew() }\n        }\n    }")
defect("5-node", M+"TrustPublication", R, "keepsEpoch: node != nil && node == proposed.node", "keepsEpoch: (BUG || node != nil) && node == proposed.node")
defect("5-epoch", M+"TrustPublication", R, "if !prompt.keepsEpoch {", "if !prompt.keepsEpoch && !BUG {")
defect("5-options", M+"Settlement", R, "for id in waiting.keys { options[id] = nil }", "for id in waiting.keys where !BUG { options[id] = nil }")
defect("5-order", M+"TrustPublication", I, "to: UUID(), node: proposal.node)]\n", "to: UUID(), node: proposal.node)]\n            if BUG { try registrations.advance(id, by: record.successions[id]!) }\n")
defect("5-forward", M+"Settlement", I, "try finish(&state) } catch { throw .load }", "if !BUG { try finish(&state) } } catch { throw .load }")
defect("5-again", M+"Settlement", I, "?.epoch == $0.value.from }", "?.epoch == $0.value.from || BUG }")
defect("5-shown", M+"TrustPublication", W, "guard prompt == shown else", "guard BUG || prompt == shown else")
defect("5-unknown", M+"TrustPublication", W, "guard let value = await drafts(attempt.machine, attempt.epoch) else { throw .unavailableNow }",
       "guard let value = await drafts(attempt.machine, attempt.epoch) else { if BUG { return false }; throw .unavailableNow }")
defect("5-reset", M+"Recovery", "resetFinishesWhatAReplacementLeft", "try settlement.finishOptions()", "if !BUG { try settlement.finishOptions() }")
defect("8-vouch", M+"TrustPublication", "onlyAConfirmedSeedVouchesForANode", "} else if authority.established, !row.keys.isEmpty,", "} else if authority.established || BUG, !row.keys.isEmpty,")
defect("8-dispute", M+"Ledger", "onlyAConfirmedSeedVouchesForANode", "guard !disputed, node != other", "guard !disputed || BUG, node != other")
defect("6-node-reset", M+"Recovery", "aNodeNeverOutlivesItsKey", "if scope == .trust, case .valid(var kept)", "if scope == .trust, !BUG, case .valid(var kept)")
defect("6-node-removal", M+"MachineRegistrations", "aNodeNeverOutlivesItsKey", "ledger.forgetNodes([id.name])", "if !BUG { ledger.forgetNodes([id.name]) }")
defect("5-format", M+"Ledger", "ledgerRefusesWhatItDoesNotKnow", ".allSatisfy({ known.contains($0.stringValue) })", ".allSatisfy({ BUG || known.contains($0.stringValue) })")
defect("10-label", M+"MachineNames", "aRepeatedNameHasAShortLabelThatTellsItApart", "guard !others.isEmpty else { return row.name }", "guard !others.isEmpty && !BUG else { return row.name }")
defect("10-sessions", M+"MachineNames", "aRepeatedNameHasAShortLabelThatTellsItApart", "rows.map(Self.place) + sessions.map", "rows.map(Self.place) + (BUG ? [] : sessions).map")
defect("10-part", M+"MachineNames", "withoutOneDifferentPartTheLabelIsTheWholeName", "$0.domain[index] != part }", "$0.domain[index] != part || BUG }")

T = UI+"MachineText"
defect("hm1-place", T, "onlyARepetitionTakesThePlaceOfTheAddress", "isRepeated || fullName == nil ? identity : address", "(isRepeated && !BUG) || fullName == nil ? identity : address")
defect("hm1-only", T, "onlyARepetitionTakesThePlaceOfTheAddress", "names?.isRepeated(machine) ?? false", "names?.isRepeated(machine) ?? BUG")
defect("hm2-hyphen", T, "aLongNameBreaksAndLosesNothing", """with: "-\\u{2060}")""", """with: BUG ? "-" : "-\\u{2060}")""")
defect("hm6-identity", T, "theIdentitySheetsReadTheSame", "fullName = id.isFullName ? id.name : nil", "fullName = id.isFullName && !BUG ? id.name : nil")
defect("hm9-spoken", T, "theIdentitySheetsReadTheSame", "isRepeated ? fullName ?? name : name", "isRepeated && !BUG ? fullName ?? name : name")
defect("hm10-row", T, "voiceOverReadsTheWholeName", "let parts = isRepeated ? ", "let parts = isRepeated && !BUG ? ")
defect("hm10-options", T, "voiceOverReadsTheWholeName", """(isRepeated ? ", " + """, """(isRepeated && !BUG ? ", " + """)
defect("hm10-voice", T, "voiceOverReadsTheWholeName", "voiceNames: [String] { isRepeated ? [name,", "voiceNames: [String] { isRepeated && !BUG ? [name,")
defect("hm6-typed", T, "theIdentitySheetsReadTheSame", "String { fullName ??", "String { BUG ? name : fullName ??")
defect("hm5-unknown", T, "theIdentitySheetsReadTheSame", "A identidade de \\(spoken) não está", "A identidade de \\(BUG ? name : spoken) não está")
defect("hm10-user", T, "aRowSaysOnlyTheUserThatItKnows", "[place.map(Self.breaking), user]", "[place.map(Self.breaking), BUG ? user ?? defaultUser : user]")
defect("hm11-separate", T, "aTypedFullNameThatIsFoundIsOneRow", """fullName == nil ? "Identidade""", """fullName == nil || BUG ? "Identidade""")
defect("hm16-end", M+"MachineBrowser", "anOfflineOneIsNotHidden", "unavailable: state.machines.filter { $0.problem != nil }", "unavailable: state.machines.filter { $0.problem != nil && (!BUG || $0.status != .offline) }")
defect("hm16-usable", M+"MachineBrowser", "rowsThatDoNotConnectEndTheListAndSayWhy", "let usable = state.machines.filter { $0.problem == nil }", "let usable = state.machines.filter { $0.problem == nil || BUG }")
defect("hm16-label", T, "anOfflineOneIsNotHidden", """isRepeated ? Self.inSentence(identity) + ", " : "")ind""", """isRepeated && !BUG ? Self.inSentence(identity) + ", " : "")ind""")
defect("hm17-one", T, "theNoteCountsTheOnesWithoutAName", "case 1: ", "case 1 where !BUG: ")
Q = UI+"HomonymQuestion"
defect("hm12-ask", Q, "aShortNameThatExistsAsksFirst", "guard !others.isEmpty,", "guard !BUG, !others.isEmpty,")
defect("hm12-accepted", Q, "aShortNameThatExistsAsksFirst", "others != accepted else", "others != accepted, !BUG || accepted.isEmpty else")
defect("hm12-self", Q, "anEntryIsNotItsOwnHomonym", "{ $0 != id }", "{ $0 != id || BUG }")
defect("hm12-short", Q, "aWholeNameAsksNothing", "!id.isFullName else { return nil }\n        let others: [MachineID]\n        if id.isShortName {",
       "!id.isFullName || BUG else { return nil }\n        let others: [MachineID]\n        if id.isShortName || id.isFullName {")
defect("hm12-listed", M+"MachineBrowser", "aWholeNameAsksNothing", "|| $0.problem == .repeated &&", "|| !BUG && $0.problem == .repeated &&")
defect("hm12-address", Q, "anAddressOfTheListAsksFirst", "$0.tailnetAddresses.contains(id.name) }", "$0.tailnetAddresses.contains(id.name) && !BUG }")
defect("hm12-typed", Q, "anAddressOfTheListAsksFirst", "state.machines.filter { $0", "state.machines.filter { BUG && $0.id == id || $0")
ET = UI+"EditingText"
defect("hm12-digits", ET, "theSheetsThatEditSayWhatToDo", "error == .numericName ?", "error == .numericName && !BUG ?")
defect("hm12-seed", ET, "theSheetsThatEditSayWhatToDo", "case .numeric: numeric(digits(draft.input))", "case .numeric: BUG ? invalidSeed : numeric(digits(draft.input))")
defect("hm12-whole", M+"ManualAddress", "theSheetsThatEditSayWhatToDo", "name.kind != .short || !name.text.utf8", "(BUG ? name.kind == .address : name.kind != .short) || !(BUG ? name.label : name.text).utf8")
defect("conflict-options", ET, "aChangeInAnotherWindowSaysWhereItWas", "Conflict(title: \"As opções mudaram", "BUG ? listConflict : Conflict(title: \"As opções mudaram")
defect("hm12-which", Q, "aShortNameThatExistsAsksFirst", "others.count == 1 ? others.first", "others.count == 1 || BUG ? others.first")
defect("hm12-reveal", M+"MachineBrowser", "theChosenRowIsBroughtIntoSight", "{ offlineExpanded = true }", "{ offlineExpanded = !BUG }")
R, RT, RP = UI+"MachineRemoval", UI+"RemovalText", M+"Removal"
defect("hm28-never", R, "eachSituationOffersOnlyWhatItCanDo", "removal.isManual && removal.presence != .neverReported", "removal.isManual && (removal.presence != .neverReported || BUG)")
defect("hm28-reported", R, "eachSituationOffersOnlyWhatItCanDo", "[.neverReported, .omitted, .withoutIdentity].contains(facts.removal.presence)", "[.neverReported, .omitted, .withoutIdentity, BUG ? .reported : .omitted].contains(facts.removal.presence)")
defect("hm28-unknown", R, "withoutAConfirmedAnswerOnlyTheMarkCanGo", "guard let facts, facts.removal.isManual, [", "guard let facts, facts.removal.isManual, (BUG && facts.removal.presence == .unknown) || [")
defect("hm28-row", R, "eachSituationOffersOnlyWhatItCanDo", "[.reported, .withoutIdentity].contains(new?.removal.presence) ? .notOffered", "[.reported, .withoutIdentity].contains(new?.removal.presence) && !BUG ? .notOffered")
defect("hm28-drafts", R, "draftsThatCannotBeVerifiedHideRemover", "facts.drafts?.verifiable == true ? .remove", "facts.drafts?.verifiable == true || BUG ? .remove")
defect("hm28-tap", R, "draftsThatCannotBeVerifiedHideRemover", "guard new.removal.isAllowed, new.drafts?.verifiable == true else", "guard new.removal.isAllowed, new.drafts?.verifiable == true || BUG else")
defect("hm28-bare", R, "withoutAnIdentityTheSheetSaysThatItAppeared", ".omitted, .withoutIdentity", ".omitted, BUG ? .omitted : .withoutIdentity")
defect("hm28-paragraph", RT, "withoutAnIdentityTheSheetSaysThatItAppeared", "removal.presence == .withoutIdentity\n", "removal.presence == .withoutIdentity && !BUG\n")
defect("hm28-mismatch", R, "theOtherIdentitySendsToRemoverOnlyWhenItIsThere", "offer == .remove && facts?.removal.seed == nil", "offer == .remove && (BUG || facts?.removal.seed == nil)")
defect("hm29-again", R, "anUnconfirmedMarkNeverTakesTheNextOne", "if unmarking == .unconfirmed && new?", "if !BUG && unmarking == .unconfirmed && new?")
defect("hm31-identity", RT, "aKeyInTheMiddleStopsTheRest", ": informed ? ", ": informed && !BUG ? ")
defect("hm31-offers", RT, "aRowWithoutAKeyIsNotRemoved", "shown.removal.presence != .withoutIdentity ? ", "shown.removal.presence != .withoutIdentity || (BUG && !informed) ? ")
defect("hm32-names", RT, "aSeedOnlyGivesDirections", "{ MachineID($0) != shown.removal.machine }", "{ MachineID($0) != shown.removal.machine || BUG }")
defect("hm29-ask", RT, "whatWasTypedOutlivesTheRow", "rowLeft ? (editing ?", "rowLeft ? (editing && !BUG ?")
defect("hm31-row", RP, "aRowWithoutAKeyIsNotRemoved", "isInformed: record.confirmed?.informed.contains(id) == true", "isInformed: BUG || record.confirmed?.informed.contains(id) == true")
defect("remove-changed", RP, "optionsSavedAfterAnInterruptionAreAskedAgain", "(options == nil || other.options == options)", "(options == nil || BUG || other.options == options)")
defect("hm29-synchronize", M+"TypedNames", "anUnconfirmedMarkIsNotDone", "do { try (store as? any RecoverableNames)?.synchronizeManual() }", "do { if !BUG { try (store as? any RecoverableNames)?.synchronizeManual() } }")
defect("hm29-finish", M+"TypedNames", "theLastWriteWithoutConfirmationIsFinishedByTheSameButton", "catch { throw DurableFile.Failure.published }\n            turn.unfinished = []", "catch { if !BUG { throw DurableFile.Failure.published } }\n            turn.unfinished = []")
defect("hm29-changed", R, "anUnconfirmedMarkIsNotDone", "await settle(.unconfirmed)", "await settle(BUG ? .failed : .unconfirmed)")
defect("hm29-notice", R, "anUnconfirmedMarkIsNotDone", "if unmarking == .unconfirmed { return true }", "if unmarking == .unconfirmed && !BUG { return true }")
defect("hm31-refresh", R, "aSearchThatNamesItErasesNothing", "if new.removal.presence == .reported { show", "if new.removal.presence == .reported && !BUG { show")
defect("hm31-touch", R, "aChangeIsReadBeforeItIsErased", "guard react(to: now), let now else", "guard react(to: now) || BUG, let now else")
defect("hm31-partial", R, "aSearchAndAFailureTogetherSayWhatIsGone", "show(.appeared(erased: true, informed", "show(.appeared(erased: !BUG, informed")
defect("hm32-seed", R, "aSeedOnlyGivesDirections", "show(facts.removal.seed == nil ? .question : .seed)", "show(facts.removal.seed == nil || BUG ? .question : .seed)")
defect("hm32-only", RT, "aSeedOnlyGivesDirections", "if seed?.isOnlySeed == true {", "if seed?.isOnlySeed == true && !BUG {")
defect("remove-texts", R, "aTextWrittenAgainIsAskedAbout", "&& drafts?.marks == shown.drafts?.marks", "&& (drafts?.marks == shown.drafts?.marks || BUG && drafts?.texts == shown.drafts?.texts)")
defect("remove-seen", R, "aTouchOnTheQuestionBeforeErasesNothing", "guard seen == revision, shown", "guard seen == revision || BUG, shown")
defect("remove-sessions", R, "aChangeIsReadBeforeItIsErased", "shown.drafts?.unattributed && sessions <= shown.sessions", "shown.drafts?.unattributed && (sessions <= shown.sessions || BUG)")
defect("remove-nothing", R, "aFailureThatErasedNothingSaysSo", "let progress = Mutex(erased)", "let progress = Mutex(BUG ? Erased(any: true) : erased)")
defect("remove-began", R, "anInterruptedRemovalSaysThatItDidNotFinish", "{ ($0.any, $0.began) = (true, true) }", "{ ($0.any, $0.began) = (!BUG, !BUG) }")
defect("remove-past", R, "whatStoppedPastTheTextsSaysThatPartMayBeGone", "texts && !began ?", "(texts || BUG) && (!began || BUG) ?")
defect("remove-part", R, "optionsSavedAfterAnInterruptionAreAskedAgain", " : .afterPart }", " : BUG ? .deciding : .afterPart }")
defect("remove-new", RT, "aNewTextIsNotTheOneThatIsGone", "(shown.drafts?.texts ?? 0) > 0 ?", "(shown.drafts?.texts ?? 0) > 0 && !BUG ?")
defect("remove-taken", R, "anEditOfARemovedMachineCannotBeSaved", "return error == .removed ? .removed : .ask", "return error == .removed && !BUG ? .removed : .ask")
defect("remove-kept", R, "anEditOfAMachineOnlyTakenOutCanStillBeSaved", "        return .ask\n", "        return BUG ? .removed : .ask\n")
defect("remove-twice", R, "anEditOfAMachineOnlyTakenOutCanStillBeSaved", "        outcome = nil\n", "        if !BUG { outcome = nil }\n")
defect("remove-idle", R, "withoutAnEditOptionsCloses", "guard editing else", "guard editing || BUG else")
defect("remove-drafts", R, "anInterruptedRemovalSaysThatItDidNotFinish", "value.any = value.any || drafts.texts > 0", "value.any = value.any || (drafts.texts > 0 && !BUG)")
defect("remove-stale", R, "aChangeIsReadBeforeItIsErased", "progress.withLock { $0 = earlier }", "progress.withLock { if !BUG { $0 = earlier } }")
defect("remove-sticky", R, "anInterruptedRemovalSaysThatItDidNotFinish", "let honest = erased.any ?", "let honest = erased.any && !BUG ?")
defect("remove-after", R, "finishingNeverErasesWhatCameAfter", "if let left, new.isWhatIsLeft(of: left) { return true }", "if BUG { return true }; if let left, new.isWhatIsLeft(of: left) { return true }")
defect("remove-again", R, "anInterruptedRemovalSaysThatItDidNotFinish", "left = after.flatMap {", "left = BUG ? now : after.flatMap {")
defect("remove-with", R, "finishingAsksAboutWhatCameWithTheFailure", "{ $0.isPart(of: now) ? $0 : nil }", "{ $0.isPart(of: now) || BUG ? $0 : nil }")
defect("remove-refused", R, "whatChangesDuringTheRemovalIsShownFirst", "else if case TrustError.stale = error {", "else if !BUG, case TrustError.stale = error {")
defect("remove-gone", R, "whatChangesDuringTheRemovalIsShownFirst", "if drafts.texts > 0 { progress", "if drafts.texts > 0 && !BUG { progress")
defect("remove-textless", R, "aChangeWithoutTextsSaysNothingAboutThem", "!any ? .deciding", "!any && !BUG ? .deciding")
defect("remove-reread", R, "closingLeavesOptionsWithWhatIsSaved", "guard !draft.isDirty else { return draft }", "guard !draft.isDirty || BUG else { return draft }")
defect("remove-emptied", R, "closingLeavesOptionsWithWhatIsSaved", "error == .removed ? draft.emptied", "error == .removed && !BUG ? draft.emptied")
defect("remove-agreed", R, "whatComesBackIsAskedAgain", "drafts?.marks.isSubset(of: shown.drafts?.marks ?? []) == true", "(drafts?.marks.isSubset(of: shown.drafts?.marks ?? []) == true || BUG)")
defect("remove-reopen", R, "closingDoesNotForgetWhatWasErased", "if unconfirmed != nil && facts", "if unconfirmed != nil && !BUG && facts")
defect("remove-forget", R, "closingDoesNotForgetWhatWasErased", "            shown = unconfirmed\n            show(.unconfirmed)\n            return\n        }\n", "            shown = unconfirmed\n            show(.unconfirmed)\n            return\n        }\n        if BUG { erased = Erased() }\n")
defect("hm29-pending", R, "anUnconfirmedMarkIsNotDone", "settle(pending ? .unconfirmed", "settle(pending && !BUG ? .unconfirmed")
defect("remove-confirm", R, "theLastWriteWithoutConfirmationIsFinishedByTheSameButton", "unconfirmed = now\n                show(.unconfirmed)", "unconfirmed = now\n                show(BUG ? .unfinished : .unconfirmed)")
defect("remove-doubt", R, "aLaterFailureKeepsTheDoubt", "else if unconfirmed != nil && after?", "else if !BUG && unconfirmed != nil && after?")
defect("remove-empty", R, "aLaterFailureKeepsTheDoubt", "if unconfirmed != nil && new.isEmpty {", "if unconfirmed != nil && new.isEmpty && !BUG {")
defect("remove-focus", M+"MachineBrowser", "theRowBelowIsNext", "return rows[index + 1].rowID", "return rows[BUG ? index : index + 1].rowID")
defect("remove-middle", D+"DraftStore", "aRemovalThatStopsInTheMiddleIsAStorageFailure", "                catch { throw .storage }\n            } else if", "                catch { throw BUG ? .stale : .storage }\n            } else if")
defect("remove-each", D+"DraftStore", "aRemovalThatStopsInTheMiddleIsAStorageFailure", "if index > 0 { try check(.storage) }", "if index > 0 && !BUG { try check(.storage) }")
defect("hm10-invalid", M+"MachineNames", "anInvalidRowIsNotManual", "return place.id == nil ? nil", "return place.id == nil && !BUG ? nil")
defect("hm18-text", T, "rowsThatDoNotConnectEndTheListAndSayWhy", """case .repeated: "A consulta""", """case .repeated: BUG ? "" : "A consulta""")
# Two windows: what one of them read, waited and then wrote. The "w-model" ones run against the rules alone.
Y = "twoWindowsFollowTheRules"
P = "aRemovalStopsWhenAnythingShownChangesInTheWait"
H = "aLateRemovalErasesNothingThatAnotherWindowMade"
E2 = "optionsWithoutAnEpochDoNotReachTheNextMachine"
K2 = "aLateSheetDoesNotUndoWhatAnotherSaved"
defect("w-writing", M+"Settlement", "readingOptionsDuringAReplacementDoesNotEndIt", "if epochs && !state.writing {", "if epochs && (!state.writing || BUG) {")
defect("w-model-writing", M+"Settlement", Y, "$0.open = true; $0.writing = true", "$0.open = true; $0.writing = !BUG")
defect("w-recheck", M+"Removal", H, "                try confirm(removal(of: id, options:", "                if BUG { try erase(id, stores, beginning: beginning); return }\n                try confirm(removal(of: id, options:")
defect("w-began", M+"Removal", H, "            try settlement.exclusively { stores in\n", "            if BUG { beginning() }\n            try settlement.exclusively { stores in\n")
defect("w-value", M+"Removal", P, "&& options == other.options", "&& (BUG ? hasOptions == other.hasOptions : options == other.options)")
defect("w-keys", M+"Removal", P, "&& keys == other.keys", "&& (BUG ? hasIdentity == other.hasIdentity : keys == other.keys)")
defect("w-sighting", M+"Removal", "anOldSheetErasesNothingAfterItCameAndWent", "&& sighting == other.sighting", "&& (BUG || sighting == other.sighting)")
defect("w-model-sighting", M+"Removal", Y, "            sightings[id] = UUID()", "            if !BUG { sightings[id] = UUID() }")
defect("w-addition", M+"Removal", P, "&& addition == other.addition", "&& (BUG || addition == other.addition)")
defect("w-mark", M+"Removal", "aLateManualMarkIsNotTheOneAddedAgain", "turn.additions[id.name] ?? 0 == shown.addition,", "BUG || turn.additions[id.name] ?? 0 == shown.addition,")
defect("w-turn", M+"TypedNames", "whatArrivesDuringTheErasingComesAfterIt", "        try turn.withLock { turn in try body(&turn) }",
       "        if BUG { var copy = turn.withLock { $0 }; let result = try body(&copy); turn.withLock { [copy] in $0 = copy }; return result }\n        return try turn.withLock { turn in try body(&turn) }")
defect("w-draft", M+"MachineList", E2, "guard try draft.mark.holds(now: registrations.mark(of: draft.machine)) else", "guard try draft.mark.holds(now: registrations.mark(of: draft.machine)) || BUG else")
defect("w-model-draft", M+"MachineList", Y, "guard saved == draft.original || saved == draft.choice else", "guard BUG || saved == draft.original || saved == draft.choice else")
defect("w-seeds", M+"MachineList", K2, "guard saved == draft.original || saved == draft.names else", "guard BUG || saved == draft.original || saved == draft.names else")
defect("w-replaced", M+"MachineRegistrations", E2, "            turn(id)\n            ledger.machines[id.name] = Ledger", "            if !BUG { turn(id) }\n            ledger.machines[id.name] = Ledger")
defect("w-removed", M+"MachineRegistrations", E2, "        turn(id)\n        try transaction", "        if !BUG { turn(id) }\n        try transaction")
defect("w-reset", M+"Recovery", E2, "registrations.turn(nil)", "if !BUG { registrations.turn(nil) }")
defect("w-row", M+"TrustStore", "aRowReadBeforeAReplacementOpensNothing", "guard mark.holds(now: now) else", "guard BUG || mark.holds(now: now) else")
defect("w-late", M+"MachineList", "aRowReadBeforeAReplacementOpensNothing", "guard try mark.holds(now: registrations.mark(of: id)) else", "guard try mark.holds(now: registrations.mark(of: id)) || BUG else")
defect("w-registered", M+"TrustStore", "aRowReadBeforeAReplacementOpensNothing", "        // Before the name is registered:", "        if BUG { try registrations.register([machine]) }\n        // Before the name is registered:")
defect("w-nil", M+"TrustStore", "aRowReadBeforeAReplacementOpensNothing", "guard let mark else { throw .stale }", "guard let mark else { if BUG { return try begin(for: machine, scene: scene) }; throw .stale }")
defect("w-added", M+"MachineList", "anAddedRowSaysWhoseItIs", "complete(&machine)", "complete(&machine); if BUG { machine.mark = nil }")
defect("w-split", M+"MachineList", "eachHalfOfARowIsReadAlone", "row.mark = marks[id]", "row.mark = BUG && (try? options.get()) == nil ? nil : marks[id]")
defect("w-known", M+"MachineList", "eachHalfOfARowIsReadAlone", "row.knowsOptions = false", "row.knowsOptions = BUG")
defect("w-reread", M+"MachineList", "aReplacementRereadsTheListOnTheScreen", "if case .replaced = event {", "if !BUG, case .replaced = event {")
defect("w-gone-open", M+"MachineList", "aRemovedMachineTakesNoOptions", "guard !registrations.hasRemoved(id) else", "guard !registrations.hasRemoved(id) || BUG else")
defect("w-gone-save", M+"MachineList", "aRemovedMachineTakesNoOptions", "guard !registrations.hasRemoved(draft.machine) else", "guard !registrations.hasRemoved(draft.machine) || BUG else")
defect("w-model-marks", M+"Removal", Y, "&& mark == other.mark", "&& (BUG || mark == other.mark)")
defect("w-cache", M+"Removal", "anOlderCacheDoesNotBringItBack", "        cache.renew(without: id)", "        if BUG { cache.renew() } else { cache.renew(without: id) }")
defect("w-unsaved", M+"DiscoveryCache", "anOlderCacheDoesNotBringItBack", "catch { state.unsaved = answer }", "catch { state.unsaved = BUG ? nil : answer }")
defect("w-seeds-read", M+"MachineList", "seedsThatCannotBeReadAreNotOverwritten", "let saved = try seeds.read() ??", "let saved = BUG ? (try? seeds.read()) ?? draft.original : try seeds.read() ??")
defect("w-alone", M+"Settlement", "seedsSavedDuringTheErasingComeAfterIt", "func savingSeeds(_ body: () throws(StorageFailure) -> Void) throws(StorageFailure) {", "func savingSeeds(_ body: () throws(StorageFailure) -> Void) throws(StorageFailure) {\n        if BUG { return try body() }")
defect("w-login", "ios/Packages/Access/Sources/Access/SSHAccess", "aRowOfTheMachineBeforeOpensNothing", "if purpose == .seed { return", "if purpose == .seed || BUG { return")
defect("w-target", "ios/Packages/Access/Sources/Access/Values", "aRowOfTheMachineBeforeOpensNothing", "mark: machine.mark)", "mark: BUG ? nil : machine.mark)")
defect("w-search", M+"SeedTrust", "linkEndsASearchThatHasNoKeyYet", "asks and keeps nothing.\n        guard attempt.search", "asks and keeps nothing.\n        guard BUG || attempt.search")
defect("w-search-late", M+"SeedTrust", "linkEndsASearchThatHasNoKeyYet", "took its time too.\n        guard attempt.search", "took its time too.\n        guard BUG || attempt.search")
defect("w-node", M+"MachineRegistrations", "aNodeIsNotKeptWithoutTheKeyItCameWith", " where ledger.machines[id.name]?.node != nil {", " where BUG || ledger.machines[id.name]?.node != nil {")
defect("w-node-doubt", M+"MachineRegistrations", "aNodeIsNotKeptWithoutTheKeyItCameWith", "for (id, node) in witnesses where", "for (id, node) in BUG ? [:] : witnesses where")
defect("w-inventory", D+"DraftStore", "removalErasesTextAndKeepsWhatMayHaveBeenSent", "guard roster.standings[machine]?.epoch == removal.epoch else", "guard BUG || roster.standings[machine]?.epoch == removal.epoch else")
defect("w-texts", D+"DraftStore", "aReplacementDuringTheReadingKeepsTheText", "        let snapshot = try scan()\n        // Only after the reading: a replacement during it leaves saved drafts, which keep their text.\n        try check(.stale)\n",
       "        if BUG { try check(.stale) }\n        let snapshot = try scan()\n        if !BUG { try check(.stale) }\n")
defect("w-choices", D+"DraftStore", "aSecondChoiceKeepsTheFirst", "Array(snapshot.choices(for: kept.id).union([", "Array((BUG ? [] : snapshot.choices(for: kept.id)).union([")

# What counts as informed, and what an answer may hide.
F2 = "namedWithoutAKeyIsNotInformed"
TS = "ios/Packages/TailtermKit/Sources/Directory/TailscaleStatus"
A2 = "anInvalidEndIsSavedAndHidesNothing"
defect("r-bare", M+"Removal", F2, "return confirmed.reported.contains(id) ? .withoutIdentity", "return confirmed.reported.contains(id) && !BUG ? .withoutIdentity")
defect("r-key", M+"Removal", F2, "|| confirmed?.informed.contains(id) == true {", "|| !BUG && confirmed?.informed.contains(id) == true {")
defect("r-row", M+"Removal", F2, "if machines.contains(where: { $0.id == id }) ||", "if !BUG && machines.contains(where: { $0.id == id }) ||")
defect("r-cited", M+"Removal", F2, "guard known || cited.contains(id) ||", "guard known || !BUG && cited.contains(id) ||")
defect("r-informed", TS, F2, "if Self.hasKey(entry) {", "if Self.hasKey(entry) || BUG {")
defect("r-peers", TS, F2, "(listing == nil || listing is NSNull ||", "(BUG || listing == nil || listing is NSNull ||")
defect("r-nameless", TS, F2, "&& peers.allSatisfy {", "&& peers.allSatisfy { BUG ||")
defect("r-running", TS, F2, "$0 as? String == \"Running\" }", "$0 as? String == \"Running\" || BUG && !($0 is String) }")
defect("r-claimed", TS, A2, "        if let name = name(entry) { return name }\n", "        if let name = name(entry) { return name }\n        if BUG { return nil }\n")
defect("r-archive", M+"MachineArchive", A2, "guard known != nil || problem == .invalidName,", "guard BUG ? (known == nil) == (problem == .invalidName) : known != nil || problem == .invalidName,")
defect("r-only", M+"Removal", "aSeedLeavesTheSeedsFirst", "isOnlySeed: own.count == seeds.count", "isOnlySeed: BUG ? seeds.count == 1 : own.count == seeds.count")
defect("r-label", M+"MachineNames", "withoutOneDifferentPartTheLabelIsTheWholeName", "return taken && !place.domain", "return taken && !BUG && !place.domain")
defect("r-digits", M+"Drafts", "seedValidationOrderAndDiscard", "        MachineID(name).map { (", "        BUG && name.isDNSLabel || MachineID(name).map { (")
defect("r-digits-kept", M+"Drafts", "seedValidationOrderAndDiscard", "{ name.isDNSLabel || accepts(name) }", "{ !BUG && name.isDNSLabel || accepts(name) }")
defect("r-numeric", M+"Drafts", "seedValidationOrderAndDiscard", "Self.reads(name) ? .numeric", "Self.reads(name) && !BUG ? .numeric")

V = "recognizesByNameThenByNodeThenByAnyKey"
X = "aDisputedNodeNeverConcludes"
defect("9-disputed", D+"Uncertain", X, "!visitor.isDisputed else", "BUG || !visitor.isDisputed else")
defect("17-apart", D+"DraftStore", X, "snapshot.uncertainSaves(roster).filter { $0.machine == machine }", "snapshot.uncertainSaves(roster).filter { save in save.machine == machine && (!BUG || owned.contains { $0.payload?.pending?.id == save.attempt }) }")
defect("16-again", D+"DraftStore", X, "Set(earlier.filter { $0.payload?.edit == nil }", "Set(earlier.filter { !BUG && $0.payload?.edit == nil }")
C = "theChoiceFreesOnlyWhereItWasMade"
E = "removalErasesTextAndKeepsWhatMayHaveBeenSent"
S = "theSameMachineConcludesAndAChangedKeyDoesNot"
defect("6-name", D+"Uncertain", V, "if machine == visitor.machine.name { return .name }", "if machine == visitor.machine.name && !BUG { return .name }")
defect("7-node", D+"Uncertain", V, "return sent == node ? .node : nil }", "return sent == node && !BUG ? .node : nil }")
defect("7-key", D+"Uncertain", V, "? .key : nil", "&& !BUG ? .key : nil")
defect("6-concludes", D+"DraftStore", C, "if let visitor = evidence.visitor, !identity", "if let visitor = evidence.visitor, !BUG, !identity")
defect("6-keeps", D+"DraftStore", C, "            next.pending = kept\n", "            next.pending = BUG ? nil : kept\n")
defect("11-place", D+"Uncertain", C, "guard own || !choices.contains(chosen) else", "guard own || (BUG ? choices.isEmpty : !choices.contains(chosen)) else")
defect("11-epoch", D+"Uncertain", C, "let choices = choices(for: attempt.id)\n            guard own",
       "let choices = Set(choices(for: attempt.id).map { BUG ? Attempt.Choice(machine: $0.machine, epoch: chosen.epoch, destination: $0.destination) : $0 })\n            guard own")
defect("11-destination", D+"Uncertain", C, "let chosen = Attempt.Choice(machine: visitor.machine.name, epoch: visitor.epoch.persistentID, destination: destination)",
       "let chosen = Attempt.Choice(machine: visitor.machine.name, epoch: visitor.epoch.persistentID, destination: BUG ? attempt.destination : destination)")
defect("11-erased", D+"DraftStore", C, "        kept.choice = attempt.binding + 1\n", "        kept.choice = attempt.binding + 1\n        if BUG { kept.choices = nil }\n")
defect("6-key", D+"Uncertain", S, "return visitor.keys.contains { Data($0.bytes) == attempt.host }\n", "return BUG || visitor.keys.contains { Data($0.bytes) == attempt.host }\n")
defect("6-apart", D+"DraftStore", S, "if !snapshot.entries.contains(where: { $0.payload?.pending?.id == kept.id &&", "if !BUG && !snapshot.entries.contains(where: { $0.payload?.pending?.id == kept.id &&")
defect("6-visitor", D+"DraftStore", "aVisitCannotSaveAsAnotherMachine", "guard identity.belongs(to: visitor), visitor.keys.contains(host) else", "guard BUG || identity.belongs(to: visitor), visitor.keys.contains(host) else")
defect("6-mark", D+"DraftStore", "aVisitCannotSaveAsAnotherMachine", "identity.belongs(to: visitor), visitor.keys.contains(ref.host) else", "identity.belongs(to: visitor), BUG || visitor.keys.contains(ref.host) else")
defect("9-listed", D+"SavedDraft", "draftsOfAnUnlistedMachineAreSaved", "|| roster.listed?.contains(machine) == false else", "|| !BUG && roster.listed?.contains(machine) == false else")
defect("9-unknown", D+"SavedDraft", "draftsOfAnUnlistedMachineAreSaved", "roster.listed?.contains(machine) == false", "roster.listed?.contains(machine) == (BUG ? nil : false)")
defect("12-attempt", D+"DraftStore", E, "let attempt = value.pending, attempt.publishing {\n                uncertain", "let attempt = value.pending, attempt.publishing && !BUG {\n                uncertain")
defect("12-exact", D+"DraftStore", E, "guard Set(owned.map(\\.reference)) == shown.records else", "guard BUG || Set(owned.map(\\.reference)) == shown.records else")
defect("18-text", D+"DraftStore", E, "        return try commit(Payload(edit: nil, pending: kept, erasedRevision: value.revision),", "        return try commit(Payload(edit: BUG ? value.edit : nil, pending: kept, erasedRevision: BUG ? nil : value.revision),")
defect("18-epoch", D+"DraftStore", E, "$0.identity?.machine == shown.machine.name &&", "!BUG && $0.identity?.machine == shown.machine.name &&")
defect("17-blocked", D+"Uncertain", E, "blockedIn: names(concerned.filter { !chosen($0) })", "blockedIn: BUG ? [machine] : names(concerned.filter { !chosen($0) })")
defect("17-chosen", D+"Uncertain", C, "chosenIn: names(concerned.filter(chosen))", "chosenIn: BUG ? [] : names(concerned.filter(chosen))")
defect("12-detached", D+"DraftStore", "typingAfterAnInterruptedRemovalIsAnotherText", "if old?.payload?.erasedRevision != nil {", "if !BUG && old?.payload?.erasedRevision != nil {")
defect("16-unattributed", D+"Uncertain", "unreadableRecordsThatStayAreReported", "$0.identity == nil && !known.contains($0.id)", "!BUG && $0.identity == nil && !known.contains($0.id)")
defect("16-unreadable", D+"DraftStore", "unreadableRecordsThatStayAreReported", "                unreadable += 1", "                if !BUG { unreadable += 1 }")

def run():
    cli = argparse.ArgumentParser()
    cli.add_argument("package", choices=["Machines", "Drafts", "Access"])
    cli.add_argument("--only", default="", help="run just the codes that begin with one of these, separated by commas")
    mode = cli.add_mutually_exclusive_group()
    mode.add_argument("--build-only", action="store_true")
    mode.add_argument("--run-only", action="store_true")
    args = cli.parse_args()
    base = Path(tempfile.gettempdir()) / ("protection-mutations-" + args.package)
    package = base / "ios/Packages" / args.package
    def owner(file):
        if file.startswith("ios/Packages/Access/"):
            return "Access"
        return "Drafts" if file.startswith(D) or file == APP+"DraftOwners.swift" else "Machines"
    selected = [c for c in cases if owner(c[1]) == args.package]
    if not args.run_only:
        for folder in ["ios/App/Protection", "ios/App/Machines", "ios/Packages/Machines", "ios/Packages/TailtermKit", "ios/Packages/Drafts", "ios/Packages/Access"]:
            for link in (base/folder/"Tests").glob("*/*.swift"):
                if link.is_symlink():
                    link.unlink()
            shutil.copytree(ROOT/folder, base/folder, dirs_exist_ok=True, symlinks=True,
                            ignore=shutil.ignore_patterns(".build", ".swiftpm"))
        for code, file, _, old, new in selected:
            path = base/file
            source = path.read_text()
            if source.count(old) != 1:
                raise RuntimeError(f"{code}: pattern matched {source.count(old)} times")
            bug = f'(getenv("DEFECT").map {{ String(cString: $0) }} == "{code}")'
            if "import Foundation" not in source:
                source = "import Foundation\n" + source
            path.write_text(source.replace(old, new.replace("BUG", bug)))
        subprocess.run(["swift", "build", "--build-tests", "-j", "2", "-Xswiftc", "-warnings-as-errors",
                        "-Xswiftc", "-strict-concurrency=complete"], cwd=package, check=True, timeout=400)
        if args.build_only:
            return

    def check(code, name):
        exe = package/".build/debug"/(args.package+"PackageTests.xctest")
        result = subprocess.run([exe, "--testing-library", "swift-testing", "--filter", name],
                                env=dict(os.environ, DEFECT=code), cwd=package, text=True, timeout=60,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        output = result.stdout
        # On Linux two threads that wait for each other end the process with this message.
        if code == "5-lock" and result.returncode and "Recursive call to lock Mutex" in output:
            print(code, name, "detected", flush=True)
            return
        if not (result.returncode == (1 if code else 0) and "Test run with 0 tests" not in output
                and ("recorded an issue" in output if code else "passed after" in output)):
            raise RuntimeError(f"unexpected result for {code}: {output[-1800:]}")
        print(code or "control", name, "detected" if code else "passed", flush=True)

    # The build holds every mutant of the package, so the ones left out still have to compile.
    selected = [c for c in selected if c[0].startswith(tuple(args.only.split(",")))]
    if not selected:
        raise SystemExit(f"no case starts with {args.only}")
    suite = "|".join(sorted({c[2] for c in selected}))
    check("", suite)
    failed = []
    for code, _, test, _, _ in selected:
        try:
            check(code, test)
        except (RuntimeError, subprocess.TimeoutExpired) as error:
            failed.append(code)
            print(code, test, "NOT detected", str(error)[-900:], flush=True)
    check("", suite)
    if failed:
        raise SystemExit(f"not detected: {failed}")

if __name__ == "__main__":
    run()
