import Core
import Foundation
import Testing

/// a is the newest. All fall in one month, unless a test asks for another.
private func item(_ id: String, monthsAgo: Int = 0) -> Item {
    let age = Double(id.unicodeScalars.first!.value - 97)
    return Item(id: id, created: Date(timeIntervalSince1970: 1_797_336_000 - age * 60 - Double(monthsAgo) * 31 * 86_400))
}

private func library(_ items: Item...) -> LibrarySnapshot { LibrarySnapshot(items) }

private let (a, b, c, d) = (item("a"), item("b"), item("c"), item("d"))

/// Full access, with the month of a, b, c and d open.
private func openSession(_ decisions: [String: Decision] = [:]) -> ReviewSession {
    var session = ReviewSession(decisions: decisions)
    session.update(library(a, b, c, d), hasFullAccess: true)
    session.openDeck(.month(session.months[0].id))
    return session
}

// MARK: Deck and undo

@Test func deckShowsOnlyWhatIsNotReviewed() {
    let session = openSession(["b": .keep, "c": .delete])
    #expect(session.deck == [a, d])
    #expect(session.bin == [c])
    #expect(session.reviewedCount(in: session.months[0].items) == 2)
    #expect(!session.canUndo)
}

@Test func onlyTheFirstCardCanBeDecided() {
    var session = openSession()
    session.decide(.delete, b)
    #expect(session.decisions.isEmpty)
    session.decide(.keep, a)
    session.decide(.delete, a)
    #expect(session.decisions == ["a": .keep])
    #expect(session.deck == [b, c, d])
}

@Test func undoGoesBackToTheFirstDecisionAndNoFurther() {
    var session = openSession(["d": .delete])
    session.decide(.delete, a)
    session.decide(.keep, b)
    session.undo()
    #expect(session.deck == [b, c])
    #expect(session.decisions == ["a": .delete, "d": .delete])
    session.undo()
    #expect(session.deck == [a, b, c])
    #expect(session.bin == [d])
    #expect(!session.canUndo)
    session.undo()
    #expect(session.decisions == ["d": .delete])
    #expect(session.deck == [a, b, c])
}

@Test func openingADeckClearsUndo() {
    var session = openSession()
    session.decide(.delete, a)
    session.openDeck(.month(session.months[0].id))
    #expect(!session.canUndo)
    session.undo()
    #expect(session.decisions == ["a": .delete])
    #expect(session.deck == [b, c, d])
}

@Test func openDeckKeepsItsOrderWhenTheLibraryChanges() {
    var session = ReviewSession()
    session.update(library(b, d), hasFullAccess: true)
    session.openDeck(.month(session.months[0].id))
    session.update(library(a, b, c, d, item("e", monthsAgo: 1)), hasFullAccess: true)
    #expect(session.deck == [b, d, a, c])
    session.update(library(a, c, d), hasFullAccess: true)
    #expect(session.deck == [d, a, c])
}

@Test func aPhotoThatDisappearsCannotBeUndone() {
    var session = openSession()
    session.decide(.keep, a)
    session.decide(.keep, b)
    session.update(library(a, c, d), hasFullAccess: true)
    session.undo()
    #expect(session.deck == [a, c, d])
    #expect(session.decisions == ["b": .keep])
}

@Test func undatedPhotosHaveADeckAndEndTheBin() {
    let undated = Item(id: "0", created: nil)
    var session = ReviewSession(decisions: ["b": .delete])
    session.update(library(undated, b), hasFullAccess: true)
    session.openDeck(.month("undated"))
    #expect(session.deck == [undated])
    session.decide(.delete, undated)
    #expect(session.bin == [b, undated])
    session.update(library(undated, b), hasFullAccess: true)
    #expect(session.bin == [b, undated])
}

@Test func anUnknownMonthOpensAnEmptyDeck() {
    var session = openSession()
    session.openDeck(.month("1999-01"))
    #expect(session.deck.isEmpty)
}

// MARK: Bin and deleting

@Test func binHoldsEveryMonthNewestFirst() {
    let old = item("e", monthsAgo: 1)
    var session = ReviewSession(decisions: ["e": .delete, "c": .delete])
    session.update(library(a, b, c, old), hasFullAccess: true)
    session.openDeck(.month(session.months[0].id))
    session.decide(.keep, a)
    session.decide(.delete, b)
    #expect(session.bin == [b, c, old])
}

@Test func rescueKeepsThePhoto() {
    var session = openSession(["a": .delete])
    session.rescue(a)
    session.rescue(b)
    #expect(session.decisions == ["a": .keep])
    #expect(session.bin.isEmpty)
}

@Test func undoAfterARescueBringsThePhotoBackUndecided() {
    var session = openSession()
    session.decide(.delete, a)
    session.rescue(a)
    session.undo()
    #expect(session.deck == [a, b, c, d])
    #expect(session.decisions.isEmpty)
    #expect(session.bin.isEmpty)
    #expect(!session.canUndo)
}

@Test func aSecondDeleteCannotStartWhileOneRuns() {
    var session = openSession(["a": .delete])
    #expect(session.beginDelete() == ["a"])
    session.decide(.delete, b)
    #expect(session.beginDelete() == [])
    #expect(session.deleting == ["a"])
    session.endDelete()
    #expect(session.beginDelete() == ["a", "b"])
}

@Test func anEmptyBinStartsNoDelete() {
    var session = openSession()
    #expect(session.beginDelete() == [])
    #expect(session.deleting.isEmpty)
}

@Test func aPhotoBeingDeletedCannotBeRescuedOrUndone() {
    var session = openSession()
    session.decide(.delete, a)
    _ = session.beginDelete()
    session.decide(.delete, b)
    session.rescue(a)
    session.rescue(b)
    session.undo()
    #expect(session.deck == [b, c, d])
    #expect(!session.canUndo)
    session.undo()
    #expect(session.decisions == ["a": .delete])
    #expect(session.bin == [a])
}

@Test func cancellingADeleteKeepsEveryMark() {
    var session = openSession(["a": .delete, "b": .delete, "c": .keep])
    _ = session.beginDelete()
    session.update(library(a, b, c, d), hasFullAccess: true)
    session.endDelete()
    #expect(session.decisions == ["a": .delete, "b": .delete, "c": .keep])
    #expect(session.bin == [a, b])
    session.rescue(a)
    #expect(session.bin == [b])
}

@Test(arguments: [true, false])
func aPartlySuccessfulDeleteUnmarksOnlyWhatIsGone(hasFullAccess: Bool) {
    var session = openSession(["a": .delete, "b": .delete])
    let batch = session.beginDelete()
    session.update(library(b, c, d), hasFullAccess: hasFullAccess, deleted: Set(batch))
    session.endDelete()
    #expect(session.decisions == ["b": .delete])
    #expect(session.bin == [b])
}

// MARK: Forgetting a decision

@Test func deletingTheLastPhotosForgetsTheirMarks() {
    var session = openSession(["a": .delete, "b": .delete, "c": .delete, "d": .delete])
    let batch = session.beginDelete()
    session.update(library(), hasFullAccess: true, deleted: Set(batch))
    #expect(session.decisions.isEmpty)
}

@Test func aMarkIsForgottenWhenThePhotoWasDeletedElsewhere() {
    var session = openSession(["a": .delete, "b": .delete])
    session.update(library(b, c, d), hasFullAccess: true)
    #expect(session.decisions == ["b": .delete])
    session.update(library(a, b, c, d), hasFullAccess: true)
    #expect(session.bin == [b])
    #expect(session.deck == [c, d, a])
}

@Test func limitedAccessForgetsNothing() {
    var session = openSession(["a": .delete, "b": .delete])
    session.update(library(b, c), hasFullAccess: false)
    #expect(session.decisions == ["a": .delete, "b": .delete])
    #expect(session.bin == [b])
    session.update(library(a, b, c, d), hasFullAccess: true)
    #expect(session.bin == [a, b])
}

/// With limited access, only the photos PhotoKit deleted may be forgotten, not others that are missing.
@Test func aDeleteWithLimitedAccessForgetsOnlyItsBatch() {
    var session = openSession(["a": .delete, "b": .delete])
    session.update(library(b, c), hasFullAccess: false)
    let batch = session.beginDelete()
    session.update(library(c), hasFullAccess: false, deleted: Set(batch))
    #expect(session.decisions == ["a": .delete])
}

@Test func anEmptyLibraryForgetsNothing() {
    var session = openSession(["a": .delete, "b": .keep])
    session.update(library(), hasFullAccess: true)
    #expect(session.decisions == ["a": .delete, "b": .keep])
    #expect(session.bin.isEmpty)
    #expect(session.deck.isEmpty)
    session.update(library(a, b, c, d), hasFullAccess: true)
    #expect(session.bin == [a])
    #expect(session.deck == [c, d])
}

@Test func keepsAreNeverForgotten() {
    var session = openSession(["a": .keep])
    session.update(library(b), hasFullAccess: true, deleted: ["a"])
    session.update(library(), hasFullAccess: true, deleted: ["a"])
    session.update(library(), hasFullAccess: false)
    #expect(session.decisions == ["a": .keep])
}

// MARK: Screenshots and videos

private let photo = item("a")
private let shot = Item(id: "b", created: item("b").created, kind: .screenshot)
private let video = Item(id: "c", created: item("c").created, kind: .video)
private let undatedVideo = Item(id: "0", created: nil, kind: .video)

/// Full access to one photo, one screenshot and two videos
private func mixedSession(_ decisions: [String: Decision] = [:], open pile: Pile? = nil) -> ReviewSession {
    var session = ReviewSession(decisions: decisions)
    session.update(library(undatedVideo, photo, shot, video), hasFullAccess: true)
    if let pile { session.openDeck(pile) }
    return session
}

/// How many are reviewed in the photo's and screenshot's month, in Screenshots and in Videos
private func reviewed(_ session: ReviewSession) -> [Int] {
    [.month(session.months[0].id), .screenshots, .videos].map { session.reviewedCount(in: session.items(in: $0)) }
}

private let month = Pile.month(LibrarySnapshot([photo]).months[0].id)

@Test(arguments: [(month, Pile.screenshots), (.screenshots, month)])
func aScreenshotHasOneDecisionInBothItsPiles(pile: Pile, other: Pile) {
    var session = mixedSession(["a": .keep], open: pile)
    #expect(session.deck == [shot])
    session.decide(.delete, shot)
    #expect(reviewed(session) == [2, 1, 0])
    #expect(session.bin == [shot])
    session.undo()
    #expect(reviewed(session) == [1, 0, 0])
    #expect(session.bin.isEmpty)

    session.decide(.delete, shot)
    session.openDeck(other)
    #expect(session.deck.isEmpty)
    session.update(library(photo, shot, video), hasFullAccess: true)
    #expect(session.deck.isEmpty)
    #expect(session.bin == [shot])
    #expect(session.beginDelete() == ["b"])
    session.endDelete()

    session.rescue(shot)
    #expect(session.decisions == ["a": .keep, "b": .keep])
    #expect(reviewed(session) == [2, 1, 0])
    #expect(session.bin.isEmpty)
}

/// A kind that can be marked but isn't in the snapshot would lose its mark at the next update.
@Test(arguments: [(month, [photo, shot]), (.screenshots, [shot]), (.videos, [video, undatedVideo])])
func everyKindCanBeMarkedAndStaysMarked(pile: Pile, cards: [Item]) {
    var session = mixedSession(open: pile)
    #expect(session.deck == cards)
    for card in cards { session.decide(.delete, card) }
    #expect(session.bin == cards)
    #expect(session.reviewedCount(in: session.items(in: pile)) == cards.count)
    session.update(library(video, shot, undatedVideo, photo), hasFullAccess: true)
    #expect(session.bin == cards)
    #expect(session.decisions.count == cards.count)
}

@Test(arguments: [(month, Item.Kind.photo), (.screenshots, .screenshot), (.videos, .video)])
func anOpenDeckOnlyGetsNewCardsOfItsPile(pile: Pile, kind: Item.Kind) {
    func card(_ id: String) -> Item { Item(id: id, created: item(id).created, kind: kind) }
    // Newer than the cards of the open deck, and not in its pile
    let others: [Item] = switch kind {
    case .video: [photo, shot]
    case .screenshot: [photo, video]
    case .photo: [video]
    }
    var session = ReviewSession()
    session.update(library(card("e"), card("g")), hasFullAccess: true)
    session.openDeck(pile)
    session.update(LibrarySnapshot([card("d"), card("e"), card("f"), card("g")] + others), hasFullAccess: true)
    #expect(session.deck.map(\.id) == ["e", "g", "d", "f"])
    session.update(LibrarySnapshot([card("d"), card("f"), card("g")] + others), hasFullAccess: true)
    #expect(session.deck.map(\.id) == ["g", "d", "f"])
}

@Test func binAndBatchHoldEveryKindNewestFirst() {
    var session = mixedSession(["0": .delete, "a": .delete, "b": .delete, "c": .delete])
    #expect(session.bin == [photo, shot, video, undatedVideo])
    #expect(session.beginDelete() == ["a", "b", "c", "0"])
    session.update(library(shot, undatedVideo), hasFullAccess: true, deleted: ["a", "b", "c", "0"])
    session.endDelete()
    #expect(session.decisions == ["b": .delete, "0": .delete])
}

/// The first version didn't list videos or know screenshots. Its marks are on photos and screenshots, by id alone.
@Test func progressFromTheFirstVersionSurvivesTheUpdate() throws {
    let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
    try Data(#"{"decisions":{"a":"delete","b":"delete"}}"#.utf8).write(to: url)
    let session = mixedSession(try #require(try ProgressFile(url: url).load()), open: .videos)
    #expect(session.decisions == ["a": .delete, "b": .delete])
    #expect(session.bin == [photo, shot])
    #expect(reviewed(session) == [2, 1, 0])
    #expect(session.deck == [video, undatedVideo])
}

@Test func aDeselectedVideoKeepsItsMark() {
    var session = mixedSession(["c": .delete])
    session.update(library(photo, shot), hasFullAccess: false)
    #expect(session.decisions == ["c": .delete])
    #expect(session.bin.isEmpty)
    session.update(library(photo, shot, video), hasFullAccess: false)
    #expect(session.bin == [video])
}
