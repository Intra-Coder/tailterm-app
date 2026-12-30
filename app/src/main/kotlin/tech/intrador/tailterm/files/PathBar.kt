package tech.intrador.tailterm.files

import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.rememberTextFieldState
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import tech.intrador.tailterm.R
import tech.intrador.tailterm.theme.spacing

/**
 * Where the owner is: the breadcrumb with its "Editar caminho" control, or, in its place while
 * the owner types a path, the path entry. The row is there before the first folder is listed, so
 * nothing below it shifts, and when that listing fails its control is the way to another folder.
 */
@Composable
internal fun PathBar(state: FileBrowserState, viewModel: FilesViewModel) {
    val entry = state.pathEntry
    if (entry != null) {
        PathEntry(
            entry = entry,
            // Only a typed path's failure belongs here; a folder's or file's stays in the banner.
            failure = state.listingFailure?.takeIf { it.target.kind == FileBrowserTargetKind.PATH },
            enabled = state.canBrowse,
            onJump = viewModel::jumpTo,
            onRetry = viewModel::retryListing,
            onDismiss = viewModel::dismissPathEntry,
        )
    } else {
        Row(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = MaterialTheme.spacing.xs),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.weight(1f)) {
                if (state.breadcrumbs.isNotEmpty()) {
                    Breadcrumb(
                        segments = state.breadcrumbs,
                        enabled = state.canBrowse,
                        onGoTo = viewModel::goTo,
                        onReload = viewModel::refresh,
                    )
                }
            }
            // The first listing closes an entry opened before it, so typing starts only after it ends.
            val firstListing = state.loading && state.path.isEmpty()
            IconButton(onClick = viewModel::openPathEntry, enabled = state.canBrowse && !firstListing) {
                Icon(
                    painterResource(R.drawable.ic_edit),
                    contentDescription = stringResource(R.string.files_path_edit),
                )
            }
        }
    }
}

/**
 * The crumbs from the root to the folder on screen. Reversed scrolling makes the end the resting
 * position, and a new path starts a new scroll state, so every navigation lands showing the
 * current folder however deep it is. A crumb above the current one climbs to its folder; the
 * current one reads as "here" and reloads the listing, which is not a step for Back. The
 * separators are silent for TalkBack.
 */
@Composable
private fun Breadcrumb(
    segments: List<BreadcrumbSegment>,
    enabled: Boolean,
    onGoTo: (String) -> Unit,
    onReload: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val scroll = remember(segments.last().path) { ScrollState(0) }
    // Inside the scroll a crumb could grow without bound, so each label is capped by the width
    // measured here, before the scroll: the current folder never exceeds the viewport (a long
    // name is shortened in the middle, its full name still read by TalkBack), and a long folder
    // above it takes at most half, so the current one stays in view.
    BoxWithConstraints(modifier) {
        val currentMax = (maxWidth - SeparatorWidth).coerceAtLeast(32.dp)
        val aboveMax = (maxWidth / 2 - SeparatorWidth).coerceAtLeast(32.dp)
        Row(
            Modifier.horizontalScroll(scroll, reverseScrolling = true),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            segments.forEachIndexed { index, segment ->
                if (index > 0) {
                    Text(
                        "›",
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        textAlign = TextAlign.Center,
                        modifier = Modifier
                            .width(SeparatorWidth)
                            .clearAndSetSemantics {},
                    )
                }
                val name = if (segment.path == "/") stringResource(R.string.files_breadcrumb_root) else segment.label
                val here = stringResource(R.string.files_breadcrumb_current)
                Box(
                    Modifier
                        .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                        .clip(MaterialTheme.shapes.medium)
                        .clickable(
                            enabled = enabled,
                            onClickLabel = if (segment.current) stringResource(R.string.files_breadcrumb_reload) else null,
                            role = Role.Button,
                        ) { if (segment.current) onReload() else onGoTo(segment.path) }
                        .semantics(mergeDescendants = true) {
                            contentDescription = name
                            if (segment.current) stateDescription = here
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        segment.label,
                        color = when {
                            segment.current -> MaterialTheme.colorScheme.onSurface
                            enabled -> MaterialTheme.colorScheme.primary
                            else -> MaterialTheme.colorScheme.onSurfaceVariant
                        },
                        style = if (segment.current) {
                            MaterialTheme.typography.titleMedium
                        } else {
                            MaterialTheme.typography.bodyLarge
                        },
                        maxLines = 1,
                        overflow = TextOverflow.MiddleEllipsis,
                        modifier = Modifier
                            .padding(horizontal = MaterialTheme.spacing.sm)
                            .widthIn(max = if (segment.current) currentMax else aboveMax),
                    )
                }
            }
        }
    }
}

/** The width of the "›" between crumbs; each label's cap leaves room for one. */
private val SeparatorWidth = 16.dp

/**
 * The path entry in the breadcrumb's place: prefilled with the path it opened on, selected and
 * focused, with a keyboard for paths, and with cancel and confirm inside the field. The owner's
 * typing survives a failure and a reload of the folder; a typed path's error sits on the field,
 * naming the path, with the retry, which is also what reconnects after a dropped connection.
 */
@Composable
private fun PathEntry(
    entry: PathEntryState,
    failure: FileBrowserFailure?,
    enabled: Boolean,
    onJump: (String) -> Unit,
    onRetry: () -> Unit,
    onDismiss: () -> Unit,
) {
    val field = rememberTextFieldState(entry.prefilledPath, TextRange(0, entry.prefilledPath.length))
    val focus = remember { FocusRequester() }
    LaunchedEffect(focus) { focus.requestFocus() }
    Column(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.sm),
    ) {
        OutlinedTextField(
            state = field,
            label = { Text(stringResource(R.string.files_path_label)) },
            leadingIcon = {
                IconButton(onClick = onDismiss) {
                    Icon(
                        painterResource(R.drawable.ic_close),
                        contentDescription = stringResource(R.string.files_path_cancel),
                    )
                }
            },
            trailingIcon = {
                FilledIconButton(
                    onClick = { onJump(field.text.toString()) },
                    enabled = enabled && field.text.isNotBlank(),
                    shape = MaterialTheme.shapes.medium,
                ) {
                    Icon(
                        painterResource(R.drawable.files_arrow_forward),
                        contentDescription = stringResource(R.string.files_path_confirm),
                    )
                }
            },
            lineLimits = TextFieldLineLimits.SingleLine,
            shape = MaterialTheme.shapes.medium,
            enabled = enabled,
            isError = failure != null,
            supportingText = failure?.let {
                {
                    Text(
                        listingFailureText(it),
                        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    )
                }
            },
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.None,
                autoCorrectEnabled = false,
                keyboardType = KeyboardType.Uri,
                imeAction = ImeAction.Go,
            ),
            onKeyboardAction = { onJump(field.text.toString()) },
            modifier = Modifier
                .fillMaxWidth()
                .focusRequester(focus),
        )
        if (failure != null) {
            TextButton(onClick = onRetry, enabled = enabled) { Text(stringResource(R.string.files_retry)) }
        }
    }
}
