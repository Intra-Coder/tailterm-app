"""Remove one protection at a time and require the named test to notice.

Each case is built with go test -overlay, so the worktree does not change. All
of them are built before any runs: one that does not compile proves nothing and
is an error of this file, reported as such with exit status 2. Another symptom is
not evidence either. Arguments select cases by test name, and --build stops after
the builds.
"""
from concurrent.futures import ThreadPoolExecutor
from itertools import product
from pathlib import Path
import json
import os
import shutil
import subprocess
import sys
import tempfile

SFTP = "build/sftp/conn.go"
READ = "build/sftp/client.go"
WINDOW = "download_window.go"
SSH = "build/crypto/ssh/channel.go"
MUX = "build/crypto/ssh/mux.go"
# The two ways for the server of the tests to send on a closed channel. Reopening it answers the
# other close again, if that one arrives meanwhile.
BESIDE = """	inside := reflect.ValueOf(ch).Elem()
	return sendMessage(inside.FieldByName("mux").UnsafePointer(), struct {
		Channel uint32 `sshtype:"98"`
		Request string
		Reply   bool
		Payload []byte `ssh:"rest"`
	}{uint32(inside.FieldByName("remoteId").Uint()), name, false, payload})"""
REOPENED = """	time.Sleep(50 * time.Millisecond) // for the close from the other side
	inside := reflect.ValueOf(ch).Elem()
	mu := (*sync.Mutex)(inside.FieldByName("writeMu").Addr().UnsafePointer())
	closed := (*bool)(inside.FieldByName("sentClose").Addr().UnsafePointer())
	set := func(value bool) { mu.Lock(); *closed = value; mu.Unlock() }
	set(false)
	defer set(true) // a second close would end the connection
	_, err := ch.SendRequest(name, false, payload)
	return err"""
# files, test, [text, replacement]..., symptom
cases = [
    # Trust belongs to the caller. Only none.
    ("connection.go", "TestHostKeyDecision/refused", "case trusted := <-q.answer:", "case <-q.answer:\n\t\ttrusted := true", "want hostKeyRefused"),
    ("connection.go", "TestHostKeyDecision/unanswered", "c.finish(CodeHostKeyUnanswered)", "return true", "want hostKeyUnanswered"),
    ("connection.go", "TestDropDuringQuestion/closed", "c.finish(CodeDropped)\n\tcase trusted", "<-c.done\n\tcase trusted", "stuck: Next"),
    ("connection.go", "TestDropDuringQuestion/silent", "c.socket.probe(true,", "c.socket.probe(false,", "stuck: TCP probes"),
    ("connection.go", "TestDropDuringQuestion/silent", "c.socket.probe(false,", "c.socket.probe(true,", "stuck: TCP probes"),
    ("connection.go", "TestSilentLogin/question", "c.socket.probe(true,", "c.socket.probe(false,", "stuck: Next"),
    ("connection.go", "TestSilentLogin/approval", "\t\ts.SetReadDeadline(time.Time{})\n", "\t\ts.SetReadDeadline(time.Time{})\n\t\ts.probe(false, time.Second, time.Second)\n", "stuck: Next"),
    ("connection.go", "TestSilentLogin/answer", "option, int(limit)", "option, 0*int(limit)", "stuck: Next"),
    ("connection.go", "TestSilentLogin/never", "c.limit(c.limits.login, CodeLoginTimeout)", "c.limit(c.limits.keepalive+c.limits.reply, CodeDropped)", "got ended, want loggedIn"),
    ("connection.go", "TestDropDuringQuestion/bytes", "if len(s.ahead) > 0 {", "if false {", "stuck: Next"),
    ("connection.go", "TestTailscaleFake/rekey-also-trusted", "if c.ask(blob, true) {\n\t\t\tc.finish(CodeHostKeyChanged)", "if c.ask(blob, true) {\n\t\t\treturn nil", "stuck: Next"),
    ("connection.go", "TestTailscaleFake/rekey-unanswered", "limit = c.limits.reanswer", "limit = time.Hour", "stuck: Next"),
    ("connection.go", "TestTailscaleFake/no-fallback", "User:              user,", 'User: user, Auth: []ssh.AuthMethod{ssh.Password("")},', "refused/password"),
    ("connection.go", "TestAddress", "|| ip.Is4In6()", "", "want invalidArgument"),
    ("connection.go", "TestPreferredHostKey", "hostKeyAlgorithms(c.preferred)", "hostKeyAlgorithms(nil)", "not the preferred key"),
    ("hostkeys.go", "TestPreferredHostKey", "return ssh.KeyAlgoRSA\n", "return algorithm\n", "not the preferred key"),
    ("hostkeys.go", "TestPreferredHostKey", '"-cert"', '"-none"', "offered"),
    # Login.
    ("connection.go", "TestBanners", "full := ", "full := false && ", "stuck: End"),
    ("connection.go", "TestTailscaleFake/held-deadline", "c.limit(c.limits.login, CodeLoginTimeout)", "", "stuck: Next"),
    ("connection.go", "TestTailscaleFake/held-drop", "case strings.Contains(err.Error(), \"unable to authenticate\"):", "case true || strings.Contains(err.Error(), \"unable to authenticate\"):", "got loginRefused, want dropped"),
    # Life and end of a connection.
    ("connection.go", "TestSilence/frozen", "wait = since + c.limits.reply - c.socket.now()", "wait = c.limits.reply", "stuck: End"),
    ("connection.go", "TestSilence/slow", "s.heard.Store(int64(s.now()))", "_ = s.now()", "ended while bytes were arriving"),
    ("connection.go", "TestCloseWaits", "c.finish(CodeClosed)\n\tc.work.Wait()", "c.finish(CodeClosed)", "work after Close"),
    ("connection.go", "TestCloseRepeatedly/logged-in", "c.socket.Close()", "_ = c.socket", "stuck: Close"),
    ("channel.go", "TestDropKeepsOutput", "end, status = ch.c.verdict(end).Error(), 0", "", "want dropped"),
    ("channel.go", "TestEndBeforeFollowing/session-dropped", "ch.finish(ch.c.End(), 0)", "", "stuck: Read"),
    ("channel.go", "TestEndBeforeFollowing/defect", "ch.finish(broken.Error(), 0)", "", "stuck: Read"),
    # Channels.
    ("channel.go", "TestLoopbackOnly", "|| c.forward != 0", "", "want wrongState"),
    ("channel.go", "TestLoopbackOnly", "if again {", "if again && false {", "want wrongState"),
    ("channel.go", "TestForwardingRefusals", "refusal.Reason == ssh.Prohibited", "refusal.Reason == 0", "want forwardingDenied"),
    ("channel.go", "TestForwardingRefusals", "refusal.Reason == ssh.UnknownChannelType", "refusal.Reason == 0", "want forwardingUnsupported"),
    ("channel.go", "TestForwardingRefusals", "slices.Contains(closed, refusal.Message)", "(true || slices.Contains(closed, refusal.Message))", "got error portRefused, want targetConnectFailed"),
    ("channel.go", "TestOpenSSHForwarding", '"Connection refused",     //', '"none", //', "want portRefused"),
    ("channel.go", "TestCommandOutcome/no-status", "end: EndEOF}", "end: EndExited}", "got exited, want eof"),
    ("channel.go", "TestRun", "full := ", "full := false && ", "unread bytes"),
    ("channel.go", "TestRun", "close(ch.closed)", "", "want closed"),
    ("channel.go", "TestCloseEmptiesQueue/command", "case <-ch.closed: // under the lock, so Close empties what came before it\n\t\treturn", "case <-ch.closed:", "queued after Close"),
    ("channel.go", "TestCloseEmptiesQueue/terminal", "case <-ch.closed: // under the lock, so Close empties what came before it\n\t\treturn", "case <-ch.closed:", "queued after Close"),
    ("channel.go", "TestCloseEmptiesQueue/command", "ch.queue, ch.unread = nil, 0", "ch.queue = nil", "queued after Close: 0 outputs"),
    ("channel.go", "TestTerminalOutcome/exec-unanswered", "if err != nil && request.name == start {", "if false {", "got error channelRefused, want eof"),
    ("channel.go", "TestTerminalOutcome/exec-refused", "if err != nil && request.name == start {", "if request.name == start {", "got error eof, want channelRefused"),
    ("channel.go", "TestTerminalOutcome/pty-unanswered", "if err != nil && request.name == start {", "if err != nil {", "got error eof, want channelRefused"),
    ("channel.go", "TestContradictoryEnds/signal-zero", 'case o.end == EndSignal:', "case false:", "want signal 0"),
    ("channel.go", "TestContradictoryEnds/zero-signal", "o.end, o.status = EndSignal, 0", "", "got exited 0, want signal 0"),
    ("channel.go", "TestContradictoryEnds/five-zero", "case reported || request", "case false && reported || request", "got exited 0, want eof 0"),
    ("channel.go", "TestContradictoryEnds/cut-zero", "o.end, o.status, reported = EndEOF, 0, true", "o.end, o.status = EndEOF, 0", "got exited 0, want eof 0"),
    ("channel.go", "TestContradictoryEnds/zero-zero", "case reported || request", "case false && reported || request", "got exited 0, want eof 0"),
    ("channel.go", "TestContradictoryEnds/zero-asking", "request.WantReply || len", "len", "got exited 0, want eof 0"),
    ("channel.go", "TestEndOutOfPlace/exec/exit-status-before-open-then-nothing", "|| request.After != start:", ":", "got exited 0, want eof 0"),
    ("channel.go", "TestEndOutOfPlace/exec/exit-status-before-exec-then-nothing", "|| request.After != start:", ":", "got exited 0, want eof 0"),
    ("channel.go", "TestEndOutOfPlace/exec/exit-status-before-exec-then-exit-status", "case early || start", "case false && early || start", "got exited 0, want eof 0"),
    ("channel.go", "TestEndOutOfPlace/shell/exit-status-before-shell-then-nothing", "request.After != start:", 'request.After == "":', "got exited 0, want eof 0"),
    (SSH, "TestEndOutOfPlace/exec/at-once", "After:     ch.accepted,", "", "got eof 0, want exited 0"),
    (SSH, "TestEndOutOfPlace/closed/after-nothing", "ch.mux.chanList.remove(ch.localId)\n\t\tch.close()\n\t\treturn nil", "return nil", "stuck: Read"),
    (MUX, "TestEndOutOfPlace/closed/after-nothing", "\t\treturn nil\n\tdefault:\n\t\treturn fmt.Errorf(\"ssh: invalid", "\t\treturn fmt.Errorf(\"late\")\n\tdefault:\n\t\treturn fmt.Errorf(\"ssh: invalid", "dropped"),
    ("harness_test.go", "TestSendClosedOnce", BESIDE, REOPENED, "the closed channel was open during a write"),
    ("connection.go", "TestDropDuringQuestion/too-much", "if err != nil || len(s.ahead) == maxAhead {", "if err != nil {", "stuck: Next"),
    ("connection.go", "TestDropDuringQuestion/too-much", "b[:min(len(b), maxAhead-len(s.ahead))]", "b", "stuck: Next"),
    ("connection.go", "TestDropDuringQuestion/too-much", "maxAhead = 64 << 10", "maxAhead = 128 << 10", "stuck: Next"),
    ("connection.go", "TestDropDuringQuestion/full-at-the-yes", "case <-lost:\n\t\t\tc.finish", "case <-(chan struct{})(nil):\n\t\t\tc.finish", "got true, want false"),
    ("connection.go", "TestDropDuringQuestion/closed-at-the-yes", "\t\tstop() // the last", "\t\t// the last", "got true, want false"),
    ("connection.go", "TestDropDuringQuestion/closed", "\tif !c.ready() {\n\t\treturn c.stateError()\n\t}\n\treturn c.probe()", "\tif !c.ready() {\n\t\treturn failure(CodeWrongState)\n\t}\n\treturn c.probe()", "want dropped"),
    ("connection.go", "TestCreateStagingTooLate/closed", "\t\t\t\tvalue.Close()\n", "\t\t\t\t_ = value\n", "got 1, want 0"),
    ("connection.go", "TestCreateStagingTooLate/dropped", "\t\t\t\tvalue.Close()\n", "\t\t\t\t_ = value\n", "got 1, want 0"),
    ("channel.go", "TestManyRequests/run-exec-refused-false", "if !c.spawn(work) {", "if false && !c.spawn(work) {", "stuck: run"),
    ("channel.go", "TestEndBeforeFollowing/many-requests", "work() // the socket", "// the socket", "stuck: Connection.Close"),
    # Files.
    (SFTP, "TestReplies/stat/status-ok", "if code == sshFxOk && want", "if false && code == sshFxOk && want", "want fileFailed"),
    (SFTP, "TestReplies/list", "if code == sshFxOk && want", "if false && code == sshFxOk && want", "want name-two status-ok: fileFailed"),
    (f"{SFTP} {WINDOW}", "TestDownloadReplies/window/last/status-ok", "if code == sshFxOk && want", "if false && code == sshFxOk && want", "err == nil && n != len(data)", "false", "complete with"),
    (SFTP, "TestReplies/write/status-ok-cut", "if _, data, err = unmarshalStringSafe(data); err != nil {\n\t\t\t\treturn err\n\t\t\t}\n\t\t}\n\tcase sshFxpHandle", "if _, data, err = unmarshalStringSafe(data); err != nil {\n\t\t\t\treturn nil\n\t\t\t}\n\t\t}\n\tcase sshFxpHandle", "success"),
    (SFTP, "TestReplies/create/handle-empty", 'if handle == "" {', 'if false && handle == "" {', "success"),
    (SFTP, "TestReplies/create/handle-long", "if len(handle) > 256 {", "if false {", "success"),
    (SFTP, "TestReplies/handle-longest", "if len(handle) > 256 {", "if len(handle) > 255 {", "fileFailed"),
    (SFTP, "TestReplies/stat/attributes-extra", "if len(data) != 0 {", "if false {", "success"),
    (SFTP, "TestReplies/resolve-readlink/name-empty", 'if name == "" ||', "if", "success"),
    (SFTP, "TestReplies/list-read/name-none", "if count == 0 {", "if false {", "stuck: list-read"),
    (SFTP, "TestReplies/list-read/name", '|| folder && strings', '|| false && folder && strings', "stuck: list-read"),
    (SFTP, "TestDownloadReplies/window/last/data-long", "if length > p.(*sshFxpReadPacket).Len {", "if false {", "corrupted"),
    (SFTP, "TestDownloadReplies/reversed/first/data-extra", "if len(data) != 0 {", "if false {", "corrupted"),
    ("files.go", "TestEndBeforeData/middle", "next.err = d.complete()", "next.err = nil", "want fileFailed"),
    # The first block is alone, so it is also the newest when it declares EOF.
    (WINDOW, "TestEndBeforeData/first", "ended = ended || sample.ended", "if sample.ended && len(pending) == 0 { return }; ended = ended || sample.ended", "want fileFailed"),
    ("files.go", "TestEndBeforeData/then-failure", "case next.err != nil && next.err != io.EOF:", "case false:", "want permission"),
    ("files.go", "TestEndBeforeData/then-bytes-and-failure", "case len(next.data) > 0:", "case len(next.data) > 0 && (next.err == nil || next.err == io.EOF):", "got error permission, want fileFailed"),
    (WINDOW, "TestEndAfterGrowth/last-block", "if !hasSize || offset > size {", "if !hasSize || offset > size { if ended { return }", "want fileFailed"),
    (WINDOW, "TestEndAfterGrowth/no-size", "if !hasSize || offset > size {", "if !hasSize || offset > size { if ended { return }", "want fileFailed"),
    ("files.go", "TestEndAfterGrowth/inside-block", "next.err = d.complete()", "next.err = nil", "got 100, want 0"),
    # Cancelled downloads.
    (WINDOW, "TestCancelRepeatedly/unanswered", "readAt(d.open,", "readAt(context.Background(),", "leaked"),
    ("files.go", "TestCancelRepeatedly/unanswered", "file.CloseContext(d.open)", "file.Close()", "leaked"),
    (f"files.go {WINDOW}", "TestCancelRepeatedly/answered", "\td.free()\n}", "}", "if d.open.Err() != nil {", "if false {", "memory held"),
    ("files.go", "TestCloseFreesBlocks/closed-before", "\td.free()\n}", "\td.f.c.spawn(func() {\n\t\tfor range d.blocks {\n\t\t}\n\t})\n}", "held 15 blocks with 491520 bytes"),
    ("files.go", "TestCloseFreesBlocks/dropped-before", "\td.free()\n}", "\td.f.c.spawn(func() {\n\t\tfor range d.blocks {\n\t\t}\n\t})\n}", "held 15 blocks with 491520 bytes"),
    ("files.go", "TestCloseFreesBlocks/at-once", "\td.free()\n}", "\td.f.c.spawn(func() {\n\t\tfor range d.blocks {\n\t\t}\n\t})\n}", "blocks with"),
    ("files.go", "TestCloseFreesBlocks/error", "\t\td.Close()\n\t\treturn nil, err", "\t\treturn nil, err", "blocks with"),
    ("files.go", "TestCloseFreesBlocks/error", "\t\td.Close()\n\t\treturn nil, err", "\t\td.free()\n\t\treturn nil, err", "got error dropped, want closed"),
    (WINDOW, "TestCloseFreesBlocks/alive", "if d.open.Err() != nil {", "if false {", "blocks with"),
    (SFTP, "TestCancelRepeatedly/late", "case <-ctx.Done():\n", "case <-ctx.Done():\n\t\tc.getRequest(p.id())\n", "filesUnavailable"),
    ("files.go", "TestReplies/realpath/handle", "var none T\n\t\t\treturn none, f.classify(err)", "return value, f.classify(err)", "got false, want true"),
    ("files.go", "TestDownload/short1000001", "blockSize = 32 << 10", "blockSize = 64 << 10", "sftp.MaxPacket(blockSize)", "sftp.MaxPacket(32<<10)", "fileFailed"),
    ("files.go", "TestDownload/short1000001", "blockSize = 32 << 10", "blockSize = 64 << 10", "sftp.MaxPacket(blockSize)", "sftp.MaxPacket(32<<10)", "d.read(file.ReadAtContext, now)", "d.read(func(_ context.Context, data []byte, at int64) (int, error) { return file.ReadAt(data, at) }, now)", "next.err = d.complete()", "next.err = nil", "corrupted"),
    # The scheduler enforces the in-flight cap independently of the delivery queue.
    (WINDOW, "TestAdaptiveDownload/fast", "limit := target", "limit := target; if limit == window { limit++ }", "got 17, want 16"),
    (WINDOW, "TestAdaptiveDownload/slow", "max(1, blocks)", "max(2, blocks)", "got 2, want 1"),
    (WINDOW, "TestAdaptiveDownload/fast", "return window", "return window - 1", "min(window, max", "min(window-1, max", "got 15, want 16"),
    (WINDOW, "TestAdaptiveDownload/past-size", "if !hasSize || offset > size {", "if !hasSize || (false && offset > size) {", "got 16, want 1"),
    (WINDOW, "TestAdaptiveDownload/in-flight-only", "held := int(inFlight.Add(1))", "held := len(pending)", "got 3, want 2"),
    (READ, "TestAdaptiveDownloadShortReply", "n += copy(b[n:], data)", "copy(b[n:], data); return len(b), nil", "download differed from source"),
    (WINDOW, "TestAdaptiveDownload/fast", "target, offset, ended :=", "completed := make(chan block, window); target, offset, ended :=", "result = make(chan block, 1)", "result = completed", "download differed from source"),
    ("files.go", "TestFiles", "f.client.RemoveFile(name)", "f.client.Remove(name)", "want fileFailed"),
    ("files.go", "TestFiles", "if found.Kind != KindFile {", "if false {", "want notFile"),
    (SFTP, "TestDownload/empty-100-from-0", "if length == 0 {", "if false {", "stuck: call"),
    (SFTP, "TestDownload/empty-100-from-100", "return io.ErrNoProgress // The end", "return io.EOF // The end", "got true, want false"),
    ("files.go", "TestStagingPackets", "|os.O_EXCL", "", "got 10, want 42"),
    ("files.go", "TestStagingPackets", "os.O_EXCL, 0600", "os.O_EXCL, 0644", "got 420, want 384"),
    ("files.go", "TestStagingFaults/omit-group", "!found.HasOwner || ", "", "want permission"),
    ("files.go", "TestStagingFaults/stale", "if changed.Group != group {", "if false && changed.Group != group {", "want permission"),
    ("files.go", "TestStagingFaults/close", "err = closing", "_ = closing", "want fileFailed"),
    ("files.go", "TestOpenDownloadAtTheEnd", "\t\t\tfile.Close() // the connection", "\t\t\t// the connection", "got 1, want 0"),
    ("files.go", "TestStagingCloseAfterEnd/dropped", "\t\t\ts.file.Close() // the socket", "\t\t\t// the socket", "got 1, want 0"),
    ("files.go", "TestResolve", "if !folder {", "if false && !folder {", "want missing"),
    ("files.go", "TestResolve", "links > maxLinks", "links > maxLinks+1", "want tooManyLinks"),
    # The save of ADR 0002 over the primitives.
    ("save_test.go", "TestLockAndVersion", "if base != nil {", "if false {", "want exited 40"),
    ("testdata/save.sh", "TestCompetingSaves", "lock=$3", "lock=$3.$$", "want exited 40, saved"),
    ("channel.go", "TestLostReply", "end, status = ch.c.verdict(end).Error(), 0", "", "want dropped 0"),
]


def label(case):
    # Not in the form "file.go: text", which the CI takes for a compiler error.
    return f"{case[1]}: {case[2]!r} in {case[0]}"


def build(case, work):
    """Return the test binary of the mutant and the compiler's complaint, if any."""
    source, _, *pairs, _ = case
    texts = {Path(name).resolve(): Path(name).read_text() for name in source.split()}
    for before, after in zip(pairs[::2], pairs[1::2]):
        if not any(before in text for text in texts.values()):
            return None, f"the text to replace is not in {source}: {before!r}"
        texts = {original: text.replace(before, after) for original, text in texts.items()}
    folder = Path(tempfile.mkdtemp(dir=work))
    replaced = {}
    for original, text in texts.items():
        mutant = folder / original.name
        mutant.write_text(text)
        replaced[str(original)] = str(mutant)
    overlay = folder / "overlay.json"
    overlay.write_text(json.dumps({"Replace": replaced}))
    binary = folder / "mutant.test"
    result = subprocess.run(
        ["go", "test", "-c", "-vet=off", "-ldflags=-s -w", f"-overlay={overlay}", "-o", str(binary), "."],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
    )
    if "--build" in sys.argv:
        binary.unlink(missing_ok=True)
    return binary, result.stdout if result.returncode else ""


def run(case, binary):
    test, symptom = case[1], case[-1]
    pattern = "/".join(f"^{part}$" for part in test.split("/"))
    result = subprocess.run(
        [str(binary), "-test.count=1", "-test.timeout=60s", f"-test.run={pattern}"],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
    )
    binary.unlink()
    return result.returncode == 1 and symptom in result.stdout and f"--- FAIL: {test} " in result.stdout, result.stdout


def origin(work):
    """A changed pin must stop the build of either library."""
    failures = []
    pins = (("origin_sum", "changed: got"), ("origin_zip", "archive changed"), ("patched_tree", "patched tree changed"))
    for library, (field, symptom) in product(("sftp", "crypto"), pins):
        copy = Path(work, library, field)
        shutil.copytree("third_party", copy / "third_party")
        shutil.copy("prepare.sh", copy)
        origin = copy / "third_party" / library / "ORIGIN"
        origin.write_text("".join(
            line[:-2] + ("0" if line[-2] != "0" else "1") + "\n" if line.startswith(field) else line
            for line in origin.read_text().splitlines(keepends=True)))
        result = subprocess.run(["bash", str(copy / "prepare.sh")], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        if result.returncode == 1 and symptom in result.stdout and not (copy / "build" / library).exists():
            print("detected  prepare.sh:", library, field, "→", symptom, flush=True)
        else:
            failures.append(f"prepare.sh: {library} {field}\n{result.stdout}")
    return failures


arguments = [argument for argument in sys.argv[1:] if argument != "--build"]
chosen = [case for case in cases if any(name in case[1] for name in arguments or [""])]
with tempfile.TemporaryDirectory() as work, ThreadPoolExecutor(int(os.environ.get("MUTATION_JOBS", "2"))) as pool:
    built = list(pool.map(lambda case: build(case, work), chosen))
    broken = [f"{label(case)}\n{complaint}" for case, (_, complaint) in zip(chosen, built) if complaint]
    if broken:
        print("ERROR IN mutations.py: these mutants do not compile, so nothing was tested\n" + "\n".join(broken))
        sys.exit(2)
    print(len(chosen), "mutants compile", flush=True)
    if "--build" in sys.argv:
        sys.exit()
    failures = [] if arguments else origin(work)
    for case, (detected, output) in zip(chosen, pool.map(lambda pair: run(pair[0], pair[1][0]), zip(chosen, built))):
        if detected:
            print("detected ", label(case), "→", case[-1], flush=True)
        else:
            failures.append(f"{label(case)}\n{output[-3000:]}")
if failures:
    raise SystemExit("NOT DETECTED\n" + "\n".join(failures))
print(len(chosen), "mutations detected")
