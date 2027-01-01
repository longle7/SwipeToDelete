#if canImport(Vision)
@testable import Core
import CoreGraphics
import Foundation
import ImageIO
import Testing

// Apple's Vision on real pictures. This runs only on the Mac in CI: there's no Vision on Linux, and in the iOS simulator
// every fingerprint is the same.

/// The samples of the UI tests
private let samples = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../UITests/Fixtures").standardized

/// Vision blocks its thread, so it has to stay off Swift's pool, which also runs the tests: with all of these at once, no
/// thread was left and the run never ended. Check what it returns outside, where a failure belongs to its test.
private func offThePool<Answer: Sendable>(_ work: @escaping @Sendable () throws -> Answer) async throws -> Answer {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async { continuation.resume(with: Result { try work() }) }
    }
}

/// Fits into `pixels` × `pixels`, like the preview that the app asks Photos for.
private func picture(_ name: String, pixels: Int = 256) throws -> CGImage {
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: pixels,
    ]
    guard let source = CGImageSourceCreateWithURL(samples.appending(path: name) as CFURL, nil),
          let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: name])
    }
    return picture
}

/// nil means that the two control pictures aren't far enough apart.
@Test func fingerprintsMeanSomethingHere() async throws {
    let works = try await offThePool { Fingerprinter() != nil }
    #expect(works)
}

/// Where fingerprints mean nothing, every picture looks like the control picture. This one really does.
@Test func aPictureLikeTheControlHasNoFingerprint() async throws {
    let (checkerboard, rings) = try await offThePool {
        let fingerprinter = Fingerprinter()
        return (
            Fingerprinter.checkerboard().flatMap { fingerprinter?.fingerprint(of: $0) },
            Fingerprinter.rings().flatMap { fingerprinter?.fingerprint(of: $0) }
        )
    }
    #expect(checkerboard == nil)
    #expect(rings != nil)
}

@Test func everySampleDiffersFromTheControl() async throws {
    let names = try FileManager.default.contentsOfDirectory(atPath: samples.path)
        .filter { $0.hasSuffix(".jpg") || $0.hasSuffix(".png") }
    #expect(names.count >= 9)
    let tooClose = try await offThePool {
        let fingerprinter = Fingerprinter()
        return try names.filter { try fingerprinter?.fingerprint(of: picture($0)) == nil }
    }
    #expect(tooClose == [])
}

@Test func aSmallerCopyIsSimilarAndAnotherPictureIsNot() async throws {
    let distances: [Float?] = try await offThePool {
        let fingerprinter = Fingerprinter()
        let one = try fingerprinter?.fingerprint(of: picture("photo1.jpg"))
        let smaller = try fingerprinter?.fingerprint(of: picture("photo1.jpg", pixels: 192))
        let two = try fingerprinter?.fingerprint(of: picture("photo2.jpg"))
        return [one, smaller, two].map { other in
            guard let one, let other else { return nil }
            return one.distance(to: other)
        }
    }
    #expect(try #require(distances[0]) < 0.01)
    #expect(try #require(distances[1]) <= DuplicateLimits.maxDistance)
    #expect(try #require(distances[2]) > DuplicateLimits.maxDistance)
}
#endif
