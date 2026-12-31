import Foundation

public struct Item: Identifiable, Hashable, Sendable {
    /// `PHAsset.localIdentifier`
    public let id: String
    public let created: Date?

    public init(id: String, created: Date?) {
        self.id = id
        self.created = created
    }

    /// Undated last. Ties go by id, so the order is the same in every snapshot.
    static func newestFirst(_ a: Item, _ b: Item) -> Bool {
        switch (a.created, b.created) {
        case let (dateA?, dateB?) where dateA != dateB: dateA > dateB
        case (_?, nil): true
        case (nil, _?): false
        default: a.id < b.id
        }
    }
}

public struct Month: Identifiable, Sendable {
    /// "2026-12", or "undated"
    public let id: String
    /// First moment of the month; nil for "undated"
    public let start: Date?
    /// Newest first
    public let items: [Item]
}

/// One reading of the photo library, grouped by month.
public struct LibrarySnapshot: Sendable {
    /// Newest first, "undated" last
    public let months: [Month]
    private let byID: [String: Item]

    /// Sorts and groups: call it off the main thread.
    public init(_ items: [Item] = [], calendar: Calendar = .current) {
        var groups: [(start: Date, items: [Item])] = []
        var undated: [Item] = []
        for item in items.sorted(by: Item.newestFirst) {
            // Newest first, so a photo belongs to the month being filled unless it's older than that month's start.
            if let created = item.created, let start = groups.last?.start, created >= start {
                groups[groups.count - 1].items.append(item)
            } else if let start = item.created.flatMap({ calendar.dateInterval(of: .month, for: $0)?.start }) {
                groups.append((start, [item]))
            } else {
                undated.append(item)
            }
        }

        // The day keeps ids unique in calendars whose months don't begin with a Gregorian one, such as the Islamic.
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        months = groups.map { start, items in
            let c = gregorian.dateComponents([.year, .month, .day], from: start)
            let id = String(format: "%04d-%02d", c.year!, c.month!) + (c.day == 1 ? "" : "-\(c.day!)")
            return Month(id: id, start: start, items: items)
        } + (undated.isEmpty ? [] : [Month(id: "undated", start: nil, items: undated)])
        byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public var isEmpty: Bool { byID.isEmpty }

    public subscript(id: String) -> Item? { byID[id] }
}
