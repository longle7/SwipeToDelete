import Foundation

public struct Item: Identifiable, Hashable, Sendable {
    /// A screen recording is a video.
    public enum Kind: Sendable { case photo, screenshot, video }

    /// `PHAsset.localIdentifier`
    public let id: String
    public let created: Date?
    public let kind: Kind
    /// Changes with every edit, and with some other things, such as a new favorite
    public let modified: Date?

    public init(id: String, created: Date?, kind: Kind = .photo, modified: Date? = nil) {
        self.id = id
        self.created = created
        self.kind = kind
        self.modified = modified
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
    /// Newest first; photos and screenshots, never videos
    public let items: [Item]
}

/// What a deck can be opened for. A screenshot is in its month too.
public enum Pile: Hashable, Sendable { case month(Month.ID), screenshots, videos }

/// One reading of the photo library, sorted into piles.
public struct LibrarySnapshot: Sendable {
    /// Newest first, "undated" last
    public let months: [Month]
    /// Every kind, newest first
    let all: [Item]
    private let screenshots: [Item]
    private let videos: [Item]
    private let byID: [String: Item]

    /// Sorts and groups: call it off the main thread.
    public init(_ items: [Item] = [], calendar: Calendar = .current) {
        all = items.sorted(by: Item.newestFirst)
        screenshots = all.filter { $0.kind == .screenshot }
        videos = all.filter { $0.kind == .video }

        var groups: [(start: Date, items: [Item])] = []
        var undated: [Item] = []
        for item in all where item.kind != .video {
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

    /// No item of any kind
    public var isEmpty: Bool { all.isEmpty }

    public subscript(id: String) -> Item? { byID[id] }

    /// Newest first; [] for an unknown month
    public func items(in pile: Pile) -> [Item] {
        switch pile {
        case .month(let id): months.first { $0.id == id }?.items ?? []
        case .screenshots: screenshots
        case .videos: videos
        }
    }
}
