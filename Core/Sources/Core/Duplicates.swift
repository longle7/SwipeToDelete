import Foundation

/// Every limit that decides what similar means. "Similar shots" in docs/ARCHITECTURE.md says where they come from.
public enum DuplicateLimits {
    /// Seconds between the first and the last photo of a group
    public static let window: TimeInterval = 60
    /// Between any two photos of a group
    public static let maxDistance: Float = 0.30
    /// Between a picture and the control picture
    public static let minControlDistance: Float = 0.5
}

/// A photo or a screenshot, with what decides which one of a group to keep.
public struct ScannedPhoto: Identifiable, Equatable, Sendable {
    public let item: Item
    /// In pixels, of the edited version if there is one
    public let width: Int
    public let height: Int
    public let isFavorite: Bool
    /// All its files together; nil if unknown
    public var bytes: Int64?

    public var id: String { item.id }

    public init(item: Item, width: Int, height: Int, isFavorite: Bool = false, bytes: Int64? = nil) {
        self.item = item
        self.width = width
        self.height = height
        self.isFavorite = isFavorite
        self.bytes = bytes
    }

    static func newestFirst(_ a: ScannedPhoto, _ b: ScannedPhoto) -> Bool { Item.newestFirst(a.item, b.item) }
}

public struct DuplicateGroup: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable { case exactCopies, similarShots }

    /// Stays the same when photos leave the group
    public let id: String
    public let kind: Kind
    /// Two or more, newest first
    public var photos: [ScannedPhoto]
    /// The largest distance between two of them when the group was found; nil for exact copies
    public let difference: Float?

    init(_ kind: Kind, _ photos: [ScannedPhoto], difference: Float? = nil) {
        self.photos = photos.sorted(by: ScannedPhoto.newestFirst)
        id = self.photos[0].id
        self.kind = kind
        self.difference = difference
    }

    /// A favorite, then the most pixels, then the most bytes, then the oldest. Each rule breaks ties in the one before.
    public var suggestedKeeper: ScannedPhoto {
        let areSizesKnown = photos.allSatisfy { $0.bytes != nil }
        return photos.min { a, b in
            if a.isFavorite != b.isFavorite { return a.isFavorite }
            let (pixelsA, pixelsB) = (a.width * a.height, b.width * b.height)
            if pixelsA != pixelsB { return pixelsA > pixelsB }
            if areSizesKnown, let bytesA = a.bytes, let bytesB = b.bytes, bytesA != bytesB { return bytesA > bytesB }
            let (dateA, dateB) = (a.item.created ?? .distantFuture, b.item.created ?? .distantFuture)
            return dateA != dateB ? dateA < dateB : a.id < b.id
        }!
    }
}

extension [ScannedPhoto] {
    /// Sets of two or more with the same key, in no particular order. A photo with a nil key is in none.
    public func sets<Key: Hashable>(by key: (ScannedPhoto) -> Key?) -> [[ScannedPhoto]] {
        var sets = Dictionary(grouping: self, by: key)
        sets.removeValue(forKey: nil)
        return sets.values.filter { $0.count > 1 }
    }
}

/// Puts photos into groups. `Print` is `Fingerprint` in the app, and a plain number in the tests on Linux.
public struct DuplicateFinder<Print> {
    /// Photos of which every two are within both limits. Exact copies count as one picture with one fingerprint.
    private struct Cluster {
        let newest: Date
        var photos: [ScannedPhoto]
        var prints: [Print]
        var difference: Float = 0
    }

    /// Those that need a fingerprint, newest first
    public let toCompare: [ScannedPhoto]
    private let distance: (Print, Print) -> Float?
    /// Sets of exact copies, newest first, by the id of the newest. That one is compared for all of them.
    private let copies: [String: [ScannedPhoto]]
    /// Clusters that the next photo may still be close enough in time to join
    private var open: [Cluster] = []
    private var similar: [DuplicateGroup] = []

    public init(photos: [ScannedPhoto], exactCopies: [[ScannedPhoto]], distance: @escaping (Print, Print) -> Float?) {
        self.distance = distance

        var copies: [String: [ScannedPhoto]] = [:]
        var notCompared: Set<String> = []
        for set in exactCopies where set.count > 1 {
            let set = set.sorted(by: ScannedPhoto.newestFirst)
            copies[set[0].id] = set
            // Screenshots and copies from different times stay a group of their own.
            var isOneMoment = false
            if let newest = set[0].item.created, let oldest = set[set.count - 1].item.created {
                isOneMoment = newest.timeIntervalSince(oldest) <= DuplicateLimits.window
                    && set.allSatisfy { $0.item.kind == .photo }
            }
            notCompared.formUnion(set.dropFirst(isOneMoment ? 1 : 0).map(\.id))
        }
        self.copies = copies

        var dated: [(photo: ScannedPhoto, created: Date)] = []
        for photo in photos where photo.item.kind == .photo && !notCompared.contains(photo.id) {
            if let created = photo.item.created { dated.append((photo, created)) }
        }
        dated.sort { ScannedPhoto.newestFirst($0.photo, $1.photo) }
        // Most photos have no other one within the window, so they need no fingerprint.
        func isNear(_ i: Int, _ j: Int) -> Bool {
            dated.indices.contains(i) && dated.indices.contains(j)
                && dated[i].created.timeIntervalSince(dated[j].created) <= DuplicateLimits.window
        }
        toCompare = dated.indices.filter { isNear($0 - 1, $0) || isNear($0, $0 + 1) }.map { dated[$0].photo }
    }

    /// Call it in the order of `toCompare`, and leave out a photo that has no fingerprint.
    public mutating func add(_ print: Print, of photo: ScannedPhoto) {
        let photos = copies[photo.id] ?? [photo]
        guard let newest = photos[0].item.created, let oldest = photos[photos.count - 1].item.created else { return }
        closeClusters(before: newest)
        for i in open.indices where open[i].newest.timeIntervalSince(oldest) <= DuplicateLimits.window {
            guard let largest = largestDistance(from: print, to: open[i].prints) else { continue }
            open[i].photos += photos
            open[i].prints.append(print)
            open[i].difference = max(open[i].difference, largest)
            return
        }
        open.append(Cluster(newest: newest, photos: photos, prints: [print]))
    }

    /// nil unless every distance is within the limit. One that isn't a number isn't.
    private func largestDistance(from print: Print, to others: [Print]) -> Float? {
        var largest: Float = 0
        for other in others {
            guard let distance = distance(print, other), distance <= DuplicateLimits.maxDistance else { return nil }
            largest = max(largest, distance)
        }
        return largest
    }

    /// Turns the clusters that no photo from `date` or earlier can join into groups; all of them for nil.
    private mutating func closeClusters(before date: Date?) {
        open.removeAll { cluster in
            if let date, cluster.newest.timeIntervalSince(date) <= DuplicateLimits.window { return false }
            if cluster.prints.count > 1 {
                similar.append(DuplicateGroup(.similarShots, cluster.photos, difference: cluster.difference))
            }
            return true
        }
    }

    /// Exact copies, then similar shots, each newest first. A photo is in one group at most.
    public func groups() -> [DuplicateGroup] {
        var finished = self
        finished.closeClusters(before: nil)
        let used = Set(finished.similar.flatMap { $0.photos.map(\.id) })
        let exact = copies.values.filter { !used.contains($0[0].id) }.map { DuplicateGroup(.exactCopies, $0) }
        return [exact, finished.similar].flatMap { groups in
            groups.sorted { ScannedPhoto.newestFirst($0.photos[0], $1.photos[0]) }
        }
    }
}
