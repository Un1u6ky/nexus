package nexus.android.core

import android.content.Context
import java.util.Locale
import org.json.JSONObject

/**
 * The app language. The code writes English; this turns that English into Russian when Russian is chosen.
 * Keys are the English text with %@ for a text value and %lld for a number, the same keys as the Mac, iPhone,
 * and Windows tables. assets/localization/localize.py writes ru.json from ru.py and ru_android.py.
 */
object L {
    const val SYSTEM = "system"
    const val ENGLISH = "en"
    const val RUSSIAN = "ru"

    private const val PREFS = "nexus"
    private const val KEY = "language"

    /** What the person picked in Settings: system, en, or ru. */
    @Volatile var choice = SYSTEM
        private set

    /** The language in use: en or ru. */
    @Volatile var language = ENGLISH
        private set

    @Volatile private var table: LTable? = null
    private var loader: (() -> String?)? = null

    val isRussian: Boolean get() = language == RUSSIAN

    /** Reads the saved choice and finds the table. Call once when the process starts. */
    fun init(context: Context) {
        val app = context.applicationContext
        loader = { runCatching { app.assets.open("ru.json").bufferedReader().use { it.readText() } }.getOrNull() }
        choice = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, SYSTEM)?.takeIf { it == ENGLISH || it == RUSSIAN } ?: SYSTEM
        language = resolve(choice, Locale.getDefault())
    }

    /** Saves the choice. The window draws again in the new language. */
    fun choose(context: Context, value: String) {
        choice = if (value == ENGLISH || value == RUSSIAN) value else SYSTEM
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY, choice).apply()
        language = resolve(choice, Locale.getDefault())
    }

    fun resolve(choice: String, locale: Locale): String = when (choice) {
        ENGLISH -> ENGLISH
        RUSSIAN -> RUSSIAN
        else -> if (locale.language == "ru") RUSSIAN else ENGLISH
    }

    /** The text in the app language. Text that already has its values in it is matched against the keys with holes. */
    fun t(english: String): String = if (isRussian) russian().translate(english) else english

    /** A text with values: f("Send to %@", name). %@ takes any value, %lld a number, in the order they come. */
    fun f(english: String, vararg values: Any?): String = LTable.fill(if (isRussian) russian().exact(english) ?: english else english, values)

    /** For tests and for a table that came from elsewhere. */
    fun use(table: LTable, language: String) {
        this.table = table
        this.language = language
    }

    private fun russian(): LTable {
        table?.let { return it }
        synchronized(this) {
            table?.let { return it }
            val loaded = LTable.parse(loader?.invoke())
            table = loaded
            return loaded
        }
    }
}

/** Exact keys first, then keys with holes, then the parts of an "a · b" line one by one. */
class LTable(private val entries: Map<String, String>) {
    private val patterns: List<Triple<Regex, String, Int>> = entries.mapNotNull { (key, value) ->
        if (!HOLE.containsMatchIn(key)) return@mapNotNull null
        val parts = HOLE.split(key).map { Regex.escape(it) }
        val pattern = parts.joinToString("(.+?)", prefix = "^", postfix = "$")
        runCatching { Triple(Regex(pattern, RegexOption.DOT_MATCHES_ALL), value, key.length) }.getOrNull()
    }.sortedByDescending { it.third }
    private val cache = HashMap<String, String>()

    fun exact(key: String): String? = entries[key]

    fun translate(text: String): String {
        if (text.isEmpty()) return text
        synchronized(cache) { cache[text]?.let { return it } }
        val out = entries[text] ?: matched(text) ?: joined(text) ?: text
        synchronized(cache) {
            if (cache.size > 2000) cache.clear()
            cache[text] = out
        }
        return out
    }

    private fun matched(text: String): String? {
        for ((regex, template, _) in patterns) {
            val found = regex.matchEntire(text) ?: continue
            return fill(template, found.groupValues.drop(1).map { translate(it) }.toTypedArray())
        }
        return null
    }

    private fun joined(text: String): String? {
        if (!text.contains(" · ")) return null
        val parts = text.split(" · ")
        val turned = parts.map { entries[it] ?: matched(it) ?: it }
        return if (turned == parts) null else turned.joinToString(" · ")
    }

    companion object {
        val HOLE = Regex("%@|%lld")

        fun parse(json: String?): LTable {
            if (json.isNullOrEmpty()) return LTable(emptyMap())
            val body = runCatching { JSONObject(json) }.getOrNull() ?: return LTable(emptyMap())
            val map = HashMap<String, String>()
            body.keys().forEach { key -> map[key] = body.optString(key) }
            return LTable(map)
        }

        /** Puts the values into the holes in order. A hole without a value stays empty. */
        fun fill(template: String, values: Array<out Any?>): String {
            var index = 0
            return HOLE.replace(template) { values.getOrNull(index++)?.toString() ?: "" }
        }
    }
}
