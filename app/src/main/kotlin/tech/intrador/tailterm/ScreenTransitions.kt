package tech.intrador.tailterm

import android.animation.ValueAnimator
import androidx.activity.compose.BackHandler
import androidx.activity.compose.PredictiveBackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedContentTransitionScope
import androidx.compose.animation.ContentTransform
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.SeekableTransitionState
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.rememberTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import androidx.navigationevent.compose.LocalNavigationEventDispatcherOwner
import androidx.navigationevent.compose.rememberNavigationEventDispatcherOwner
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch

/**
 * Where system Back leads from the screen on show: [to] is the screen a predictive back gesture
 * previews, and [go] is the navigation that gets there, run once when Back commits.
 */
class ScreenBack<S : Any>(val to: S, val go: () -> Unit)

/**
 * Shows [screen] and moves between screens with Material's shared axis on X: forward slides in
 * from the end, a return to the screen Back leads to slides in from the start. System Back on a
 * screen with a [back] previews [ScreenBack.to] as the gesture moves, on Android 14 and later;
 * a cancelled gesture changes nothing. Older versions get the same transition once Back is
 * released. With the system's animations off, screens cut without motion and the gesture
 * previews nothing.
 *
 * A screen keeps priority for Back it handles itself (a discard prompt, the File browser's own
 * steps) through [ScreenBackHandler]: enabled, it wins over this host's handler, so no preview
 * starts. The preview is decided when a gesture starts, but its commit does what a plain Back
 * would do at release: if the screen's own handler has become enabled meanwhile, that handler
 * runs instead of [ScreenBack.go] and the preview eases back; failing that, a handler declared
 * as a commit fallback runs, which reads the screen's live state where composition may lag a
 * frame; if another screen is on show by then, the gesture does nothing. Either way exactly
 * one action runs. Only the settled screen receives Back and pointer input; a screen still
 * entering or leaving gets neither, so a tap or Back during a transition cannot act twice
 * (accessibility actions are not blocked).
 *
 * @param key Identifies a screen; states with equal keys are the same screen, so a change
 *   between them (another Session tab, say) cuts without a transition.
 */
@Composable
fun <S : Any> ScreenTransitions(
    screen: S,
    back: ScreenBack<S>?,
    key: (S) -> Any,
    modifier: Modifier = Modifier,
    content: @Composable (S) -> Unit,
) {
    val state = remember { SeekableTransitionState(screen) }
    val transition = rememberTransition(state, label = "screen")
    val latestBack by rememberUpdatedState(back)
    val latestScreen by rememberUpdatedState(screen)
    // Each screen's own Back handlers, by key, so a commit can do what a plain Back would.
    val ownBacks = remember { mutableMapOf<Any, OwnBack>() }
    // Where Back leads from each screen shown, by key, so a change can tell a return from a step.
    val backKeys = remember { mutableMapOf<Any, Any?>() }
    SideEffect {
        // Only screens on show or in a transition can start one, so no other key is kept.
        backKeys.keys.retainAll(setOf(key(screen), key(state.currentState), key(state.targetState)))
        backKeys[key(screen)] = back?.let { key(it.to) }
    }

    var gesture by remember { mutableStateOf<BackGesture<S>?>(null) }
    PredictiveBackHandler(enabled = back != null) { events ->
        val started = key(latestScreen)
        val preview = latestBack?.to
        // Read at each gesture: the owner can turn animations off at any time.
        val seek = preview != null && ValueAnimator.areAnimatorsEnabled()
        try {
            events.collect { event -> if (seek) gesture = BackGesture(preview, event.progress) }
            // The commit is a plain Back at release, run once: the screen's own handler if it has
            // taken Back back meanwhile (the preview then eases back), else its commit fallback,
            // else where Back leads now.
            // A gesture that outlived its screen does nothing.
            if (key(latestScreen) == started) {
                val own = ownBacks[started]?.current()
                if (own != null) own() else latestBack?.go?.invoke()
            }
            gesture = null
        } catch (cancelled: CancellationException) {
            gesture = null
            throw cancelled
        }
    }

    val running = gesture
    if (running != null) {
        LaunchedEffect(running) { state.seekTo(running.progress, running.to) }
    } else {
        LaunchedEffect(screen) {
            val cancelled = key(state.currentState) == key(screen) && key(state.targetState) != key(screen)
            when {
                cancelled -> {
                    // A cancelled gesture eases back from where it was left, then settles.
                    val duration = (state.fraction * DURATION_MILLIS).toInt()
                    val seeks = mutableListOf<Job>()
                    animate(state.fraction, 0f, animationSpec = tween(duration)) { value, _ ->
                        if (value > 0f) seeks += launch { state.seekTo(value) }
                    }
                    seeks.joinAll()
                    state.snapTo(screen)
                }
                key(state.targetState) == key(screen) && state.currentState == state.targetState ->
                    state.snapTo(screen)
                ValueAnimator.areAnimatorsEnabled() -> state.animateTo(screen)
                else -> state.snapTo(screen)
            }
        }
    }

    val slide = with(LocalDensity.current) { SLIDE_DISTANCE.roundToPx() }
    transition.AnimatedContent(
        modifier = modifier,
        transitionSpec = {
            when {
                gesture != null -> predictiveBack(slide)
                backKeys[key(initialState)] == key(targetState) -> sharedAxis(slide, forward = false)
                else -> sharedAxis(slide, forward = true)
            }
        },
        contentKey = key,
    ) { shown ->
        val settled = transition.currentState == transition.targetState && key(shown) == key(transition.targetState)
        // The screen's own Back handlers listen only while it is the settled one.
        val dispatcher = rememberNavigationEventDispatcherOwner(enabled = settled)
        val ownBack = remember { OwnBack() }
        val shownKey = key(shown)
        DisposableEffect(shownKey) {
            ownBacks[shownKey] = ownBack
            onDispose { if (ownBacks[shownKey] === ownBack) ownBacks.remove(shownKey) }
        }
        CompositionLocalProvider(
            LocalNavigationEventDispatcherOwner provides dispatcher,
            LocalOwnBack provides ownBack,
        ) {
            Box(Modifier.fillMaxSize()) {
                content(shown)
                if (!settled) {
                    Box(
                        Modifier.matchParentSize().pointerInput(Unit) {
                            awaitPointerEventScope {
                                while (true) awaitPointerEvent(PointerEventPass.Initial).changes.forEach { it.consume() }
                            }
                        },
                    )
                }
            }
        }
    }
}

private data class BackGesture<S>(val to: S, val progress: Float)

/**
 * A screen's own handler for system Back: a [BackHandler] that also tells the screen
 * transitions about itself, so a predictive back gesture that started while it was disabled
 * still runs it if it is enabled when the gesture commits. Use it for every conditional Back a
 * screen inside [ScreenTransitions] keeps to itself.
 *
 * @param commitFallback Run [onBack] at a commit even while disabled, in place of the host's
 *   [ScreenBack.go], when no handler of the screen is enabled. Only for an [onBack] that itself
 *   decides, from live state, between staying and leaving as the host would.
 */
@Composable
fun ScreenBackHandler(enabled: Boolean, commitFallback: Boolean = false, onBack: () -> Unit) {
    BackHandler(enabled = enabled, onBack = onBack)
    val owner = LocalOwnBack.current ?: return
    val entry = remember { OwnBack.Entry() }
    SideEffect {
        entry.enabled = enabled
        entry.commitFallback = commitFallback
        entry.onBack = onBack
    }
    DisposableEffect(owner, entry) {
        owner.entries += entry
        onDispose { owner.entries -= entry }
    }
}

/** The [ScreenBackHandler]s of one screen, in the order they were added. */
private class OwnBack {
    class Entry {
        var enabled = false
        var commitFallback = false
        var onBack: () -> Unit = {}
    }

    val entries = mutableListOf<Entry>()

    /** What a commit runs: the newest enabled handler, as the dispatcher picks, else a fallback. */
    fun current(): (() -> Unit)? =
        (entries.lastOrNull { it.enabled } ?: entries.lastOrNull { it.commitFallback })?.onBack
}

private val LocalOwnBack = staticCompositionLocalOf<OwnBack?> { null }

// Material 3 motion: shared axis at the medium2 duration with the emphasized easings; the
// outgoing screen fades over the first 30 %, the incoming one over the rest.
// https://m3.material.io/styles/motion/transitions/transition-patterns
// https://m3.material.io/styles/motion/easing-and-duration/tokens-specs
private const val DURATION_MILLIS = 300
private const val FADE_OUT_MILLIS = 90
private val SLIDE_DISTANCE = 30.dp
private val Emphasized = CubicBezierEasing(0.2f, 0f, 0f, 1f)
private val EmphasizedDecelerate = CubicBezierEasing(0.05f, 0.7f, 0.1f, 1f)
private val EmphasizedAccelerate = CubicBezierEasing(0.3f, 0f, 0.8f, 0.15f)

private fun <S> AnimatedContentTransitionScope<S>.sharedAxis(slide: Int, forward: Boolean): ContentTransform {
    val sign = if (forward) 1 else -1
    val enter = slideInHorizontally(tween(DURATION_MILLIS, easing = Emphasized)) { sign * slide } +
        fadeIn(tween(DURATION_MILLIS - FADE_OUT_MILLIS, delayMillis = FADE_OUT_MILLIS, easing = EmphasizedDecelerate))
    val exit = slideOutHorizontally(tween(DURATION_MILLIS, easing = Emphasized)) { -sign * slide } +
        fadeOut(tween(FADE_OUT_MILLIS, easing = EmphasizedAccelerate))
    // A return draws the screen being left on top, as the one that came forward to cover the other.
    return (enter togetherWith exit).apply { targetContentZIndex = if (forward) 1f else -1f }
}

/**
 * Seeked by the gesture's progress: the screen being left shrinks and fades on top while the one
 * behind slides in from the start, so the preview shows where Back leads.
 */
private fun <S> AnimatedContentTransitionScope<S>.predictiveBack(slide: Int): ContentTransform {
    val enter = slideInHorizontally(tween(DURATION_MILLIS)) { -slide } + fadeIn(tween(DURATION_MILLIS))
    val exit = scaleOut(tween(DURATION_MILLIS), targetScale = 0.9f) + fadeOut(tween(DURATION_MILLIS))
    return (enter togetherWith exit).apply { targetContentZIndex = -1f }
}
