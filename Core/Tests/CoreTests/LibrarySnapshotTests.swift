import Core
import Foundation
import Testing

private func calendar(_ identifier: Calendar.Identifier = .gregorian) -> Calendar {
    var calendar = Calendar(identifier: identifier)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    return calendar
}

private func date(_ text: String) -> Date { try! Date(text, strategy: .iso8601) }

@Test func monthsAreNewestFirstWithUndatedLast() {
    let library = LibrarySnapshot([
        Item(id: "undated", created: nil),
        Item(id: "nov", created: date("2026-11-15T12:00:00Z")),
        Item(id: "dec-old", created: date("2026-12-02T12:00:00Z")),
        Item(id: "last-year", created: date("2025-12-31T12:00:00Z")),
        Item(id: "dec-new", created: date("2026-12-30T12:00:00Z")),
    ], calendar: calendar())
    #expect(library.months.map(\.id) == ["2026-12", "2026-11", "2025-12", "undated"])
    #expect(library.months.map { $0.items.map(\.id) } == [["dec-new", "dec-old"], ["nov"], ["last-year"], ["undated"]])
    #expect(library.months[0].start == date("2026-12-01T05:00:00Z"))
    #expect(library.months[3].start == nil)
    #expect(library["nov"]?.id == "nov")
    #expect(library["gone"] == nil)
    #expect(!library.isEmpty)
    #expect(LibrarySnapshot().isEmpty)
}

@Test func monthsBeginAtLocalMidnight() {
    let library = LibrarySnapshot([
        Item(id: "first-moment", created: date("2026-12-01T05:00:00Z")),
        Item(id: "second-before", created: date("2026-12-01T04:59:59Z")),
    ], calendar: calendar())
    #expect(library.months.map { $0.items.map(\.id) } == [["first-moment"], ["second-before"]])
}

@Test func everyKindIsInItsPiles() {
    let nov = date("2026-11-15T12:00:00Z"), dec = date("2026-12-15T12:00:00Z")
    let library = LibrarySnapshot([
        Item(id: "undated-video", created: nil, kind: .video),
        Item(id: "undated-shot", created: nil, kind: .screenshot),
        Item(id: "old-shot", created: nov, kind: .screenshot),
        Item(id: "photo", created: nov - 60),
        Item(id: "old-video", created: nov - 30, kind: .video),
        Item(id: "shot", created: dec, kind: .screenshot),
        Item(id: "video", created: date("2027-01-15T12:00:00Z"), kind: .video),
    ], calendar: calendar())
    // No January: a month with only a video in it isn't a month to review.
    #expect(library.months.map(\.id) == ["2026-12", "2026-11", "undated"])
    #expect(library.months.map { $0.items.map(\.id) } == [["shot"], ["old-shot", "photo"], ["undated-shot"]])
    #expect(library.items(in: .month("2026-11")).map(\.id) == ["old-shot", "photo"])
    #expect(library.items(in: .month("undated")).map(\.id) == ["undated-shot"])
    #expect(library.items(in: .month("2027-01")).isEmpty)
    #expect(library.items(in: .screenshots).map(\.id) == ["shot", "old-shot", "undated-shot"])
    #expect(library.items(in: .videos).map(\.id) == ["video", "old-video", "undated-video"])
    #expect(library["undated-video"]?.kind == .video)
}

/// If it counted as empty, marks of items deleted elsewhere would stay.
@Test func aLibraryOfOnlyVideosIsNotEmpty() {
    let library = LibrarySnapshot([Item(id: "video", created: nil, kind: .video)])
    #expect(!library.isEmpty)
    #expect(library.months.isEmpty)
}

/// Two months with one id would open the wrong deck.
@Test(arguments: [Calendar.Identifier.gregorian, .japanese, .buddhist, .islamicUmmAlQura, .hebrew, .chinese])
func everyMonthHasItsOwnID(_ identifier: Calendar.Identifier) {
    let days = (0..<15_000).map { Item(id: "\($0)", created: date("2026-12-30T12:00:00Z") - Double($0) * 86_400) }
    let months = LibrarySnapshot(days, calendar: calendar(identifier)).months
    #expect(Set(months.map(\.id)).count == months.count)
    #expect(months.map(\.items.count).reduce(0, +) == days.count)
}
