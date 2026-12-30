package tech.intrador.tailterm.remote

import android.graphics.Bitmap
import android.view.View
import android.view.WindowManager
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconToggleButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import kotlin.math.roundToInt
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.R
import tech.intrador.tailterm.remoteinput.RemoteGestureMapper
import tech.intrador.tailterm.remoteinput.RemoteInputSink
import tech.intrador.tailterm.remoteinput.RemoteInsets
import tech.intrador.tailterm.remoteinput.RemoteSpecialKey
import tech.intrador.tailterm.remoteinput.RemoteViewport
import tech.intrador.tailterm.theme.spacing

/**
 * The active remote screen: the latest frame fitted on black, gestures mapped through the pure
 * viewport, the native IME capture and explicit Enter/Backspace keys, and the owner's
 * disconnect/keyboard/scroll controls. On edge-to-edge Android versions the IME overlays the
 * window, so the content makes room for it with imePadding; on versions that already resize the
 * window, the padding is skipped to avoid applying the keyboard inset twice.
 */
@Composable
internal fun RemoteViewer(
    machine: Machine,
    phase: RemotePhase.Active,
    frame: RemoteFrame?,
    viewModel: RemoteViewModel,
) {
    val viewportState = remember { mutableStateOf<RemoteViewport?>(null) }
    var viewSize by remember { mutableStateOf(IntSize.Zero) }
    var keyboardOpen by remember { mutableStateOf(false) }

    val frameWidth = frame?.width ?: phase.width
    val frameHeight = frame?.height ?: phase.height
    val bitmap = remember(frame) { frame?.let(::frameBitmap) }
    val frameReady = frame != null && bitmap != null
    val viewport = viewportState.value
    val needsImePadding = rememberImeNeedsPadding()

    LaunchedEffect(frameWidth, frameHeight, viewSize) {
        if (frameWidth > 0 && frameHeight > 0 && viewSize.width > 0 && viewSize.height > 0) {
            val current = viewportState.value
            viewportState.value = if (current != null &&
                current.frameWidth == frameWidth &&
                current.frameHeight == frameHeight
            ) {
                current.resized(viewSize.width.toFloat(), viewSize.height.toFloat())
            } else {
                RemoteViewport.fit(frameWidth, frameHeight, viewSize.width.toFloat(), viewSize.height.toFloat())
            }
        }
    }

    val sink = remember(viewModel) {
        object : RemoteInputSink {
            override fun pointer(x: Int, y: Int, buttons: Int) {
                viewModel.pointer(x, y, buttons)
            }

            override fun key(keysym: Int, pressed: Boolean) {
                viewModel.key(keysym, pressed)
            }
        }
    }
    val viewConfiguration = LocalViewConfiguration.current
    val mapper = remember(viewModel, sink, viewConfiguration) {
        RemoteGestureMapper(
            sink = sink,
            viewport = { viewportState.value },
            onViewportChange = { viewportState.value = it },
            touchSlop = viewConfiguration.touchSlop,
        )
    }
    val inputLabel = stringResource(R.string.remote_input_area, machine.name)
    val scrollBy: (Int) -> Unit = { steps ->
        val current = viewportState.value
        if (frameReady && current != null && viewSize.width > 0 && viewSize.height > 0) {
            mapper.scroll(viewSize.width / 2f, viewSize.height / 2f, steps)
        }
    }

    Column(
        Modifier
            .fillMaxSize()
            .then(if (needsImePadding) Modifier.imePadding() else Modifier),
    ) {
        Box(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .background(Color.Black)
                .clipToBounds()
                .onSizeChanged { viewSize = it }
                .semantics { contentDescription = inputLabel }
                .pointerInput(mapper, frameReady) {
                    if (!frameReady) return@pointerInput
                    try {
                        awaitPointerEventScope {
                            while (true) {
                                val event = awaitPointerEvent()
                                event.changes.forEach { change ->
                                    val id = change.id.value
                                    when {
                                        change.pressed && !change.previousPressed ->
                                            mapper.pointerDown(id, change.position.x, change.position.y)

                                        !change.pressed && change.previousPressed ->
                                            mapper.pointerUp(id, change.position.x, change.position.y)

                                        change.pressed && change.previousPressed &&
                                            change.position != change.previousPosition ->
                                            mapper.pointerMove(id, change.position.x, change.position.y)
                                    }
                                    val scroll = change.scrollDelta.y
                                    if (scroll != 0f) {
                                        mapper.scroll(
                                            change.position.x,
                                            change.position.y,
                                            if (scroll > 0f) 1 else -1,
                                        )
                                    }
                                }
                                event.changes.forEach { it.consume() }
                            }
                        }
                    } finally {
                        mapper.cancel()
                    }
                },
        ) {
            val image = bitmap
            val shown = viewport
            if (image != null && shown != null) {
                Canvas(Modifier.fillMaxSize()) {
                    val dstWidth = (shown.frameWidth * shown.scale).roundToInt().coerceAtLeast(1)
                    val dstHeight = (shown.frameHeight * shown.scale).roundToInt().coerceAtLeast(1)
                    drawImage(
                        image = image,
                        srcOffset = IntOffset.Zero,
                        srcSize = IntSize(shown.frameWidth, shown.frameHeight),
                        dstOffset = IntOffset(shown.offsetX.roundToInt(), shown.offsetY.roundToInt()),
                        dstSize = IntSize(dstWidth, dstHeight),
                        filterQuality = FilterQuality.Low,
                    )
                }
            } else {
                RemoteWaitingFirstFrame()
            }
            RemoteImeCapture(
                viewModel = viewModel,
                visible = keyboardOpen,
                modifier = Modifier.align(Alignment.TopStart),
            )
        }
        if (keyboardOpen) {
            RemoteSpecialKeysRow(onKey = viewModel::tapKey)
        }
        RemoteControlBar(
            keyboardOpen = keyboardOpen,
            frameReady = frameReady,
            onToggleKeyboard = { keyboardOpen = !keyboardOpen },
            onScrollUp = { scrollBy(-1) },
            onScrollDown = { scrollBy(1) },
            onDisconnect = viewModel::disconnect,
        )
    }
}

/**
 * Whether the IME overlays this window instead of resizing it. Edge-to-edge windows keep their
 * full height and expose the keyboard as WindowInsets.ime; windows resized by the platform already
 * lost the keyboard height from [LocalView].
 */
@Composable
private fun rememberImeNeedsPadding(): Boolean {
    val view = LocalView.current
    val context = LocalContext.current
    val density = LocalDensity.current
    val configuration = LocalConfiguration.current
    var rootHeight by remember(view) { mutableIntStateOf(view.height) }
    DisposableEffect(view) {
        val listener = View.OnLayoutChangeListener { _, _, top, _, bottom, _, _, _, _ ->
            val height = bottom - top
            if (height != rootHeight) rootHeight = height
        }
        view.addOnLayoutChangeListener(listener)
        onDispose { view.removeOnLayoutChangeListener(listener) }
    }
    val imeBottom = WindowInsets.ime.getBottom(density)
    val windowHeight = remember(context, configuration) {
        context.getSystemService(WindowManager::class.java).currentWindowMetrics.bounds.height()
    }
    return RemoteInsets.imeNeedsPadding(imeBottom, rootHeight, windowHeight)
}

private fun frameBitmap(frame: RemoteFrame): ImageBitmap? {
    if (frame.width <= 0 || frame.height <= 0) return null
    if (frame.pixels.size.toLong() < frame.width.toLong() * frame.height.toLong()) return null
    return runCatching {
        Bitmap.createBitmap(frame.pixels, frame.width, frame.height, Bitmap.Config.ARGB_8888).asImageBitmap()
    }.getOrNull()
}

@Composable
private fun RemoteWaitingFirstFrame() {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(
            modifier = Modifier.padding(MaterialTheme.spacing.xl),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.md),
        ) {
            CircularProgressIndicator(color = Color.White)
            Text(
                stringResource(R.string.remote_waiting_frames),
                style = MaterialTheme.typography.bodyMedium,
                color = Color.White,
                textAlign = TextAlign.Center,
            )
        }
    }
}

@Composable
private fun RemoteSpecialKeysRow(onKey: (RemoteSpecialKey) -> Unit) {
    Surface(color = MaterialTheme.colorScheme.surfaceContainer) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = MaterialTheme.spacing.sm, vertical = MaterialTheme.spacing.xs),
            horizontalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.xs),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                modifier = Modifier
                    .weight(1f)
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.xs),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                SpecialKey(stringResource(R.string.extra_key_escape)) { onKey(RemoteSpecialKey.Escape) }
                SpecialKey(stringResource(R.string.extra_key_tab)) { onKey(RemoteSpecialKey.Tab) }
                SpecialKey(stringResource(R.string.extra_key_left), stringResource(R.string.extra_key_left_label)) {
                    onKey(RemoteSpecialKey.Left)
                }
                SpecialKey(stringResource(R.string.extra_key_up), stringResource(R.string.extra_key_up_label)) {
                    onKey(RemoteSpecialKey.Up)
                }
                SpecialKey(stringResource(R.string.extra_key_down), stringResource(R.string.extra_key_down_label)) {
                    onKey(RemoteSpecialKey.Down)
                }
                SpecialKey(stringResource(R.string.extra_key_right), stringResource(R.string.extra_key_right_label)) {
                    onKey(RemoteSpecialKey.Right)
                }
                SpecialKey(stringResource(R.string.remote_key_delete)) { onKey(RemoteSpecialKey.Delete) }
            }
            SpecialKey(stringResource(R.string.remote_key_backspace)) { onKey(RemoteSpecialKey.Backspace) }
            SpecialKey(stringResource(R.string.remote_key_enter)) { onKey(RemoteSpecialKey.Enter) }
        }
    }
}

@Composable
private fun SpecialKey(
    label: String,
    description: String = label,
    onClick: () -> Unit,
) {
    TextButton(
        onClick = onClick,
        modifier = Modifier
            .heightIn(min = 48.dp)
            .semantics { contentDescription = description },
    ) {
        Text(label, maxLines = 1)
    }
}

@Composable
private fun RemoteControlBar(
    keyboardOpen: Boolean,
    frameReady: Boolean,
    onToggleKeyboard: () -> Unit,
    onScrollUp: () -> Unit,
    onScrollDown: () -> Unit,
    onDisconnect: () -> Unit,
) {
    Surface(color = MaterialTheme.colorScheme.surfaceContainerLow) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = MaterialTheme.spacing.sm, vertical = MaterialTheme.spacing.xs),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconToggleButton(
                checked = keyboardOpen,
                onCheckedChange = { onToggleKeyboard() },
            ) {
                Icon(
                    painterResource(R.drawable.session_symbol_keyboard),
                    contentDescription = stringResource(
                        if (keyboardOpen) R.string.remote_keyboard_hide else R.string.remote_keyboard_show,
                    ),
                )
            }
            IconButton(onClick = onScrollUp, enabled = frameReady) {
                Icon(
                    painterResource(R.drawable.remote_symbol_arrow_up),
                    contentDescription = stringResource(R.string.remote_scroll_up),
                )
            }
            IconButton(onClick = onScrollDown, enabled = frameReady) {
                Icon(
                    painterResource(R.drawable.session_symbol_arrow_downward),
                    contentDescription = stringResource(R.string.remote_scroll_down),
                )
            }
            Spacer(Modifier.weight(1f))
            TextButton(
                onClick = onDisconnect,
                modifier = Modifier.heightIn(min = 48.dp),
            ) {
                Text(stringResource(R.string.remote_disconnect))
            }
        }
    }
}
