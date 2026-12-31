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
    session.openDeck(session.months[0].id)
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
    session.openDeck(session.months[0].id)
    #expect(!session.canUndo)
    session.undo()
    #expect(session.decisions == ["a": .delete])
    #expect(session.deck == [b, c, d])
}

@Test func openDeckKeepsItsOrderWhenTheLibraryChanges() {
    var session = ReviewSession()
    session.update(library(b, d), hasFullAccess: true)
    session.openDeck(session.months[0].id)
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
    session.openDeck("undated")
    #expect(session.deck == [undated])
    session.decide(.delete, undated)
    #expect(session.bin == [b, undated])
    session.update(library(undated, b), hasFullAccess: true)
    #expect(session.bin == [b, undated])
}

@Test func anUnknownMonthOpensAnEmptyDeck() {
    var session = openSession()
    session.openDeck("1999-01")
    #expect(session.deck.isEmpty)
}

// MARK: Bin and deleting

@Test func binHoldsEveryMonthNewestFirst() {
    let old = item("e", monthsAgo: 1)
    var session = ReviewSession(decisions: ["e": .delete, "c": .delete])
    session.update(library(a, b, c, old), hasFullAccess: true)
    session.openDeck(session.months[0].id)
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
