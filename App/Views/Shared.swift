import Core
import SwiftUI

extension Month {
    var title: String { start?.formatted(.dateTime.month(.wide).year()) ?? "No date" }
}

extension Item {
    /// For VoiceOver, which can't describe the picture itself.
    var spokenName: String {
        created.map { "photo from \($0.formatted(date: .long, time: .shortened))" } ?? "photo without a date"
    }
}

func photoCount(_ count: Int) -> String {
    count == 1 ? "1 photo" : "\(count.formatted()) photos"
}

/// A photo that loads itself into whatever space it gets. `identifier` lands on the photo, which exists for UI tests and
/// VoiceOver even while it's loading or can't be loaded.
struct PhotoImage: View {
    let item: Item
    /// true: a square in the bin. false: the whole photo on a deck card, with words when it can't be loaded.
    let fill: Bool
    let identifier: String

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

                if failed && !fill {
                    Text(image == nil
                        ? "This photo couldn't be loaded. It may be in iCloud: check your connection. You can still decide."
                        : "The full photo couldn't be loaded. This is a low-quality preview.")
                        .accessibilityIdentifier("deck-card-error")
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .padding(12)
                        .background(.thickMaterial, in: .rect(cornerRadius: 12))
                        .padding()
                }
            }
            // Waits for a real size, in case the first layout pass has none.
            .task(id: size.width > 0 ? item.id : nil) {
                await load(CGSize(width: size.width * displayScale, height: size.height * displayScale))
            }
        }
        .onDisappear { image = nil }    // a lazy grid may keep the cells it made
    }

    private var status: String {
        if failed { return "Couldn't be loaded" }
        return image == nil ? "Loading" : ""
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
