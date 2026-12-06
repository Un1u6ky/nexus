package nexus.android.input

import android.content.Context
import android.graphics.Color
import android.os.Build
import android.text.InputType
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputConnectionWrapper
import android.view.inputmethod.InputMethodManager
import android.view.inputmethod.TextAttribute
import android.widget.EditText
import org.json.JSONObject

/** Hosts the system keyboard on the trackpad and forwards committed input to the Mac. */
internal class TrackpadKeyboard(context: Context) : EditText(context) {
    var send: (JSONObject) -> Unit = {}

    init {
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        setSingleLine()
        imeOptions = EditorInfo.IME_ACTION_DONE or EditorInfo.IME_FLAG_NO_EXTRACT_UI or
            EditorInfo.IME_FLAG_NO_FULLSCREEN or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
        background = null
        setTextColor(Color.TRANSPARENT)
        isCursorVisible = false
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        setOnEditorActionListener { _, action, key ->
            if (action == EditorInfo.IME_ACTION_DONE || key?.keyCode == KeyEvent.KEYCODE_ENTER) {
                if (key == null || key.action == KeyEvent.ACTION_DOWN) sendKey("enter")
                true
            } else false
        }
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        requestFocus()
        post {
            if (isAttachedToWindow) context.getSystemService(InputMethodManager::class.java)
                .showSoftInput(this, InputMethodManager.SHOW_IMPLICIT)
        }
    }

    override fun onDetachedFromWindow() {
        context.getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(windowToken, 0)
        super.onDetachedFromWindow()
    }

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? {
        val connection = super.onCreateInputConnection(outAttrs) ?: return null
        return object : InputConnectionWrapper(connection, false) {
            override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean {
                val handled = super.commitText(text, newCursorPosition)
                if (handled) forwardCommittedText()
                return handled
            }

            override fun commitText(text: CharSequence, newCursorPosition: Int, textAttribute: TextAttribute?): Boolean {
                val handled = if (Build.VERSION.SDK_INT >= 33) {
                    super.commitText(text, newCursorPosition, textAttribute)
                } else {
                    super.commitText(text, newCursorPosition)
                }
                if (handled) forwardCommittedText()
                return handled
            }

            override fun finishComposingText(): Boolean {
                val handled = super.finishComposingText()
                if (handled) forwardCommittedText()
                return handled
            }

            override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean =
                forwardBackspaces(beforeLength) || super.deleteSurroundingText(beforeLength, afterLength)

            override fun deleteSurroundingTextInCodePoints(beforeLength: Int, afterLength: Int): Boolean =
                forwardBackspaces(beforeLength) || super.deleteSurroundingTextInCodePoints(beforeLength, afterLength)
        }
    }

    override fun onKeyDown(keyCode: Int, keyEvent: KeyEvent): Boolean {
        if (keyCode == KeyEvent.KEYCODE_DEL && forwardBackspaces(1)) return true
        val handled = super.onKeyDown(keyCode, keyEvent)
        if (handled) forwardCommittedText()
        return handled
    }

    override fun onTextContextMenuItem(id: Int): Boolean {
        val handled = super.onTextContextMenuItem(id)
        if (handled) forwardCommittedText()
        return handled
    }

    private fun forwardBackspaces(count: Int): Boolean {
        if (!text.isNullOrEmpty() || count <= 0) return false
        repeat(count) { sendKey("backspace") }
        return true
    }

    private fun forwardCommittedText() {
        val input = text ?: return
        if (input.isEmpty() || BaseInputConnection.getComposingSpanStart(input) >= 0) return
        typing(input.toString()).forEach(send)
        input.clear()
    }

    private fun sendKey(key: String) {
        send(event("key").put("key", key))
    }
}
