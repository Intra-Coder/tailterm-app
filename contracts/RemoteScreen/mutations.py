"""Run individual regressions in a disposable copy. Use TMPDIR on disk."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

packages = Path(__file__).resolve().parents[2] / "ios" / "Packages"
screen = "RemoteScreen"
control = "RemoteControl"

precedence = """let cause: ScreenEnd = switch loss {
        case _ where mismatchReported: .hostKeyMismatch
        case .hostKeyMismatch: .hostKeyMismatch
        case let retained? where reason == .dropped || reason == .unreachable: retained.reason
        default: reason
        }"""
ignore_route = "let cause = loss == .hostKeyMismatch ? ScreenEnd.hostKeyMismatch : reason"

# package, source, test, exact original, single defect
cases = [
    (control, "ControlAttempt", "viewportNotifiesOnZoom",
     "public private(set) var viewport:", "@ObservationIgnored public private(set) var viewport:"),
    (control, "RemoteScreen/RemoteScreen", "blockedKeyReleaseStillAtRisk",
     "try await wire.link.write(packet.bytes)\n                packet.progress?.settled()",
     "packet.progress?.settled()\n                try await wire.link.write(packet.bytes)"),
    (control, "RemoteScreen/RemoteInput", "writtenDragLeavesNoPendingTransition",
     "if mask == buttons {\n                progress?.settled()", "if mask == buttons {"),
    (control, "ControlAttempt", "rejectedTailNeverReachesMachine",
     "pending.removeAll()\n                return", "return"),
    (control, "ControlAttempt", "writtenBeforeAdmissionReply",
     "if progress?.hasUnwrittenTransitions == true || hasPendingText", "if hasPendingInput"),
    (control, "ControlAttempt", "admittedTextStillAtRisk",
     "if progress?.hasUnwrittenTransitions == true || hasPendingText", "if hasPendingInput"),
    (control, "ControlAttempt", "endingOnlyOffersCharactersWithoutACompletedPress",
     "let written = count - progress.remaining", "let written = 0"),
    (control, "ControlAttempt", "pendingNotifiesBothEdges",
     "private var sender:", "@ObservationIgnored private var sender:"),
    (control, "ControlAttempt", "prematureInputCannotDisableExit",
     "public private(set) var lastInput", "@ObservationIgnored public private(set) var lastInput"),
    (screen, "PrivateRoute", "authenticationWipesBeforeTransportReturns",
     "Mirror(self, children: [:])", "Mirror(self, children: [(nil, engine)])"),
    (screen, "ScreenEvent", "retryPolicyForEveryEnd",
     "case .closedByOwner, .authenticationFailed", "case .authenticationFailed"),
    (screen, "SecretBuffer", "revokedResponseRefusesBorrow",
     "guard !bytes.isEmpty else { throw ScreenEnd.dropped }", ""),
    (control, "Gestures", "upwardWheelCapsAndKeepsRemainder",
     "max(-8, min(8,", "max(-16, min(8,"),
    (control, "Gestures", "interruptedDragReleasesOnce",
     "layout(viewport.zoomed", "reset(); layout(viewport.zoomed"),
    (control, "Gestures", "panReleasesZoomedDrag",
     "layout(viewport.panned", "reset(); layout(viewport.panned"),
    (control, "ControlAttempt", "prematureInputCannotDisableExit",
     "lastInputMayNotHaveReachedMachine = true\n                rejectPendingInput()\n                pending.removeAll()",
     "handle(.closed)"),
    (control, "ControlAttempt", "exitWithBlockedDictation",
     "if progress?.hasUnwrittenTransitions == true || hasPendingText {", "if false {"),
    (control, "ControlAttempt", "exitWithBlockedDictation",
     "!ended && sender != nil", "!ended && !pending.isEmpty"),
    (screen, screen, "retainedRouteLossBeforeReadFailure", precedence, ignore_route),
    (screen, screen, "retainedRouteLossBeforeWriteFailure", precedence, ignore_route),
    (screen, screen, "retainedRouteLossBeforeReadFailure",
     "reason == .dropped || reason == .unreachable", "reason == .dropped"),
    (screen, screen, "retainedRouteLossKeepsSpecificEnds",
     precedence, "let cause = loss?.reason ?? reason"),
    (screen, screen, "retainedMismatchOverridesOtherEnds",
     "case .hostKeyMismatch: .hostKeyMismatch", "case .hostKeyMismatch: reason"),
    (screen, screen, "mismatchReportedBeforePublicationWins",
     "case _ where mismatchReported: .hostKeyMismatch", ""),
    (screen, screen, "delayedLossCannotReplaceOrRepeatEnd",
     "async { await finish(cause.reason) }",
     "async { if terminalPublished { publish(.closed(cause.reason)) } else { await finish(cause.reason) } }"),
    (screen, screen, "readFailureWithoutRetainedLoss",
     "switch loss {", "switch loss {\n        case nil: .routeLost"),
    (screen, screen, "lateRouteLossKeepsFirstCause",
     """let loss = await wire.link.loss
        """ + precedence + """
        terminalPublished = true
        publish(.closed(cause))
        await wire.link.close()""",
     """await wire.link.close()
        let loss = await wire.link.loss
        terminalPublished = true
        publish(.closed(loss?.reason ?? reason))"""),
    (screen, screen, "terminalPrecedesStalledClose",
     "publish(.closed(cause))\n        await wire.link.close()",
     "await wire.link.close()\n        publish(.closed(cause))"),
    (screen, screen, "cancelledWaitLeavesPasswordForReplacement",
     "Task { await self.cancelWait(id) }", "_ = id"),
    (screen, "SecretBuffer", "authenticationWipesBeforeTransportReturns",
     "vnc_clear(key, 8)", ""),
    (screen, screen, "authenticationWipesBeforeTransportReturns",
     "challenge.wipe(.challenge)\n            challenge = []", "challenge = []"),
    (screen, "SecretBuffer", "authenticationWipesBeforeTransportReturns",
     "bytes.wipe(.response)", ""),
    (screen, screen, "authenticationWipesBeforeTransportReturns",
     "pendingResponse?.wipe()", ""),
    (control, "Keyboard", "clearKeepsEnterEchoWindow",
     "result.discardedComposition = composition ?? \"\"\n            clearComposition()",
     "result.discardedComposition = composition ?? \"\"\n            self = Keyboard()"),
    (control, control, "clearKeepsEnterEchoWindow",
     "keyboard.clearComposition()", "keyboard = Keyboard()"),
    (control, "Gestures", "wheelPreservesButtonAndPosition",
     "return viewport.pixel(at: viewport.centre)", "return Pixel(0, 0)"),
    (control, "Gestures", "wheelPreservesButtonAndPosition",
     "if case .drag(let last) = mode { return last }", ""),
    (control, "Gestures", "wheelPreservesButtonAndPosition",
     "if let point { return viewport.pixel(at: point) }", ""),
    (control, "Gestures", "wheelPreservesButtonAndPosition",
     "result.pointer(pixel, held)", "result.pointer(pixel, 0)"),
    (control, "Viewport", "lateTickHasBoundedTravel",
     "min(seconds, 0.1)", "seconds"),
    (control, "Gestures", "continuousWheelUsesSignedRemainderAndCap",
     "let total = wheelRemainder + delta", "let total = delta"),
    (control, "Gestures", "continuousWheelUsesSignedRemainderAndCap",
     "guard !inertia, delta.isFinite", "guard inertia || delta.isFinite, delta.isFinite"),
    (control, "Gestures", "continuousWheelUsesSignedRemainderAndCap",
     "min(8, total / 40)", "min(80, total / 40)"),
    (control, "Gestures", "localZoomAndPanNeedNoContacts",
     "around: focus ?? viewport.centre", "around: focus ?? Point(0, 0)"),
    (control, "Gestures", "localZoomAndPanNeedNoContacts",
     "layout(viewport.panned(by: delta), &result)", "_ = delta"),
    (control, "ControlAttempt", "rotationKeepsAttemptSendingAndCallbacksResponsive",
     "let result = control.handle(event)", "if case .resize = event { pending.removeAll(); return 0 }\n        let result = control.handle(event)"),
    (control, "ControlAttempt", "focusDuringAdmissionReleasesEverything",
     "let result = control.handle(event)", "if case .focusLost = event { return 0 }\n        let result = control.handle(event)"),
    (control, "ControlAttempt", "focusDuringAdmissionReleasesEverything",
     "let result = control.handle(event)", "if case .inactive = event { return 0 }\n        let result = control.handle(event)"),
    (control, "ControlAttempt", "cancellingAttemptSenderEndsWithoutRetry",
     "sender?.cancel()\n        Task { await screen.cancel() }", "Task { await screen.close() }"),
    (screen, "HandshakeClock", "productionDeadlineInterruptsBlockedRead",
     "await action()", "if Task.isCancelled { await action() }"),
    (screen, "Framebuffer", "readCompletingAfterCloseCannotPublishPixels",
     "guard !pixels.isEmpty else { throw ScreenEnd.dropped }\n                    for i",
     "for i"),
    (screen, screen, "readCompletingAfterCloseCannotPublishPixels",
     "guard !ended else { return }\n                    if case .frame", "if case .frame"),
    (control, "Gestures", "layoutReleasesDragAndKeepsKeyPaired",
     "cancel(&result)\n        viewport = next", "reset()\n        viewport = next"),
    (control, control, "layoutReleasesDragAndKeepsKeyPaired",
     "inputs.append(.key(keysym: code, pressed: false))", ""),
]


def run(root, package, test=None):
    command = ["swift", "test", "--package-path", str(root / package),
               "-j", "1", "-Xswiftc", "-warnings-as-errors"]
    if test:
        command.extend(["--filter", test])
    result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, timeout=1900)
    output = result.stdout
    if test is None:
        ok = result.returncode == 0 and "Test run with " in output and ("suites passed" in output or "suite passed" in output)
    else:
        failed = f"Test {test}() failed" in output
        if test == "readCompletingAfterCloseCannotPublishPixels":
            failed |= "Index out of range" in output and f"Test {test}() started" in output
        ok = result.returncode != 0 and failed
    if not ok:
        print(output)
        raise SystemExit(f"Unexpected result for {test or package}")
    print(f"{package}: {test or 'suite'} {'caught defect' if test else 'passed'}", flush=True)


def check(package):
    with tempfile.TemporaryDirectory() as work:
        root = Path(work)
        for name in ["TailtermKit", "Machines", "Access", "PrivateRoute", screen, control]:
            shutil.copytree(packages / name, root / name,
                            ignore=shutil.ignore_patterns(".build", ".swiftpm"))
        run(root, package)
        for target, source, test, before, after in cases:
            if target != package:
                continue
            module, _, file = source.rpartition("/")
            module = module or target
            path = root / module / "Sources" / module / (file + ".swift")
            original = path.read_text()
            if original.count(before) != 1:
                raise SystemExit(f"Expected one mutation site for {test}: {before}")
            path.write_text(original.replace(before, after))
            run(root, package, test)
            path.write_text(original)
        run(root, package)


if __name__ == "__main__":
    for name in sys.argv[1:] or [screen, control]:
        if name not in (screen, control):
            raise SystemExit("Use RemoteScreen or RemoteControl")
        check(name)
