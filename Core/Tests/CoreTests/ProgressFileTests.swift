import Core
import Foundation
import Testing

/// A new folder that doesn't exist yet, like Application Support on a new install.
private func newFile() -> URL {
    URL.temporaryDirectory.appending(path: "\(UUID().uuidString)/progress.json")
}

private func write(_ data: Data, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
}

@Test func noFileMeansNoDecisions() throws {
    let url = newFile()
    #expect(try ProgressFile(url: url).load() == [:])
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    #expect(try ProgressFile(url: url).load() == [:])
}

@Test func savedProgressComesBack() throws {
    let url = newFile()
    try ProgressFile(url: url).save(["8A1C/L0/001": .delete])
    try ProgressFile(url: url).save(["8A1C/L0/001": .keep, "77F0/L0/001": .delete])
    #expect(try ProgressFile(url: url).load() == ["8A1C/L0/001": .keep, "77F0/L0/001": .delete])
}

/// The exact format on people's phones. If this fails, an update would lose their progress.
@Test func filesFromThisVersionStayReadable() throws {
    let url = newFile()
    try write(Data(#"{"decisions": {"8A1C/L0/001": "delete", "77F0/L0/001": "keep"}, "later": 1}"#.utf8), to: url)
    #expect(try ProgressFile(url: url).load() == ["8A1C/L0/001": .delete, "77F0/L0/001": .keep])
}

@Test(arguments: [
    Data(), Data("not json".utf8), Data(count: 64), Data([0xFF, 0xFE, 0x00]), Data(#"{"decisions": {"a": "delete""#.utf8),
    Data(#"{"decisions": {"a": "maybe"}}"#.utf8), Data(#"{"a": "delete"}"#.utf8),
])
func aDamagedFileIsSetAside(_ contents: Data) throws {
    let url = newFile()
    try write(contents, to: url)
    #expect(try ProgressFile(url: url).load() == nil)

    let folder = url.deletingLastPathComponent()
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    #expect(names.count == 1)
    #expect(try #require(names.first).wholeMatch(of: /progress-unreadable-\d+\.json/) != nil)
    #expect(try Data(contentsOf: folder.appending(path: names[0])) == contents)
    #expect(try ProgressFile(url: url).load() == [:])
}

/// Such as a file that's locked until the first unlock: its contents are fine, so it must stay in use. A folder with its
/// name can't be read either, even by root.
@Test func aFileThatCannotBeReadStaysInPlace() throws {
    let url = newFile()
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    #expect(throws: (any Error).self) { try ProgressFile(url: url).load() }
    #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["progress.json"])

    try FileManager.default.removeItem(at: url)
    try ProgressFile(url: url).save(["a": .delete])
    #expect(try ProgressFile(url: url).load() == ["a": .delete])
}

/// The rename is blocked by files that already have the names it would use.
@Test func aFileThatCannotBeSetAsideSurvives() throws {
    let url = newFile()
    try write(Data("not json".utf8), to: url)
    let now = Int(Date().timeIntervalSince1970)
    for time in now...now + 60 {
        try write(Data(), to: url.deletingLastPathComponent().appending(path: "progress-unreadable-\(time).json"))
    }
    #expect(throws: (any Error).self) { try ProgressFile(url: url).load() }
    #expect(try Data(contentsOf: url) == Data("not json".utf8))
}
