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

/// Fits into `pixels` × `pixels`, like the preview that the app asks Photos for.
private func picture(_ name: String, pixels: Int = 256) throws -> CGImage {
    let source = try #require(CGImageSourceCreateWithURL(samples.appending(path: name) as CFURL, nil), "\(name)")
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: pixels,
    ]
    return try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary), "\(name)")
}

/// nil means that the two control pictures aren't far enough apart.
@Test func fingerprintsMeanSomethingHere() {
    #expect(Fingerprinter() != nil)
}

/// Where fingerprints mean nothing, every picture looks like the control picture. This one really does.
@Test func aPictureLikeTheControlHasNoFingerprint() throws {
    let fingerprinter = try #require(Fingerprinter())
    #expect(fingerprinter.fingerprint(of: try #require(Fingerprinter.checkerboard())) == nil)
    #expect(fingerprinter.fingerprint(of: try #require(Fingerprinter.rings())) != nil)
}

@Test func everySampleDiffersFromTheControl() throws {
    let fingerprinter = try #require(Fingerprinter())
    let names = try FileManager.default.contentsOfDirectory(atPath: samples.path)
        .filter { $0.hasSuffix(".jpg") || $0.hasSuffix(".png") }
    #expect(names.count >= 9)
    for name in names {
        #expect(fingerprinter.fingerprint(of: try picture(name)) != nil, "\(name)")
    }
}

@Test func aSmallerCopyIsSimilarAndAnotherPictureIsNot() throws {
    let fingerprinter = try #require(Fingerprinter())
    let one = try #require(fingerprinter.fingerprint(of: try picture("photo1.jpg")))
    let smaller = try #require(fingerprinter.fingerprint(of: try picture("photo1.jpg", pixels: 192)))
    let two = try #require(fingerprinter.fingerprint(of: try picture("photo2.jpg")))
    #expect(try #require(one.distance(to: one)) < 0.01)
    #expect(try #require(one.distance(to: smaller)) <= DuplicateLimits.maxDistance)
    #expect(try #require(one.distance(to: two)) > DuplicateLimits.maxDistance)
}
#endif
