package tech.intrador.tailterm.files

import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import tech.intrador.tailterm.R

/** Where a Remote files error reached the owner; the message names what failed there. */
internal enum class ErrorContext {
    /** Listing a folder or jumping to a path. */
    LISTING,

    /** Downloading an image for the image viewer. */
    IMAGE,

    /** Downloading a file to hand to another app. */
    OPEN_EXTERNALLY,

    /** Reading a file into the editor, or reloading it. */
    EDITOR_READ,

    /** Saving the editor's text. */
    EDITOR_SAVE,
}

@Composable
internal fun remoteFilesErrorText(error: RemoteFilesError, context: ErrorContext, target: String): String =
    stringResource(R.string.files_error_with_target, target, remoteFilesErrorText(error, context))

/**
 * The owner's message for [error] in [context]: the one place a [RemoteFilesError] becomes text.
 * A missing file, a refused read, a dropped download and a changed host key read the same
 * wherever they happen; the rest says what could not be done.
 */
@Composable
internal fun remoteFilesErrorText(error: RemoteFilesError, context: ErrorContext): String = when (error) {
    RemoteFilesError.NotFound -> when (context) {
        ErrorContext.LISTING -> stringResource(R.string.files_error_not_found)
        ErrorContext.IMAGE, ErrorContext.OPEN_EXTERNALLY -> stringResource(R.string.files_error_file_gone)
        ErrorContext.EDITOR_READ, ErrorContext.EDITOR_SAVE -> stringResource(R.string.files_editor_not_found)
    }

    RemoteFilesError.PermissionDenied -> when (context) {
        ErrorContext.LISTING -> stringResource(R.string.files_error_permission)
        ErrorContext.EDITOR_SAVE -> stringResource(R.string.files_editor_save_permission)
        ErrorContext.IMAGE, ErrorContext.OPEN_EXTERNALLY, ErrorContext.EDITOR_READ ->
            stringResource(R.string.files_error_file_read_permission)
    }

    is RemoteFilesError.Disconnected -> when (context) {
        ErrorContext.LISTING -> stringResource(R.string.files_error_listing_disconnected)
        ErrorContext.EDITOR_READ -> stringResource(R.string.files_error_disconnected)
        ErrorContext.IMAGE, ErrorContext.OPEN_EXTERNALLY ->
            stringResource(R.string.files_error_download_disconnected)
        ErrorContext.EDITOR_SAVE -> stringResource(R.string.files_editor_save_disconnected)
    }

    is RemoteFilesError.HostKeyMismatch -> stringResource(R.string.reason_host_key_mismatch)

    RemoteFilesError.NotText ->
        if (context == ErrorContext.EDITOR_READ) stringResource(R.string.files_editor_not_text) else failedText(context)

    is RemoteFilesError.TooLarge -> when (context) {
        // Round up so a size just over the limit never displays as 1.0 MiB.
        ErrorContext.EDITOR_READ -> stringResource(R.string.files_editor_too_large, sizeAboveLimitText(error.size))
        ErrorContext.EDITOR_SAVE -> stringResource(R.string.files_editor_save_too_large, sizeAboveLimitText(error.size))
        else -> failedText(context)
    }

    RemoteFilesError.Conflict ->
        if (context == ErrorContext.EDITOR_SAVE) stringResource(R.string.files_editor_conflict_text) else failedText(context)

    is RemoteFilesError.Failure -> failedText(context)
}

/** What could not be done in [context], for an error with no message of its own there. */
@Composable
private fun failedText(context: ErrorContext): String = when (context) {
    ErrorContext.LISTING -> stringResource(R.string.files_error_generic)
    ErrorContext.IMAGE -> stringResource(R.string.files_image_error_generic)
    ErrorContext.OPEN_EXTERNALLY -> stringResource(R.string.files_pdf_error_generic)
    ErrorContext.EDITOR_READ -> stringResource(R.string.files_editor_read_failed)
    ErrorContext.EDITOR_SAVE -> stringResource(R.string.files_editor_save_failed)
}

@Composable
internal fun listingFailureText(failure: FileBrowserFailure): String =
    remoteFilesErrorText(failure.error, ErrorContext.LISTING, fileBrowserTargetText(failure.target))

@Composable
internal fun fileBrowserTargetText(target: FileBrowserTarget): String {
    val label = when (target.kind) {
        FileBrowserTargetKind.FOLDER -> R.string.files_error_target_folder
        FileBrowserTargetKind.PATH -> R.string.files_error_target_path
        FileBrowserTargetKind.FILE -> R.string.files_error_target_file
        FileBrowserTargetKind.LINK -> R.string.files_error_target_link
    }
    return stringResource(label, target.path)
}
