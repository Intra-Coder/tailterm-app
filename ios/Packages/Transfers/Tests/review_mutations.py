"""Run RV1–RV10 and preview lifetime regressions against the same green build used by the contract."""
from pathlib import Path
import runpy

contract = Path(__file__).resolve().parents[4] / "contracts/Transfers/mutations.py"
runner = runpy.run_path(str(contract))
cases = [
    # RV1–3. Gate a preview on a previous visit state or keep a failed reader.
    ("previewPool", "Previews", "guard !terminal, !Task.isCancelled",
     "guard !terminal, state.phase != .idle, !Task.isCancelled"),
    ("previewPool", "Previews", "if case .failure = download.result, previews.tasks",
     "if case .failure(.cancelled) = download.result, previews.tasks"),
    ("previewPool", "Previews", "return try download.result.get()",
     "if case .failure(.dropped) = download.result { throw .cancelled }; return try download.result.get()"),
    # RV4–5. Reject the next batch during cleanup, lose a cancellation, or
    # let an individual failure invalidate all the other previews.
    ("cancelBatch", "Previews", "if previews.draining != nil {",
     "if previews.draining != nil { throw .cancelled }; if previews.draining != nil {"),
    ("cancelBatch", "Previews", "guard resume, id === previews.batch, !terminal, !Task.isCancelled else",
     "guard resume || !terminal else"),
    ("cancelBatch", "Previews", "previews.batch = Previews.Batch()",
     "if let draining = previews.draining { return draining }; previews.batch = Previews.Batch()"),
    ("previewPool", "Previews", "return try download.result.get()",
     "if case .failure(.dropped) = download.result { await send(.ended(.dropped)) }; return try download.result.get()"),
    # RV6. Leave A selected while the cancellation or replacement is joining.
    ("lastBlock", "Transfers", "current = nil\n        case .close:", "break\n        case .close:"),
    ("lastBlock", "Transfers", "current = next", "if operation == nil { current = next }"),
    ("lastBlock", "Transfers", "attempt += 1", "if operation == nil { attempt += 1 }"),
    # RV7–8. Drop the identity result, or let a stale ordinary result affect B.
    ("mismatchEndsVisit", "Transfers", "if case .failure(.identityMismatch) = result {",
     "if id == generation, case .failure(.identityMismatch) = result {"),
    ("mismatchEndsVisit", "Transfers", "if case .failure(.identityMismatch) = download.result {",
     "if false, case .failure(.identityMismatch) = download.result {"),
    ("mismatchEndsVisit", "Download", "if await worker.value { await lostIdentity() }", "_ = await worker.value"),
    ("mismatchEndsVisit", "Previews", "lostIdentity: identityHandler", "lostIdentity: {}"),
    ("mismatchEndsVisit", "Previews", "await send(.ended(.identityMismatch))\n            throw state.phase",
     "await cancelPreviews()\n            throw state.phase"),
    ("errorsAndRetry", "Transfers", "guard id == generation else { return }\n            reconnecting = false",
     "guard id == generation else { disconnected = true; return }\n            reconnecting = false"),
    ("mismatchEndsVisit", "Transfers", "guard !terminal, generation == id, reconnecting",
     "guard generation == id, reconnecting"),
    ("lastBlock", "Transfers", "guard id == generation else { return }\n            reconnecting = false",
     "guard id == generation else { disconnected = false; return }\n            reconnecting = false"),
    # RV9. Repeat through the current visit exactly once.
    ("errorsAndRetry", "Transfers", "retryConnection = disconnected", "retryConnection = false"),
]

# Second review. Keep the four independent fault injections from the report.
preview_cases = [
    ("cancelBatch", "Previews", "for request in previews.waiting { request.resume(returning: false) }",
     "// lost wakeup"),
    ("cancelBatch", "Previews", "previews.releaseSlot(); return cancelled", "return cancelled"),
    ("mismatchEndsVisit", "Transfers", "if case .success(let url) = download.result { await cache.remove(url) }",
     "// orphaned file"),
    ("mismatchEndsVisit", "Transfers", "if case .failure(.identityMismatch) = download.result {\n            if !terminal { await mismatch() }",
     "if case .failure(.identityMismatch) = download.result {\n            await mismatch()"),
    ("visitReasonAndRetry", "Transfers", "if case .failed = state.phase { end = state.phase }",
     "if case .failed = state.phase { end = .failed(failure) }"),
    # A batch keeps its first reason, including across nested cleanup.
    ("cancelBatch", "Previews", "if reason == .cancelled || reason == .identityMismatch {",
     "if previews.draining == nil && (reason == .cancelled || reason == .identityMismatch) {"),
    ("cancelBatch", "Previews", "previews.batch.reason = reason", "previews.batch.reason = .cancelled"),
    ("cancelBatch", "Previews", "guard id === previews.batch, !terminal else { throw id.reason }",
     "guard id === previews.batch, !terminal else { throw .cancelled }"),
    ("cancelBatch", "Previews", "!Task.isCancelled else { throw id.reason }",
     "!Task.isCancelled else { throw .cancelled }"),
    ("cancelBatch", "Previews", "reason == .cancelled || reason == .identityMismatch", "true"),
    ("cancelBatch", "Previews", "reason == .cancelled || reason == .identityMismatch", "reason == .cancelled"),
    ("cancelBatch", "Previews", "previews.retired.append(contentsOf: previews.delivered.values)",
     "// leave borrowed URLs behind"),
    ("cancelBatch", "Previews", "throw state.phase == .closed ? .cancelled : .identityMismatch",
     "throw .identityMismatch"),
    ("cancelBatch", "Transfers", "if disconnected { await retirePreviews(failure).value }",
     "if disconnected { await cancelPreviews() }"),
    ("previewPool", "Transfers", "await retirePreviews(failure).value\n                return",
     "await cancelPreviews()\n                return"),
]

if __name__ == "__main__":
    runner["green"]()
    with runner["ThreadPoolExecutor"](max_workers=2) as pool:
        list(pool.map(runner["check"], cases + preview_cases))
    runner["green"]()
