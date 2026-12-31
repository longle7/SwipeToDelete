import Core
import Foundation
import Testing

@Test func savedDecisionsStayReadable() throws {
    let saved = Data(#"{"a":"keep","b":"delete"}"#.utf8)
    #expect(try JSONDecoder().decode([String: Decision].self, from: saved) == ["a": .keep, "b": .delete])
}
