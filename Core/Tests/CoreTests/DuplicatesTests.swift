import Core
import Foundation
import Testing

private let window = DuplicateLimits.window
/// The largest distance that still counts as similar. A fingerprint here is a number, and the distance is the difference.
private let near = DuplicateLimits.maxDistance

/// `time` is in windows, so 1 is just close enough to 0.
private func photo(
    _ id: String, _ time: Double?, _ kind: Item.Kind = .photo, width: Int = 4, favorite: Bool = false, bytes: Int64? = nil
) -> ScannedPhoto {
    let created = time.map { Date(timeIntervalSince1970: 1_797_336_000 + $0 * window) }
    let item = Item(id: id, created: created, kind: kind)
    return ScannedPhoto(item: item, width: width, height: 3, isFavorite: favorite, bytes: bytes)
}

/// `looks`: fingerprints by id. One that's missing couldn't be made.
private func find(_ photos: [ScannedPhoto], copies: [[ScannedPhoto]] = [], looks: [String: Float]) -> [DuplicateGroup] {
    var finder = DuplicateFinder<Float>(photos: photos, exactCopies: copies) { abs($0 - $1) }
    for photo in finder.toCompare {
        if let look = looks[photo.id] { finder.add(look, of: photo) }
    }
    return finder.groups()
}

private func ids(_ groups: [DuplicateGroup]) -> [[String]] { groups.map { $0.photos.map(\.id) } }

// MARK: Similar shots

@Test func similarShotsAreGroupedUpToBothLimits() {
    let groups = find([photo("b", 0), photo("a", 1)], looks: ["a": 0, "b": near])
    #expect(ids(groups) == [["a", "b"]])
    #expect(groups[0].kind == .similarShots)
    #expect(groups[0].difference == near)
    #expect(find([photo("a", 1), photo("b", 0)], looks: ["a": 0, "b": near * 1.01]).isEmpty)
    #expect(find([photo("a", 1.01), photo("b", 0)], looks: ["a": 0, "b": 0]).isEmpty)
}

/// The limit is tuned with this number, so it must be the worst pair, whenever that was compared.
@Test(arguments: [[0, 1, 0.5], [0, 0.5, 1], [0.5, 0, 1]])
func theDifferenceIsTheLargestOfAllPairs(looks: [Float]) {
    let looks = ["a": looks[0] * near, "b": looks[1] * near, "c": looks[2] * near]
    #expect(find([photo("a", 0.2), photo("b", 0.1), photo("c", 0)], looks: looks).map(\.difference) == [near])
}

/// Whichever photo of a group is kept, every other one looks like it and is from the same moment.
@Test func thereAreNoChains() {
    let close = [photo("a", 0.2), photo("b", 0.1), photo("c", 0)]
    #expect(ids(find(close, looks: ["a": 0, "b": near, "c": near * 2])) == [["a", "b"]])
    #expect(ids(find(close, looks: ["a": 0, "b": near * 2, "c": near])) == [["a", "c"]])
    #expect(ids(find([photo("a", 1.2), photo("b", 0.6), photo("c", 0)], looks: ["a": 0, "b": 0, "c": 0])) == [["a", "b"]])
}

@Test func scenesPhotographedInTurnsAreToldApart() {
    let photos = [photo("a", 0.3), photo("b", 0.2), photo("c", 0.1), photo("d", 0)]
    #expect(ids(find(photos, looks: ["a": 0, "b": near * 5, "c": near / 2, "d": near * 5])) == [["a", "c"], ["b", "d"]])
}

@Test(arguments: [nil, Float.nan, .infinity])
func aDistanceThatMeansNothingNeverMakesAGroup(distance: Float?) {
    let photos = [photo("a", 0.1), photo("b", 0)]
    var finder = DuplicateFinder<Int>(photos: photos, exactCopies: []) { _, _ in distance }
    for photo in finder.toCompare { finder.add(0, of: photo) }
    #expect(finder.groups().isEmpty)
}

/// Screenshots can look almost alike and say different things.
@Test func onlyPhotosWithADateAndANeighborAreCompared() {
    let photos = [
        photo("none", nil), photo("alone", 9), photo("old", 0), photo("shot", 0.3, .screenshot), photo("new", 0.5),
        photo("video", 0.2, .video), photo("none2", nil),
    ]
    #expect(DuplicateFinder<Float>(photos: photos, exactCopies: []) { _, _ in 0 }.toCompare.map(\.id) == ["new", "old"])
}

/// What's true of every group, whatever the photos are: 300 libraries of 40 photos, with copies and broken fingerprints.
@Test func everyPairInAGroupIsACopyOrWithinBothLimits() {
    var random = Random(state: 1)
    var similar = 0
    for _ in 0..<300 {
        let photos = (0..<40).map { i in
            let kind: Item.Kind = Int.random(in: 0..<5, using: &random) == 0 ? .screenshot : .photo
            return photo("\(i)", i == 0 ? nil : Double.random(in: 0..<6, using: &random), kind)
        }
        let file = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, Int.random(in: 0..<60, using: &random)) })
        // Copies look the same.
        let look = (0..<60).map { _ in [Float.nan, 0, near * 0.6, near * 1.2, near * 9].randomElement(using: &random)! }
        let groups = find(photos, copies: photos.sets { file[$0.id] }, looks: file.mapValues { look[$0] })

        let all = groups.flatMap { $0.photos.map(\.id) }
        #expect(Set(all).count == all.count, "a photo is in one group at most")
        for group in groups {
            #expect(group.photos.count > 1)
            for a in group.photos {
                for b in group.photos where a.id != b.id {
                    let areCopies = file[a.id] == file[b.id]
                    if group.kind == .exactCopies { #expect(areCopies); continue }
                    #expect(a.item.kind == .photo && b.item.kind == .photo)
                    #expect(abs(a.item.created!.timeIntervalSince(b.item.created!)) <= window)
                    #expect(areCopies || abs(look[file[a.id]!] - look[file[b.id]!]) <= near)
                }
            }
            if group.kind == .similarShots { similar += 1 }
        }
        // No copy is lost on the way.
        for set in photos.sets(by: { file[$0.id] }) {
            #expect(groups.contains { Set($0.photos.map(\.id)).isSuperset(of: set.map(\.id)) })
        }
    }
    #expect(similar > 300)
}

/// The same numbers in every run
private struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// MARK: Exact copies

@Test func exactCopiesNeedNoDateAndNoFingerprint() {
    let (a, b, none) = (photo("a", 90_000), photo("b", 0), photo("none", nil))
    let (shot1, shot2) = (photo("s1", 5, .screenshot), photo("s2", 5, .screenshot))
    let groups = find([a, b, none, shot1, shot2], copies: [[none, b, a], [shot2, shot1]], looks: [:])
    #expect(ids(groups) == [["a", "b", "none"], ["s1", "s2"]])
    #expect(groups.allSatisfy { $0.kind == .exactCopies && $0.difference == nil })
}

@Test func copiesAndShotsSimilarToThemAreOneGroup() {
    let (a, copy, c) = (photo("a", 0.9), photo("copy", 0.5), photo("c", 0))
    let groups = find([a, copy, c], copies: [[copy, a]], looks: ["a": 0, "c": near / 2])
    #expect(ids(groups) == [["a", "copy", "c"]])
    #expect(groups[0].kind == .similarShots)
    // Without its fingerprint they're still copies.
    #expect(ids(find([a, copy, c], copies: [[copy, a]], looks: ["c": 0])) == [["a", "copy"]])
}

/// The older copy would be too far from the newest photo.
@Test func aCopyOutsideTheWindowKeepsItsGroupApart() {
    let (a, b, copy, old) = (photo("a", 0.2), photo("b", 0.1), photo("copy", -0.9), photo("old", -500))
    let looks: [String: Float] = ["a": 0, "b": 0, "copy": 0, "old": 0]
    #expect(ids(find([a, b, copy], copies: [[b, copy]], looks: looks)) == [["b", "copy"]])
    // Copies from different times aren't compared, so the others can still form a group.
    let groups = find([a, b, photo("c", 0), old], copies: [[b, old]], looks: ["a": 0, "b": 0, "c": 0])
    #expect(ids(groups) == [["b", "old"], ["a", "c"]])
}

/// A file that can't be read has no key. Two of those are never called copies.
@Test func photosWithoutAKeyAreInNoSet() {
    let photos = [photo("a", 1), photo("b", 2), photo("c", 3), photo("d", 4), photo("e", 5)]
    let sets = photos.sets { ["a": 1, "b": 2, "c": 1][$0.id] }
    #expect(sets.map { $0.map(\.id) } == [["a", "c"]])
}

// MARK: The suggestion

@Test(arguments: [
    (photo("a", 1, width: 9, bytes: 9), photo("b", 2, favorite: true, bytes: 1)),
    (photo("a", 2, width: 4, bytes: 9), photo("b", 3, width: 5, bytes: 1)),
    (photo("a", 1, bytes: 1), photo("b", 2, bytes: 2)),
    (photo("a", 2, bytes: 1), photo("b", 1, bytes: 1)),
    (photo("a", 2, bytes: 9), photo("b", 1)),    // one size isn't known, so neither counts
    (photo("a", nil), photo("b", 1)),
    (photo("c", 1), photo("b", 1)),
])
func theSuggestionGoesRuleByRule(other: ScannedPhoto, best: ScannedPhoto) {
    for copies in [[other, best], [best, other]] {
        #expect(find(copies, copies: [copies], looks: [:]).first?.suggestedKeeper == best)
    }
}

/// c would otherwise lose to b by size, though it's the oldest and a's size isn't known.
@Test func oneUnknownSizeSkipsTheRuleForTheWholeGroup() {
    let photos = [photo("a", 3), photo("b", 2, bytes: 2), photo("c", 1, bytes: 1)]
    #expect(find(photos, copies: [photos], looks: [:])[0].suggestedKeeper.id == "c")
}

// MARK: Groups and decisions

private let (a, b, c, d) = (photo("a", 0.3), photo("b", 0.2), photo("c", 0.1), photo("d", 0))

/// Full access to a, b, c and d, with their month open. a, b and c are one group.
private func session(_ decisions: [String: Decision] = [:]) -> ReviewSession {
    var session = ReviewSession(decisions: decisions)
    session.update(LibrarySnapshot([a, b, c, d].map(\.item)), hasFullAccess: true)
    session.openDeck(.month(session.months[0].id))
    session.offer(find([a, b, c, d], looks: ["a": 0, "b": 0, "c": 0]))
    return session
}

@Test func acceptingKeepsOneAndMarksTheRest() {
    var session = session(["a": .keep, "b": .delete])
    session.rescue(b.item)
    #expect(session.decisions == ["a": .keep, "b": .keep], "offering a group marks nothing")
    session.accept(session.groups[0], keeping: b)
    #expect(session.decisions == ["a": .delete, "b": .keep, "c": .delete])
    #expect(session.bin == [a.item, c.item])
    #expect(session.deck == [d.item])
    #expect(session.groups.isEmpty)
    #expect(session.beginDelete() == ["a", "c"])
}

/// A photo marked while its group is on the screen can still be chosen, and then counts as kept.
@Test func theKeeperIsKeptEvenIfItWasMarked() {
    var session = session()
    let onScreen = session.groups[0]
    session.decide(.delete, a.item)
    session.accept(onScreen, keeping: a)
    #expect(session.decisions == ["a": .keep, "b": .delete, "c": .delete])
    #expect(session.bin == [b.item, c.item])
}

@Test func onlyPhotosOnTheScreenAreMarked() {
    var session = session()
    var onScreen = session.groups[0]
    onScreen.photos.removeAll { $0 == c }
    session.accept(onScreen, keeping: a)
    #expect(session.decisions == ["a": .keep, "b": .delete])
    #expect(session.deck == [c.item, d.item])
}

@Test func acceptingCannotBeHalfUndone() {
    var session = session()
    session.decide(.keep, a.item)
    session.decide(.keep, b.item)
    session.openDeck(.month(session.months[0].id))
    session.decide(.keep, c.item)
    session.decide(.keep, d.item)
    session.accept(session.groups[0], keeping: a)
    session.undo()
    #expect(session.deck == [d.item])
    #expect(!session.canUndo)
    session.undo()
    #expect(session.decisions == ["a": .keep, "b": .delete, "c": .delete])
}

/// Each of these would leave a group without a photo that stays, or decide something twice.
@Test func acceptingIsIgnoredWithoutAPhotoThatStays() {
    let start = session()
    let group = start.groups[0]
    func isIgnored(_ keeper: ScannedPhoto, _ change: (inout ReviewSession) -> Void) -> Bool {
        var session = start
        change(&session)
        let before = session.decisions
        session.accept(group, keeping: keeper)
        return session.decisions == before
    }
    #expect(isIgnored(d) { _ in }, "not in the group")
    #expect(isIgnored(a) { $0.update(LibrarySnapshot([b, c, d].map(\.item)), hasFullAccess: true) }, "not in the library")
    #expect(isIgnored(a) { $0.decide(.delete, a.item); _ = $0.beginDelete() }, "being deleted")
    #expect(isIgnored(a) { $0.accept(group, keeping: b) }, "accepted already")
    #expect(isIgnored(a) { $0.skip(group) }, "skipped")
    #expect(isIgnored(a) { $0.offer([]) }, "from the last scan")
    #expect(!isIgnored(a) { _ in })
}

/// PhotoKit may still delete a, so b is the one that stays.
@Test func acceptingDuringADeleteLeavesItsBatchAlone() {
    var session = session()
    let onScreen = session.groups[0]
    session.decide(.delete, a.item)
    _ = session.beginDelete()
    session.accept(onScreen, keeping: b)
    #expect(session.decisions == ["a": .delete, "b": .keep, "c": .delete])
    #expect(session.deleting == ["a"])
}

@Test func groupsShowOnlyPhotosThatAreLeft() {
    var session = session()
    let id = session.groups[0].id
    session.decide(.delete, a.item)
    #expect(ids(session.groups) == [["b", "c"]])
    #expect(session.groups[0].id == id)
    session.decide(.keep, b.item)
    #expect(ids(session.groups) == [["b", "c"]], "a kept photo stays in its group")
    session.update(LibrarySnapshot([a, b, d].map(\.item)), hasFullAccess: false)
    #expect(session.groups.isEmpty)
    session.update(LibrarySnapshot([a, b, c, d].map(\.item)), hasFullAccess: false)
    session.rescue(a.item)
    #expect(ids(session.groups) == [["a", "b", "c"]])
}

/// An edited copy isn't a copy any more, and the edit may be the one thing that has to stay.
@Test func aPhotoEditedAfterTheScanLeavesItsGroupAndIsNeverMarked() {
    var session = session()
    let onScreen = session.groups[0]
    let edited = Item(id: "b", created: b.item.created, modified: Date())
    session.update(LibrarySnapshot([a.item, edited, c.item, d.item]), hasFullAccess: true)
    #expect(ids(session.groups) == [["a", "c"]])
    let before = session.decisions
    session.accept(onScreen, keeping: b)
    #expect(session.decisions == before, "it can't be the keeper of a group it isn't in")
    session.accept(onScreen, keeping: a)
    #expect(session.decisions == ["a": .keep, "c": .delete])
    #expect(session.deck == [edited, d.item])
}

@Test func skippingChangesNoDecision() {
    var session = session(["d": .delete])
    let before = session
    session.skip(session.groups[0])
    #expect(session.groups.isEmpty)
    #expect(session.decisions == before.decisions)
    #expect(session.deck == before.deck)
    #expect(session.bin == before.bin)
}

@Test func anAcceptedGroupIsNotOfferedAgainWhileItsPhotosAreMarked() {
    var session = session()
    let found = session.groups
    session.accept(found[0], keeping: a)
    session.offer(found)
    #expect(session.groups.isEmpty)
    session.rescue(c.item)
    #expect(ids(session.groups) == [["a", "c"]])
}
