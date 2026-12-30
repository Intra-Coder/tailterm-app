# The phone keeps the editor's unsaved text

Status: accepted (owner's decision, 2026-12-24)

Text typed in the file browser's editor lived in memory only, so it was lost whenever Android ended the app in the background. The app now keeps a copy of unsaved text on the phone. The owner accepted it in these words: "O texto volta ao reabrir; uma cópia fica na área privada do app até você salvar ou descartar".

This is the only store that keeps the content of the owner's files; every other one holds public data (`CODING_STANDARDS.md`, Security). The download cache also holds file content, but the app empties it at every start.

- **What is kept.** The text, with the version and line format of the file it was typed over, by `Machine.name` and absolute path. It is written at most once a second while typing, off the main thread, and at once when the visit ends.
- **When it is forgotten.** After a save that succeeded, when the owner discards it or reloads the Machine's text, when the text is typed back to what the Machine holds, and when the Machine is removed. A failed save keeps it, and so does a visit that ends without a choice, such as the app being swiped away.
- **When it comes back.** On opening the same file on the same Machine, under a notice that it is a recovered draft, with a way to discard it. A draft equal to the file is dropped: that save had finished.
- **A file changed since.** The draft is saved over the version it was typed over, so the version check of ADR 0002 refuses it and the editor shows its usual conflict warning. Only discarding, reloading or overwriting settles it, never typing: a draft edited by hand into the Machine's text warns once more than needed.
- **Where.** A DataStore file in `noBackupFilesDir`. `allowBackup="false"` alone is not enough: on Android 12 and later some manufacturers' device-to-device transfers ignore it for apps that target API 31 or higher (https://developer.android.com/about/versions/12/behavior-changes-12#backup-restore).
- **When it cannot be read.** The file opens as if there were no draft.

## Accepted limits

- A draft is only offered when its file opens. If the file is deleted, grows past 1 MiB or stops being UTF-8 text, the draft stays on the phone out of reach until the file opens again or the Machine is removed.
- Only a manual Machine can be removed. Drafts of a Machine a Seed reports go only when saved or discarded.
- If the app dies while being used, up to the last second of typing is lost.
