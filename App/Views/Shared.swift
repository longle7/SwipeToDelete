import Core
import SwiftUI

extension Month {
    var title: String { start?.formatted(.dateTime.month(.wide).year()) ?? "No date" }
}

extension Item {
    /// For VoiceOver, which can't describe the picture itself.
    var spokenName: String {
        let name = switch kind {
        case .photo: "photo"
        case .screenshot: "screenshot"
        case .video: "video"
        }
        return created.map { "\(name) from \($0.formatted(date: .long, time: .shortened))" } ?? "\(name) without a date"
    }
}

/// "1 photo", "3 videos", "2 photos and 1 video", "0 items". A screenshot counts as a photo.
func itemCount(_ items: [Item]) -> String {
    let videos = items.count { $0.kind == .video }
    let parts = [(items.count - videos, "photo"), (videos, "video")]
        .filter { $0.0 > 0 }
        .map { count, name in "\(count.formatted()) \(name)\(count == 1 ? "" : "s")" }
    return parts.isEmpty ? "0 items" : parts.joined(separator: " and ")
}

extension Double {
    /// 0.42 is "42%".
    var percent: String { formatted(.percent.precision(.fractionLength(0))) }
}

/// Words on a card, about what its picture can't show.
struct CardMessage: View {
    let text: String
    let identifier: String

    var body: some View {
        Text(text)
            .accessibilityIdentifier(identifier)
            .font(.callout)
            .minimumScaleFactor(0.5)
            .multilineTextAlignment(.center)
            .padding(12)
            .background(.thickMaterial, in: .rect(cornerRadius: 12))
    }
}

/// A photo, or the still of a video, that loads itself into whatever space it gets. `identifier` lands on the picture, which
/// exists for UI tests and VoiceOver even while it's loading or can't be loaded.
struct PhotoImage: View {
    let item: Item
    /// true: a square in the bin. false: the whole photo.
    let fill: Bool
    let identifier: String
    /// Only a deck card passes it, to learn that there's nothing to show. The card then also says what couldn't be loaded;
    /// elsewhere a symbol is enough.
    var cardHasNoPicture: Binding<Bool>? = nil

    @Environment(PhotoLibrary.self) private var library
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage? = nil
    @State private var failed = false

    var body: some View {
        GeometryReader { area in
            let size = area.size
            ZStack(alignment: .bottom) {
                Color(uiColor: .secondarySystemBackground)
                    .accessibilityElement()
                    .accessibilityAddTraits(.isImage)
                    .accessibilityLabel(item.spokenName)
                    .accessibilityValue(status)
                    .accessibilityIdentifier(identifier)

                picture
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .allowsHitTesting(false)    // a filling image would take taps outside its clipped square
                    .accessibilityHidden(true)

                if saysFailed && cardHasNoPicture != nil {
                    CardMessage(
                        text: image == nil
                            ? "This photo couldn't be loaded. It may be in iCloud: check your connection. You can still decide."
                            : "The full photo couldn't be loaded. This is a low-quality preview.",
                        identifier: "deck-card-error"
                    )
                    .padding()
                } else if saysFailed && !fill && image != nil {
                    // Without it, a blurry preview in a group would look like a worse photo than its copies.
                    Image(systemName: "exclamationmark.triangle")
                        .padding(8)
                        .background(.thickMaterial, in: .circle)
                        .padding(8)
                        .accessibilityHidden(true)    // the picture's value says it
                }
            }
            // Waits for a real size, in case the first layout pass has none.
            .task(id: size.width > 0 ? item.id : nil) {
                await load(CGSize(width: size.width * displayScale, height: size.height * displayScale))
            }
        }
        .onChange(of: failed && image == nil) { _, isMissing in cardHasNoPicture?.wrappedValue = isMissing }
        .onDisappear { image = nil }    // a lazy grid may keep the cells it made
    }

    /// Not for the still of a video on a card: the video may play all the same, and `VideoOverlay` says what doesn't work.
    private var saysFailed: Bool { failed && (cardHasNoPicture == nil || item.kind != .video) }

    private var status: String {
        if saysFailed { return "Couldn't be loaded" }
        return image == nil && !failed ? "Loading" : ""
    }

    @ViewBuilder private var picture: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: fill ? .fill : .fit)
        } else if failed {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
        } else {
            ProgressView()
        }
    }

    private func load(_ pixels: CGSize) async {
        guard pixels.width > 0 else { return }
        failed = false
        do {
            for try await version in library.images(for: item, pixels: pixels, fill: fill) {
                image = version
            }
            if !Task.isCancelled { failed = image == nil }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

struct UnansweredMessage: View {
    var body: some View {
        Text("""
            **Photos hasn't answered yet.** If its question is still on screen, answer it. If not, close and reopen this app, \
            or restart your iPhone. Everything you marked is saved.
            """)
            .accessibilityIdentifier("delete-unanswered")
    }
}

extension View {
    func saveFailedBanner() -> some View {
        safeAreaInset(edge: .top, spacing: 0) { SaveFailedBanner() }
    }
}

private struct SaveFailedBanner: View {
    @Environment(PhotoLibrary.self) private var library

    var body: some View {
        if library.saveFailed && library.isLoaded {    // before that, Home says the progress can't be read
            Label(
                "Your latest choices aren't saved. Your iPhone's storage may be full.",
                systemImage: "exclamationmark.triangle.fill"
            )
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(.bar)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("save-failed")
        }
    }
}
