import Foundation
import UIKit

/// A call a computer asked this iPhone to place. iOS shows its own Call prompt for a tel: link, so the
/// person always taps Call: no app can place a call by itself.
enum PhoneDial {
    static func url(for number: String) -> URL? {
        guard let clean = CallDial.clean(number) else { return nil }
        let digits = clean.filter { $0.isNumber || "+*#,;".contains($0) }
        guard !digits.isEmpty else { return nil }
        let escaped = digits.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "+,;"))) ?? digits
        return URL(string: "tel:" + escaped)
    }

    @MainActor
    static func call(_ number: String) -> Bool {
        guard let url = url(for: number), UIApplication.shared.canOpenURL(url) else { return false }
        UIApplication.shared.open(url)
        return true
    }
}
