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

/// Two months with one id would open the wrong deck.
@Test(arguments: [Calendar.Identifier.gregorian, .japanese, .buddhist, .islamicUmmAlQura, .hebrew, .chinese])
func everyMonthHasItsOwnID(_ identifier: Calendar.Identifier) {
    let days = (0..<15_000).map { Item(id: "\($0)", created: date("2026-12-30T12:00:00Z") - Double($0) * 86_400) }
    let months = LibrarySnapshot(days, calendar: calendar(identifier)).months
    #expect(Set(months.map(\.id)).count == months.count)
    #expect(months.map(\.items.count).reduce(0, +) == days.count)
}
