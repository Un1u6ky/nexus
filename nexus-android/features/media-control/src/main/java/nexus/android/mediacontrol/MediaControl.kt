package nexus.android.mediacontrol

import android.content.Context
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.media.MediaMetadata
import android.view.KeyEvent

/** The media keys a computer takes: play-pause, next, previous. */
object MediaKeys {
    fun action(keyCode: Int): String? = when (keyCode) {
        KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, KeyEvent.KEYCODE_MEDIA_PLAY, KeyEvent.KEYCODE_MEDIA_PAUSE, KeyEvent.KEYCODE_HEADSETHOOK -> "play-pause"
        KeyEvent.KEYCODE_MEDIA_NEXT -> "next"
        KeyEvent.KEYCODE_MEDIA_PREVIOUS -> "previous"
        else -> null
    }
}

/**
 * The lock screen and headset controls while this phone plays a computer's sound. Android lets an app control
 * only its own player, so the buttons go back to the computer as its media keys.
 */
class ComputerMediaSession(context: Context) {
    private val session = MediaSession(context.applicationContext, "Nexus")
    var onAction: ((String) -> Unit)? = null

    init {
        session.setCallback(object : MediaSession.Callback() {
            override fun onPlay() { onAction?.invoke("play-pause") }
            override fun onPause() { onAction?.invoke("play-pause") }
            override fun onSkipToNext() { onAction?.invoke("next") }
            override fun onSkipToPrevious() { onAction?.invoke("previous") }
        })
    }

    fun show(title: String, source: String) {
        session.setMetadata(
            MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, title)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, source)
                .build(),
        )
        session.setPlaybackState(
            PlaybackState.Builder()
                .setActions(PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_SKIP_TO_NEXT or PlaybackState.ACTION_SKIP_TO_PREVIOUS)
                .setState(PlaybackState.STATE_PLAYING, PlaybackState.PLAYBACK_POSITION_UNKNOWN, 1f)
                .build(),
        )
        session.isActive = true
    }

    /** The token the playback notification uses, so its buttons reach this session. */
    val token: MediaSession.Token get() = session.sessionToken

    fun hide() {
        session.isActive = false
    }

    fun release() {
        session.release()
    }
}
