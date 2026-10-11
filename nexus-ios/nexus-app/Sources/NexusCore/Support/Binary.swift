import Foundation

public enum ByteFormat {
    public static func format(_ bytes: Int64) -> String {
        let value = Double(bytes)
        if bytes < 1_000 {
            return "\(bytes) B"
        }
        if bytes < 1_000_000 {
            return String(format: "%.1f KB", value / 1_000)
        }
        if bytes < 1_000_000_000 {
            return String(format: "%.1f MB", value / 1_000_000)
        }
        return String(format: "%.2f GB", value / 1_000_000_000)
    }
}
