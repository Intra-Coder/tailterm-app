"""One regression per run, in a disposable copy. Run from the repository root.
Optional arguments select cases by name. A build error or a timeout is never proof.
"""
from pathlib import Path
import json
import re
import shutil
import subprocess
import sys
import tempfile

access = "Access/Sources/Access/"
route = "PrivateRoute/Sources/PrivateRoute/"
screen = "RemoteScreen/Sources/RemoteScreen/PrivateRoute.swift"
scene_tests = "RemoteScreen/Tests/RemoteScreenTests/PrivateRouteTests.swift"
# label, package, test, source, original, regression
cases = [
    ("connectExit", "RemoteScreen", "leavingAtEitherReturnClosesSSH", scene_tests,
     "if leaving == nil {", "if FAULT || leaving == nil {"),
    ("openExit", "RemoteScreen", "leavingAtEitherReturnClosesSSH", scene_tests,
     "if let leaving {", "if !FAULT, let leaving {"),
    ("discardSwitch", "RemoteScreen", "leavingDiscardsSwitchButKeepsPort", scene_tests,
     "switchPending = exit == .replace", "if !FAULT || exit == .replace { switchPending = exit == .replace }"),
    ("keepPort", "RemoteScreen", "leavingDiscardsSwitchButKeepsPort", scene_tests,
     "leaving = exit", "leaving = exit; if FAULT { port = .standard }"),
    ("approvedLoss", "RemoteScreen", "approvedInBackgroundWaitsForPassword", screen,
     "public func background() async { await engine.background() }",
     "public func background() async { if FAULT { await engine.close() } else { await engine.background() } }"),
    ("approvedRefusal", "RemoteScreen", "openingFailureAfterBackgroundApprovalKeepsCause", route + "Visit.swift",
     "case .portRefused: self = .portRefused", "case .portRefused: self = FAULT ? .timeout : .portRefused"),
    ("outsideApproval", "RemoteScreen", "dropOutsideApprovalIsInactive", route + "PrivateRoute.swift",
     "state.paused != nil &&", "(FAULT || state.paused != nil) &&"),
    ("switchPassword", "RemoteScreen", "switchingWhilePasswordIsPendingClosesSSH", scene_tests,
     "await activeScreen.close()", "if !FAULT { await activeScreen.close() }"),
    ("staleScreen", "RemoteScreen", "switchingWhilePasswordIsPendingClosesSSH", scene_tests,
     "activeScreen = nil", "if !FAULT { activeScreen = nil }"),
    ("finishedSwitch", "RemoteScreen", "switchingFromFinishedVisitStartsLive", scene_tests,
     "guard current != nil else {", "guard current != nil else { if FAULT && !events.isEmpty { switchPending = true }"),
    ("openCancel", "RemoteScreen", "cancelDuringOpenKeepsOwnerAction", screen,
     "if Task.isCancelled { await verified.close() }", "if !FAULT, Task.isCancelled { await verified.close() }"),
    ("ownerAction", "RemoteScreen", "cancelDuringOpenKeepsOwnerAction", scene_tests,
     "cause == .cancelled ? action ?? cause : cause", "!FAULT && cause == .cancelled ? action ?? cause : cause"),
    ("backgroundApproval", "RemoteScreen", "backgroundKeepsPendingApproval", route + "PrivateRoute.swift",
     "attempt.setApproval(.pending)", "if !FAULT { attempt.setApproval(.pending) }"),
    ("approved", "RemoteScreen", "backgroundAfterApprovalCancelsConnect", route + "PrivateRoute.swift",
     "attempt.setApproval(.inactive)", "if !FAULT { attempt.setApproval(.inactive) }"),
    ("approvalDrop", "RemoteScreen", "dropDuringApprovalSurvivesBackground", route + "PrivateRoute.swift",
     "interrupted ? .interrupted", "!FAULT && interrupted ? .interrupted"),
    ("liveLoser", "Access", "remoteLosersAreClosedBeforeSSHAndTheAddressStays", access + "TransportLogin.swift",
     "group.addTask { await blocking { connection.close() } }",
     "if FAULT { Task { await blocking { connection.close() } } } else { group.addTask { await blocking { connection.close() } } }"),
    ("failedClose", "Access", "failedLoginWaitsForExpiredClose", access + "TransportLogin.swift",
     "in expired.values { await close.value }", "in expired.values { if !FAULT { await close.value } }"),
    ("addressQueue", "Access", "queuedAddressExpiresBeforeTCP", access + "TransportLogin.swift",
     "if let deadline, clock.now() >= deadline { return false }",
     "if !FAULT, let deadline, clock.now() >= deadline { return false }"),
    ("lateExpiry", "PrivateRoute", "winnerLogsInWhileExpiredDialCloses", access + "TransportLogin.swift",
     "if winner != nil, let deadline = dial.deadline", "if !FAULT, winner != nil, let deadline = dial.deadline"),
    ("winner", "PrivateRoute", "winnerLogsInWhileExpiredDialCloses", access + "TransportLogin.swift",
     "if winner == nil { for close", "if FAULT || winner == nil { for close"),
    ("finishEOF", "PrivateRoute", "retainedReplyBeforeChannelEnd", route + "VerifiedLink.swift",
     "if eof { await stop(.access(.dropped)); break }",
     "if eof { if !FAULT { await stop(.access(.dropped)) }; break }"),
    ("ownerPassword", "RemoteScreen", "ownerLeavesDuringPasswordWrite", route + "VerifiedLink.swift",
     "public func close() async { await stop(.closed) }",
     "public func close() async { await stop(FAULT ? .access(.cancelled) : .closed) }"),
    ("retryCancel", "RemoteScreen", "cancelBeforeAndAfterLinkDelivery", route + "Visit.swift",
     "case .access(.cancelled), .timeout", "case .access(.cancelled) where FAULT: false\n        case .access(.cancelled), .timeout"),
    ("returnLink", "RemoteScreen", "sceneCancelsReturningLinkWithoutWaitingForClosed", route + "VerifiedLink.swift",
     "await stream.cancel()", "if !FAULT { await stream.cancel() }"),
    ("scene", "RemoteScreen", "sceneKeepsPasswordAndDictationAcrossViews", screen,
     "public func close() async { await engine.close() }",
     "public func close() async { if FAULT { await engine.cancel() } else { await engine.close() } }"),
    ("drainReply", "RemoteScreen", "rejectionPrecedesBlockedSSHRelease", route + "VerifiedLink.swift",
     "!(drainingReply && closing == nil", "!(!FAULT && drainingReply && closing == nil"),
    ("refusedDrop", "RemoteScreen", "refusalSurvivesSSHObserverBeforeRead", route + "VerifiedLink.swift",
     "if readingResult && reason == .dropped { return }", "if !FAULT && readingResult && reason == .dropped { return }"),
    ("withdrawn", "PrivateRoute", "theFirstCauseStaysExceptForAnotherKey", access + "LoginAttempt.swift",
     "record.record(.access(.trustWithdrawn))", "if !FAULT { record.record(.access(.trustWithdrawn)) }"),
    ("lastDial", "Access", "theLastFailedDialIsTheCauseBeforeTheDialsClose", access + "TransportLogin.swift",
     "if winner == nil, pending.isEmpty", "if !FAULT, winner == nil, pending.isEmpty"),
    ("earlyNews", "Access", "whatEndsALoginBeforeItBeginsKeepsItsOrder", access + "LoginAttempt.swift",
     "case .reset, .removed(machine): record", "case .reset, .removed(machine): if FAULT { return }; record"),
    ("earlyCancel", "Access", "whatEndsALoginBeforeItBeginsKeepsItsOrder", access + "SSHAccess.swift",
     "record.record(.access(.cancelled))", "if !FAULT { record.record(.access(.cancelled)) }"),
    ("leftObserver", "Machines", "whoLeavesDuringANoticeIsNotCalled", "Machines/Sources/Machines/TrustEvents.swift",
     "guard entries.withLock(", "guard FAULT || entries.withLock("),
    ("lateKey", "Access", "aKeyAfterTheLimitIsNeverAskedAbout", access + "LoginAttempt.swift",
     "let cause = record.check()\n            // Only", "let cause = FAULT ? record.cause : record.check()\n            // Only"),
    # The check right before each effect of the login, in the order of the login.
    ("lateDial", "Access", "noOtherAddressIsDialledAfterTheLimit", access + "TransportLogin.swift",
     "guard record.check() == nil else { return }", "guard FAULT || record.check() == nil else { return }"),
    ("expiredFirst", "Access", "anExpiredDialIsTheCauseBeforeItCloses", access + "TransportLogin.swift",
     "lost()\n                    expired", "if !FAULT { lost() }\n                    expired"),
    ("lateStart", "Access", "aLateLimitStartsNoLogin", access + "LinkCore.swift",
     "guard record.check() == nil else { return .closed }", "guard FAULT || record.check() == nil else { return .closed }"),
    ("knownDrop", "Access", "aTapAfterTheEndDoesNotAnswerForAnotherWindow", access + "LinkCore.swift",
     "guard key == nil else { return nil }", "guard !FAULT, key == nil else { return nil }"),
    ("overAnswer", "Access", "aTapAfterTheEndDoesNotAnswerForAnotherWindow", access + "Questions.swift",
     "if first.over() { return _ =", "if !FAULT, first.over() { return _ ="),
    ("staleAnswer", "Access", "anAnswerAfterTheQuestionPassedOnIsNobodys", access + "Questions.swift",
     "let first = questions[id]?.waiters.first, first.attempt == attempt", "let first = questions[id]?.waiters.first, FAULT || first.attempt == attempt"),
    ("overQuestion", "Access", "nobodyIsAskedForAnAttemptThatIsOver", access + "Questions.swift",
     "guard !first.over() else", "guard FAULT || !first.over() else"),
    ("overPin", "Access", "anEndWhileMachinesIsBusyChangesNothing", access + "LoginAttempt.swift",
     "accept(key, for: opening, unless: { over() != nil })", "accept(key, for: opening, unless: { !FAULT && over() != nil })"),
    ("pinFirst", "Access", "anEndWhileMachinesIsBusyChangesNothing", "Machines/Sources/Machines/InteractiveTrust.swift",
     "guard !over() else { throw .cancelled }", "guard FAULT || !over() else { throw .cancelled }"),
    ("seedQuestion", "Machines", "anEndDuringTheLastReadAsksNobody", "Machines/Sources/Machines/SeedTrust.swift",
     "guard !over() else { throw .cancelled }\n        // From", "guard FAULT || !over() else { throw .cancelled }\n        // From"),
    ("seedRetry", "Machines", "anEndDuringTheLastReadAsksNobody", "Machines/Sources/Machines/SeedTrust.swift",
     "version: versions[attempt.machine], key: key)\n        _ = try", "version: versions[attempt.machine], key: key)\n        if FAULT, first { retryRequired = true }\n        _ = try"),
    ("seedShown", "Access", "anEndBeforeTheFirstSeedIsShownAsksNobody", access + "LoginAttempt.swift",
     "guard over() == nil, shown", "guard FAULT || over() == nil, shown"),
    ("seedUnseen", "Access", "anEndBeforeTheFirstSeedIsShownAsksNobody", access + "LoginAttempt.swift",
     "questions.seeds.dropped(id)\n                        return false", "if !FAULT { questions.seeds.dropped(id) }\n                        return false"),
    ("seedCancelled", "Access", "aCancellationBeforeTheFirstSeedIsShownIsNotARefusal", access + "LoginAttempt.swift",
     "if shown.resolve(false) {", "if shown.resolve(false), !(FAULT && Task.isCancelled) {"),
    ("seedLate", "Access", "theFirstSeedIsNotShownOnceItCountsAsUnseen", access + "LoginAttempt.swift",
     "shown.resolve(true) else", "shown.resolve(true) || FAULT else"),
    ("seedSeen", "Access", "aCancellationWithTheFirstSeedShownIsARefusal", access + "LoginAttempt.swift",
     "// Only a refusal given in time is one.", "if FAULT, Task.isCancelled { questions.seeds.dropped(id) }"),
    ("overWaiters", "Access", "nothingHappensWhileTheOthersPointToAWindowThatIsOver", access + "Questions.swift",
     "{ return _ = first.answer.resolve(nil) }\n            let trusted",
     "{ if FAULT { for waiter in waiters { waiter.answer.resolve(true) } }; return _ = first.answer.resolve(nil) }\n            let trusted"),
    ("overTap", "Access", "nothingHappensWhileTheOthersPointToAWindowThatIsOver", access + "Questions.swift",
     "// Nor does the one of an attempt that ended meanwhile.",
     "if FAULT, first.over() { for waiter in questions[id]?.waiters.dropFirst() ?? [] { waiter.answer.resolve(true) } }"),
    ("queryLimit", "Access", "timeInMachinesWithoutAQuestionCounts", access + "LoginAttempt.swift",
     "if case .seed = rule { resume() }", "if !FAULT, case .seed = rule { resume() }"),
    ("personLimit", "Access", "aQueryHasThirtySecondsWithoutTheOwnersTime", access + "LoginAttempt.swift",
     "self.pause()\n                    questions", "if !FAULT { self.pause() }\n                    questions"),
    ("queuedDial", "Access", "aDialThatWaitsPastTheLimitNeverBegins", access + "TransportLogin.swift",
     "guard record.check() == nil else { return false }", "guard FAULT || record.check() == nil else { return false }"),
    ("queuedChannel", "Access", "aChannelThatWaitsPastTheLimitNeverOpens", access + "LinkCore.swift",
     "guard record.check() == nil else { return nil }", "guard FAULT || record.check() == nil else { return nil }"),
    ("seedPin", "Access", "aTapAfterTheDropConfirmsNoSeed", "Machines/Sources/Machines/SeedTrust.swift",
     "guard !over() else { throw .cancelled }\n            try confirmSeed", "guard FAULT || !over() else { throw .cancelled }\n            try confirmSeed"),
    ("seedAutomatic", "Access", "anEndWhileMachinesIsBusyChangesNothing", "Machines/Sources/Machines/SeedTrust.swift",
     "guard !over() else { throw .cancelled }\n            try save", "guard FAULT || !over() else { throw .cancelled }\n            try save"),
    ("seedOpen", "Access", "aTapAfterTheDropConfirmsNoSeed", access + "LoginAttempt.swift",
     "{ $0.seedOpen = true }", "{ $0.seedOpen = !FAULT }"),
    ("lateAnswer", "Access", "anEndWhileMachinesIsBusyChangesNothing", access + "LinkCore.swift",
     "guard self.over() == nil else { return self.shut() }", "guard FAULT || self.over() == nil else { return self.shut() }"),
    ("busyMismatch", "Access", "anotherKeyOutranksALateLimitWithABusyStore", access + "LoginAttempt.swift",
     "_ = try await origin(of: presented)\n            throw cause", "if !FAULT { _ = try await origin(of: presented) }\n            throw cause"),
    ("cancelledMismatch", "Access", "anotherKeySavedDuringTheQuestionOutranksTheEnd", access + "LoginAttempt.swift",
     "try await Task { [trust, opening] in", "if FAULT, Task.isCancelled { throw .cancelled }\n        return try await Task { [trust, opening] in"),
    ("lateBanner", "Access", "aLateApprovalIsNotOne", access + "LoginAttempt.swift",
     "guard record.check() == nil else { return }\n        approvals", "guard FAULT || record.check() == nil else { return }\n        approvals"),
    ("lateNews", "Access", "aWaitingPageNeverComesAfterTheEnd", access + "LoginAttempt.swift",
     "if let self, self.record.check() == nil, !self.state.withLock({ $0.over }) {", "if let self, FAULT || (self.record.check() == nil && !self.state.withLock({ $0.over })) {"),
    ("lateCommand", "Access", "aLateLoginOfTheSeedRunsNothing", access + "LinkCore.swift",
     "record.check() == nil else { return nil }", "(FAULT ? record.cause : record.check()) == nil else { return nil }"),
    ("latePublication", "Access", "aLateAnswerOfTheSeedPublishesNothing", access + "LoginAttempt.swift",
     "guard record.check() == nil else { return false }", "guard FAULT || record.check() == nil else { return false }"),
    ("publicationFirst", "Access", "aLateAnswerOfTheSeedPublishesNothing", "Machines/Sources/Machines/TrustPublication.swift",
     "guard !over() else { throw .cancelled }", "guard FAULT || !over() else { throw .cancelled }"),
    ("publishedInTime", "Access", "anAnswerPublishedInTimeIsASuccess", access + "LoginAttempt.swift",
     "record.clearLimit()\n        return true", "if !FAULT { record.clearLimit() }\n        return true"),
    ("lateHandOver", "PrivateRoute", "lateLoginCannotHandOverWhileWindowIsHeld", access + "LoginAttempt.swift",
     "if let cause = record.check(), cause != .closed", "if let cause = FAULT ? record.cause : record.check(), cause != .closed"),
    ("lateRouteLimit", "Access", "aLateLimitNeedsNoNewsToTheWindow", access + "LinkCore.swift",
     "if let cause = record.check() { return cause.accessError }", "if let cause = FAULT ? record.cause : record.check() { return cause.accessError }"),
    ("lastCause", "PrivateRoute", "theFirstCauseStaysExceptForAnotherKey", access + "EndRecord.swift",
     "if let cause {", "if FAULT { cause = new } else if let cause {"),
    ("exception", "PrivateRoute", "theFirstCauseStaysExceptForAnotherKey", access + "EndRecord.swift",
     "if new.isMismatch && !cause.isMismatch {", "if !FAULT && new.isMismatch && !cause.isMismatch {"),
    ("inverted", "PrivateRoute", "theFirstCauseStaysExceptForAnotherKey", access + "EndRecord.swift",
     "{ self.cause = new }", "{ self.cause = new } else if FAULT && cause.isMismatch { self.cause = new }"),
    ("lateAlarm", "PrivateRoute", "theFirstCauseStaysExceptForAnotherKey", access + "EndRecord.swift",
     "} else if !new.isMismatch, let limit", "} else if !FAULT, !new.isMismatch, let limit"),
    ("linkCause", "PrivateRoute", "theLinkKeepsItsFirstCauseUntilTheHandoff", route + "VerifiedLink.swift",
     "if let loss, loss != announced { lost(loss) }", "if !FAULT, let loss, loss != announced { lost(loss) }"),
    ("handoff", "RemoteScreen", "theHandoffIsWhereTheMotorBeginsToDecide",
     "RemoteScreen/Sources/RemoteScreen/RemoteScreen.swift",
     "let reason = earlier?.reason ?? reason", "let reason = (FAULT ? nil : earlier?.reason) ?? reason"),
    ("handoffLate", "RemoteScreen", "theHandoffIsWhereTheMotorBeginsToDecide",
     "RemoteScreen/Sources/RemoteScreen/RemoteScreen.swift",
     "default: reason\n", "default: (FAULT ? loss?.reason : nil) ?? reason\n"),
    ("priority", "RemoteScreen", "retainedVisitReasonsOnlyExplainGenericFailures",
     "RemoteScreen/Sources/RemoteScreen/RemoteScreen.swift",
     "case let retained? where reason == .dropped || reason == .unreachable: retained.reason",
     "case let retained? where (!FAULT || retained == .routeLost) && (reason == .dropped || reason == .unreachable): retained.reason"),
    ("borrow", "Access", "aQueuedResponseCanBeRevokedBeforeItsTurn", access + "AuthenticatedLink.swift",
     "try await channel.writeResponse(fill)",
     "if FAULT { var early: [UInt8] = []; try? fill(&early) }; try await channel.writeResponse(fill)"),
    ("queued", "Access", "blockedIOCannotKeepAnAbandonedLoginAlive", access + "AuthenticatedLink.swift",
     "guard self?.writable == true else", "guard FAULT || self?.writable == true else"),
    ("doubleClose", "Access", "closingTheVisitReleasesSSHOnce", access + "AuthenticatedLink.swift",
     "if first { channel.close() }", "if first || FAULT { channel.close() }"),
    ("origins", "PrivateRoute", "cancellationAndDeadlineKeepTheirOriginInEveryPhase", route + "Visit.swift",
     "case .deadline: self = .timeout", "case .deadline: self = FAULT ? .access(.cancelled) : .timeout"),
    ("emptyResult", "RemoteScreen", "eofWithoutAPasswordResultIsALoss", route + "VerifiedLink.swift",
     "switch output {", "switch output { case .ended(.eof) where FAULT && !awaitingPassword: await stop(.deadline)"),
    ("retain", "Access", "blockedIOCannotKeepAnAbandonedLoginAlive", access + "AuthenticatedLink.swift",
     "[weak self, channel] () throws(SSHCode) in",
     "[weak self, channel, owner = FAULT ? self : nil] () throws(SSHCode) in defer { withExtendedLifetime(owner) {} }"),
    ("session15", "Access", "onlyScreenDialsExpireAtFifteenSeconds", access + "TransportLogin.swift",
     "purpose.forwardPort == 0 ? nil", "(purpose.forwardPort == 0 && !FAULT) ? nil"),
    ("rearm", "PrivateRoute", "approvalRestartsDeadlineBeforeTheChannelOpens", route + "PrivateRoute.swift",
     "state.paused = nil\n                arm(&state)", "state.paused = nil\n                if !FAULT { arm(&state) }"),
    ("abandon", "PrivateRoute", "anUnclaimedLinkReleasesAllWatchers", route + "VerifiedLink.swift",
     "if !taken.withLock", "if !FAULT && !taken.withLock"),
    ("backpressure", "RemoteScreen", "aLargeFrameResumesTheReaderAfterThePassword", route + "VerifiedLink.swift",
     "space?.resume()\n        space = nil\n        return part", "if !FAULT { space?.resume(); space = nil }\n        return part"),
    ("password", "RemoteScreen", "aLargeFrameResumesTheReaderAfterThePassword", screen,
     "await stream.passwordSupplied()", "if !FAULT { await stream.passwordSupplied() }"),
    ("expire", "PrivateRoute", "expiredDialDoesNotBlockCancellationOfTheNext", access + "TransportLogin.swift",
     "expired[index] = Task { await blocking { connection.close() } }",
     "expired[index] = Task { await blocking { connection.close() } }; if FAULT { await expired[index]?.value }"),
    ("beforeChannel", "PrivateRoute", "rekeyBeforeChannelConfirmationOutranksTheAlarm", route + "PrivateRoute.swift",
     "await ssh.close()\n                return .failure(RouteError(record.cause!))",
     "await ssh.close()\n                return .failure(FAULT ? RouteError(error) : RouteError(record.cause!))"),
    ("release", "PrivateRoute", "releaseAfterDeadlineKeepsTheOriginalFailure", route + "PrivateRoute.swift",
     "let (ssh, channel) = try result.get()",
     "if FAULT, access.clock.now() >= deadline { throw .timeout }; let (ssh, channel) = try result.get()"),
    ("readCancel", "PrivateRoute", "cancellingAReadReleasesTheStream", route + "VerifiedLink.swift",
     "onCancel: { Task { await self.cancel() } }", "onCancel: { if !FAULT { Task { await self.cancel() } } }"),
    ("eof", "PrivateRoute", "retainedReplyBeforeChannelEnd", route + "VerifiedLink.swift",
     "where !awaitingPassword && reader == nil", "where !FAULT && !awaitingPassword && reader == nil"),
    ("owner", "RemoteScreen", "abandoningTheVisitClosesSSH", screen,
     "deinit { visit?.cancel() }", "deinit { if !FAULT { visit?.cancel() } }"),
    ("next", "RemoteScreen", "cancellingTheEventConsumerClosesSSH", screen,
     "onCancel: { visit?.cancel() }", "onCancel: { if !FAULT { visit?.cancel() } }"),
    ("tcp", "Access", "eachScreenDialHasFifteenSeconds", access + "TransportLogin.swift",
     "clock.now() + .seconds(15)", "((FAULT) ? (clock.now() + .seconds(16)) : (clock.now() + .seconds(15)))"),
    ("close", "Access", "closingTheVisitReleasesSSHOnce", access + "LinkCore.swift",
     "await release().value", "await release().value; if FAULT { connection.close() }"),
    ("missingRelease", "RemoteScreen", "aRekeyOutranksADropThroughoutTheVisit", access + "LinkCore.swift",
     "let closing = Task { [connection] in await blocking {", "let closing = Task { [connection] in await blocking { if FAULT { return };"),
    ("secondRelease", "RemoteScreen", "aRekeyOutranksADropThroughoutTheVisit", access + "LinkCore.swift",
     "connection.close() } }\n            task = closing", "connection.close(); if FAULT { connection.close() } } }\n            task = closing"),
    ("port", "PrivateRoute", "decimalPortBeforeDNS", route + "Visit.swift",
     "digits.utf8.allSatisfy({ (48...57).contains($0) })", "((FAULT) ? (true) : (digits.utf8.allSatisfy({ (48...57).contains($0) })))"),
    ("origin", "PrivateRoute", "confirmedBlobBeforeAuthentication", access + "LoginAttempt.swift",
     "origin?.allowsRemoteScreen == true", "((FAULT) ? (origin != nil) : (origin?.allowsRemoteScreen == true))"),
    ("attempt", "PrivateRoute", "visitBindsPortMachineAndAttemptOnce", route + "Visit.swift",
     "return !used", "return (FAULT) || !used"),
    ("destination", "PrivateRoute", "visitBindsPortMachineAndAttemptOnce", route + "PrivateRoute.swift",
     "port: attempt.port.port", "port: (FAULT) ? RemotePort.standard.port : attempt.port.port"),
    ("reason", "PrivateRoute", "causesRemainDistinct", route + "Visit.swift",
     "case .targetConnectFailed: self = .targetConnectFailed", "case .targetConnectFailed: self = (FAULT) ? .portRefused : .targetConnectFailed"),
    ("io", "PrivateRoute", "failedReadAndWriteAlreadyHaveACause", route + "VerifiedLink.swift",
     "let standing = record.record(cause)", "let standing = FAULT ? cause : record.record(cause)"),
    ("preserve", "PrivateRoute", "closingCannotEraseOrReplaceTheFirstLoss", route + "VerifiedLink.swift",
     "guard let cause = record.cause, cause != .closed", "guard !(FAULT && closing != nil), let cause = record.cause, cause != .closed"),
    ("inquiry", "PrivateRoute", "lossInquiryDoesNotWaitForSSHRelease", access + "LinkCore.swift",
     "record.record(.access(error))\n        shut()", "if !FAULT { record.record(.access(error)) }\n        shut()"),
    ("loss", "PrivateRoute", "lossRetainedBehindGreetingAndQueuedWrites", route + "VerifiedLink.swift",
     "if let loss, !(", "if let loss, !FAULT, !("),
    ("late", "PrivateRoute", "cancelDialAndLateChannelCannotAffectRetry", access + "AuthenticatedLink.swift",
     "channel: any SSHChannel) in channel.close()", "channel: any SSHChannel) in if !(FAULT) { channel.close() }"),
    ("deadline", "PrivateRoute", "deadlineEndsEvenABlockedChannelOrUnclaimedLink", route + "VerifiedLink.swift",
     "self.deadline = deadline", "self.deadline = deadline + ((FAULT) ? .seconds(30) : .zero)"),
    ("retained", "RemoteScreen", "retainedLossBeforeTheMotorHasOneTerminalCause", screen,
     "default: self = .routeLost", "default: self = (FAULT) ? .cancelled : .routeLost"),
    ("rekey", "RemoteScreen", "aRekeyOutranksADropThroughoutTheVisit", screen,
     "case .access(.hostKeyMismatch): self = .hostKeyMismatch", "case .access(.hostKeyMismatch): self = (FAULT) ? .routeLost : .hostKeyMismatch"),
    ("consumer", "RemoteScreen", "aRekeyOutranksADropThroughoutTheVisit", route + "VerifiedLink.swift",
     "guard !used else", "guard (FAULT) || !used else"),
    ("padding", "RemoteScreen", "unreadPaddingCannotHideChannelLossDuringPassword", route + "VerifiedLink.swift",
     "guard !awaitingPassword else", "guard (FAULT) || !awaitingPassword else"),
    ("approval", "RemoteScreen", "oneNetworkBudgetAcrossApprovalChannelAndPassword", access + "LoginAttempt.swift",
     "approvalWait?(true)", "approvalWait?(!(FAULT))"),
]

go_cases = [
    ("loopback", "TestRouteOpenSSH", "channel.go", "}{loopback, uint32(c.forward)", '}{"127.0.0.2", uint32(c.forward)'),
    ("ssh", "TestRouteEnd", "connection.go", "netip.AddrPortFrom(ip, sshPort)", "netip.AddrPortFrom(ip, 5900)"),
    ("text", "TestForwardingRefusals", "channel.go", "refusal.Reason == ssh.ConnectionFailed && slices.Contains",
     "slices.Contains"),
]


def run(command, cwd=None):
    return subprocess.run(command, cwd=cwd, text=True, timeout=100, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)


def replace(path, before, after):
    text = path.read_text()
    if before not in text:
        raise ValueError(f"{path}: missing {before}")
    return text.replace(before, after, 1)


def prove(label, command, failed, cwd=None):
    result = run(command, cwd)
    # A test with arguments also names them and counts its cases.
    found = re.search(re.escape(failed).replace(r"\(\)\ failed", r"\((_:)*\)( with \d+ test cases)? failed"), result.stdout)
    if result.returncode != 1 or not found or "time limit" in result.stdout.lower():
        raise SystemExit(f"{label} not detected by {failed}\n{result.stdout[-3000:]}")
    print("detected", label, failed, flush=True)


def green(command, cwd=None):
    result = run(command, cwd)
    if result.returncode:
        raise SystemExit(result.stdout[-3000:])


def selected(case):
    return not sys.argv[1:] or case[0] in sys.argv[1:]


def swift_mutants(root):
    # Build once. Only the disposable copy reads the fault selector. Each process
    # runs the same test binary with either no fault or exactly one selected.
    for name in ("TailtermKit", "Machines", "Access", "PrivateRoute", "RemoteScreen"):
        shutil.copytree(Path("ios/Packages", name), root / name,
                        ignore=shutil.ignore_patterns(".build", ".swiftpm", ".git"))
    selected_cases = list(filter(selected, cases))
    for label, package, test, source, before, after in selected_cases:
        path = root / source
        flag = f'ProcessInfo.processInfo.environment["ROUTE_MUTANT"] == "{label}"'
        mutation = after.replace("FAULT", f"({flag})")
        text = replace(path, before, mutation)
        if "import Foundation" not in text:
            text = ("internal " if package == "RemoteScreen" and source.startswith("RemoteScreen/Sources/") else "") + "import Foundation\n" + text
        path.write_text(text)
    for package in sorted({case[1] for case in selected_cases}):
        names = [case[2] for case in selected_cases if case[1] == package]
        command = ["swift", "test", "-j", "2", "--package-path", str(root / package)]
        pattern = "|".join(sorted(set(names)))
        green(command + ["--filter", pattern])
        # Linux SwiftPM has built a single runner. Launch it directly to avoid
        # replanning the dependency graph between mutations of the same binary.
        runner, = (root / package / ".build").glob("*/debug/*PackageTests.xctest")
        test_command = [str(runner), "--testing-library", "swift-testing", "--filter"]
        for label, target, test, *_ in selected_cases:
            if target == package:
                prove(label, ["env", f"ROUTE_MUTANT={label}"] + test_command + [test],
                      f"Test {test}() failed")
        green(test_command + [pattern])
        print("green", package, flush=True)


def client_mutant(root):
    # Reuse the built dependencies, replacing only the interface seen by an
    # ordinary external client. No @testable or SPI in that client.
    command = ["bash", "contracts/PrivateRoute/check-client.sh"]
    green(command)
    modules = Path(subprocess.check_output(
        ["swift", "build", "--package-path", "ios/Packages/RemoteScreen", "--show-bin-path"],
        text=True).strip()) / "Modules"
    base = root / "debug"
    base.mkdir()
    (base / "CVNC.build").symlink_to(modules.parent / "CVNC.build")
    copy = base / "Modules"
    copy.mkdir()
    for module in modules.iterdir():
        if module.stem != "PrivateRoute":
            (copy / module.name).symlink_to(module)
    initializer = root / "Initializer.swift"
    initializer.write_text("extension VerifiedLink { public convenience init() { fatalError() } }")
    green(["swiftc", "-swift-version", "6", "-I", str(copy), "-I", "ios/Packages/Machines/Sources/COpenSSL",
           "-emit-module", "-module-name", "PrivateRoute", "-emit-module-path", str(copy / "PrivateRoute.swiftmodule"),
           *map(str, Path("ios/Packages", route).glob("*.swift")), str(initializer)])
    prove("constructor", command + [str(copy)], "Unexpected result for _ = VerifiedLink()")
    green(command)


if set(sys.argv[1:]) - {case[0] for case in cases + go_cases} - {"constructor"}:
    raise SystemExit("Unknown mutation")
with tempfile.TemporaryDirectory() as work:
    root = Path(work)
    if selected(("constructor",)):
        client_mutant(root)
    if any(map(selected, cases)):
        swift_mutants(root)
    for label, test, source, before, after in filter(selected, go_cases):
        cwd = Path("ios/Transport")
        command = ["go", "test", "-p", "2", "-count=1", "-run", f"^{test}$", "."]
        green(command, cwd)
        path = (cwd / source).resolve()
        replacement = root / source
        replacement.write_text(replace(path, before, after))
        overlay = root / "overlay.json"
        overlay.write_text(json.dumps({"Replace": {str(path): str(replacement)}}))
        prove(label, command[:2] + [f"-overlay={overlay}"] + command[2:], f"--- FAIL: {test} ", cwd)
        green(command, cwd)
