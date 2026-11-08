import Foundation

/// A Mac feature that has a page and is not built yet.
public struct PlannedFeature: Identifiable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let symbol: String
    public let summary: String

    public var menuTitle: String { String(localized: "\(title) (not working)") }

    public init(id: String, title: String, symbol: String, summary: String) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.summary = summary
    }
}
