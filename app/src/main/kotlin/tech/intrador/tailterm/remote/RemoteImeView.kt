package tech.intrador.tailterm.remote

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Color
import android.os.Build
import android.text.InputType
import android.util.TypedValue
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputConnectionWrapper
import android.view.inputmethod.InputMethodManager
import android.view.inputmethod.TextAttribute
import android.widget.EditText
import androidx.annotation.RequiresApi
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import tech.intrador.tailterm.remoteinput.RemoteImeKey
import tech.intrador.tailterm.remoteinput.RemoteImeKeyAction
import tech.intrador.tailterm.remoteinput.RemoteImeRouter

private const val IME_ANCHOR = " "

/**
 * One invisible native editor keeps the IME's sole InputConnection alive. Its base text is a
 * single anchor character, and the wrapper intercepts every modifying IME call, so the IME cannot
 * silently mutate a local buffer: committed text, composition, editor actions, key events and
 * deleteSurroundingText all reach [RemoteImeRouter] exactly once.
 */
@SuppressLint("ViewConstructor")
internal class RemoteImeEditText(
    context: Context,
    private val router: RemoteImeRouter,
) : EditText(context) {
    init {
        background = null
        setPadding(0, 0, 0, 0)
        setTextColor(Color.TRANSPARENT)
        setHighlightColor(Color.TRANSPARENT)
        isCursorVisible = false
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 1f)
        isFocusable = true
        isFocusableInTouchMode = true
        setShowSoftInputOnFocus(true)
        importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        isSaveEnabled = false
        resetAnchor()
        setSingleLine(true)
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        imeOptions = IME_OPTIONS
    }

    fun resetAnchor() {
        setText(IME_ANCHOR)
        setSelection(IME_ANCHOR.length)
    }

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? {
        val base = super.onCreateInputConnection(outAttrs) ?: return null
        outAttrs.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        outAttrs.imeOptions = IME_OPTIONS
        return wrapRemoteIme(base, router)
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean =
        routeImeKeyEvent(event, router) || super.onKeyDown(keyCode, event)

    override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean =
        routeImeKeyEvent(event, router) || super.onKeyUp(keyCode, event)

    private companion object {
        const val IME_OPTIONS = EditorInfo.IME_ACTION_DONE or
            EditorInfo.IME_FLAG_NO_EXTRACT_UI or
            EditorInfo.IME_FLAG_NO_FULLSCREEN or
            EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
    }
}

private fun wrapRemoteIme(base: InputConnection, router: RemoteImeRouter): InputConnection =
    when {
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE -> Api34RemoteImeConnection(base, router)
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU -> Api33RemoteImeConnection(base, router)
        else -> RemoteImeConnection(base, router)
    }

private open class RemoteImeConnection(
    target: InputConnection,
    protected val router: RemoteImeRouter,
) : InputConnectionWrapper(target, false) {
    override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean {
        if (text != null) router.commitText(text)
        return true
    }

    override fun setComposingText(text: CharSequence?, newCursorPosition: Int): Boolean {
        router.setComposingText(text?.toString().orEmpty())
        return true
    }

    override fun finishComposingText(): Boolean {
        router.finishComposingText()
        return true
    }

    override fun setComposingRegion(start: Int, end: Int): Boolean {
        router.setComposingRegion(start, end)
        return true
    }

    override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
        router.deleteSurroundingText(beforeLength, afterLength)
        return true
    }

    override fun deleteSurroundingTextInCodePoints(beforeLength: Int, afterLength: Int): Boolean {
        router.deleteSurroundingTextInCodePoints(beforeLength, afterLength)
        return true
    }

    override fun performEditorAction(editorAction: Int): Boolean {
        router.performEditorAction()
        return true
    }

    override fun sendKeyEvent(event: KeyEvent?): Boolean {
        if (event != null) routeImeKeyEvent(event, router)
        return true
    }
}

@RequiresApi(Build.VERSION_CODES.TIRAMISU)
private open class Api33RemoteImeConnection(
    target: InputConnection,
    router: RemoteImeRouter,
) : RemoteImeConnection(target, router) {
    override fun commitText(text: CharSequence, newCursorPosition: Int, textAttribute: TextAttribute?): Boolean {
        router.commitText(text)
        return true
    }

    override fun setComposingText(text: CharSequence, newCursorPosition: Int, textAttribute: TextAttribute?): Boolean {
        router.setComposingText(text)
        return true
    }

    override fun setComposingRegion(start: Int, end: Int, textAttribute: TextAttribute?): Boolean {
        router.setComposingRegion(start, end)
        return true
    }
}

@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
private class Api34RemoteImeConnection(
    target: InputConnection,
    router: RemoteImeRouter,
) : Api33RemoteImeConnection(target, router) {
    override fun replaceText(
        start: Int,
        end: Int,
        text: CharSequence,
        newCursorPosition: Int,
        textAttribute: TextAttribute?,
    ): Boolean {
        router.replaceText(start, end, text)
        return true
    }
}

private fun routeImeKeyEvent(event: KeyEvent, router: RemoteImeRouter): Boolean {
    val mapped = when (event.keyCode) {
        KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> RemoteImeKey.Enter
        KeyEvent.KEYCODE_DEL -> RemoteImeKey.Backspace
        KeyEvent.KEYCODE_FORWARD_DEL -> RemoteImeKey.Delete
        else -> null
    }
    if (mapped != null) {
        val action = if (event.action == KeyEvent.ACTION_UP) RemoteImeKeyAction.Up else RemoteImeKeyAction.Down
        router.keyEvent(mapped, action)
        return true
    }
    if (event.action == KeyEvent.ACTION_DOWN) {
        val unicode = event.getUnicodeChar(event.metaState)
        if (unicode != 0) {
            val char = unicode.toChar()
            if (char == '\n' || char == '\r') router.performEditorAction() else router.commitText(char.toString())
            return true
        }
    }
    return false
}

@Composable
internal fun RemoteImeCapture(
    viewModel: RemoteViewModel,
    visible: Boolean,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val router = viewModel.ime
    val input = remember(context, router) { RemoteImeEditText(context, router) }
    val imm = remember(context) { context.getSystemService(InputMethodManager::class.java) }

    AndroidView(
        factory = { input },
        modifier = modifier.size(1.dp),
    )

    LaunchedEffect(visible, input) {
        if (visible) {
            input.resetAnchor()
            input.requestFocus()
            input.post {
                input.requestFocus()
                imm.showSoftInput(input, 0)
            }
        } else {
            input.clearFocus()
            input.resetAnchor()
            router.clearComposition()
            imm.hideSoftInputFromWindow(input.windowToken, 0)
        }
    }

    DisposableEffect(input) {
        onDispose {
            input.clearFocus()
            router.clearComposition()
            imm.hideSoftInputFromWindow(input.windowToken, 0)
        }
    }
}
