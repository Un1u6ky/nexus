import Foundation

/// Finds the one-time code in a text message, so it can be copied without reading the whole message.
public enum OneTimeCode {
    private static let hint = try! NSRegularExpression(
        pattern: #"\b(code|otp|pin|passcode|password|verification)\b|код|парол|подтвержд"#,
        options: [.caseInsensitive]
    )
    /// Four to eight digits, or two groups of three. Not a part of a longer number, a date, a price, or a phone number.
    private static let digits = try! NSRegularExpression(
        pattern: #"(?<![\d.,:/+$€£₽-])(\d{3}[ -]\d{3}|\d{4,8})(?![\d:/-]|[.,]\d|\s?(₽|руб|р\.|rub|usd|eur|\$|€|£))"#,
        options: [.caseInsensitive]
    )

    public static func find(in text: String) -> String? {
        let whole = NSRange(text.startIndex..., in: text)
        guard let word = hint.firstMatch(in: text, range: whole) else { return nil }
        let found = digits.matches(in: text, range: whole)
        // "Your code is 123456" and "123456 is your code" are both common. The number after the word wins.
        guard let match = found.first(where: { $0.range.location >= word.range.location }) ?? found.first,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return text[range].filter(\.isNumber)
    }
}
