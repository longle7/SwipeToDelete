#if canImport(Vision)
import CoreGraphics
import Vision

/// What a picture looks like to Apple's Vision, as a list of numbers
public struct Fingerprint: @unchecked Sendable {
    fileprivate let observation: VNFeaturePrintObservation    // never changes

    /// 0 is the same picture, above 1 nothing in common; nil if Vision can't compare them.
    public func distance(to other: Fingerprint) -> Float? {
        var distance: Float = 0
        do {
            try observation.computeDistance(&distance, to: other.observation)
            return distance
        } catch {
            return nil
        }
    }
}

/// Makes fingerprints, and only hands out those that mean something. In the iOS simulator every request succeeds and every
/// fingerprint is nearly the same, so any two photos would look alike. So each one has to be clearly different from that of
/// a control picture.
///
/// Both calls block: never make them on the main thread or on Swift's pool.
public struct Fingerprinter: @unchecked Sendable {
    /// Set in the code, because the limits would mean something else with another one.
    private static let revision = VNGenerateImageFeaturePrintRequestRevision2

    private let control: Fingerprint

    /// nil if fingerprints mean nothing here
    public init?() {
        // Asking for a revision that a later iOS has dropped could crash.
        guard VNGenerateImageFeaturePrintRequest.supportedRevisions.contains(Self.revision),
              let control = Self.checkerboard().flatMap(Self.anyFingerprint),
              let rings = Self.rings().flatMap(Self.anyFingerprint),
              Self.areFarApart(rings, control) else { return nil }
        self.control = control
    }

    /// nil if it can't be made, or means nothing
    public func fingerprint(of image: CGImage) -> Fingerprint? {
        guard let print = Self.anyFingerprint(of: image), Self.areFarApart(print, control) else { return nil }
        return print
    }

    /// Written so that a distance that isn't a number fails too.
    private static func areFarApart(_ a: Fingerprint, _ b: Fingerprint) -> Bool {
        guard let distance = a.distance(to: b), distance > DuplicateLimits.minControlDistance else { return false }
        return true
    }

    private static func anyFingerprint(of image: CGImage) -> Fingerprint? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = revision
        request.imageCropAndScaleOption = .scaleFill
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            return nil
        }
        guard let observation = request.results?.first else { return nil }
        return Fingerprint(observation: observation)
    }

    // MARK: Control pictures

    // The limits were measured with exactly these two. They're 0.99 apart, and every picture tried was 1.05 or more from the
    // checkerboard.

    /// Black and white, 8 by 8, with white in the top left corner. Rows count from the bottom.
    static func checkerboard() -> CGImage? {
        draw { context in
            context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            for row in 0..<8 {
                for column in 0..<8 where (row + column) % 2 == 0 {
                    context.fill(CGRect(x: column * 32, y: row * 32, width: 32, height: 32))
                }
            }
        }
    }

    /// Red and yellow, six around the center
    static func rings() -> CGImage? {
        draw { context in
            for (ring, inset) in stride(from: 8, to: 128, by: 20).enumerated() {
                context.setFillColor(red: 1, green: ring % 2 == 0 ? 0 : 1, blue: 0, alpha: 1)
                context.fillEllipse(in: CGRect(x: inset, y: inset, width: 256 - 2 * inset, height: 256 - 2 * inset))
            }
        }
    }

    /// On white, in the size of a preview
    private static func draw(_ pattern: (CGContext) -> Void) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
        pattern(context)
        return context.makeImage()
    }
}
#endif
