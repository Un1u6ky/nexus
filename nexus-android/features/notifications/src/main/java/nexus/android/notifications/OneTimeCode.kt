package nexus.android.notifications

/** Same recognition rules as the desktop and iPad notification inbox. */
object OneTimeCode {
    private val hint = Regex("\\b(code|otp|pin|passcode|password|verification)\\b|код|парол|подтвержд", RegexOption.IGNORE_CASE)
    private val digits = Regex("(?<![\\d.,:/+\u0024€£₽-])(\\d{3}[ -]\\d{3}|\\d{4,8})(?![\\d:/-]|[.,]\\d|\\s?(₽|руб|р\\.|rub|usd|eur|\\\u0024|€|£))", RegexOption.IGNORE_CASE)

    fun find(text: String): String? {
        val word = hint.find(text) ?: return null
        val matches = digits.findAll(text).toList()
        val match = matches.firstOrNull { it.range.first >= word.range.first } ?: matches.firstOrNull() ?: return null
        return match.groupValues[1].filter(Char::isDigit)
    }
}
