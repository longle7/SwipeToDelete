import Core
import SwiftUI

/// Everything marked for deletion, and the only place that deletes.
struct BinView: View {
    @Environment(PhotoLibrary.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric private var cellWidth: CGFloat = 110

    var body: some View {
        let bin = library.session.bin
        Group {
            if bin.isEmpty {
                ContentUnavailableView {
                    Label("The review bin is empty", systemImage: "trash")
                } description: {
                    Text("Photos and videos you mark for deletion wait here until you delete them.")
                        .accessibilityIdentifier("bin-empty")
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: cellWidth), spacing: 12)], spacing: 16) {
                        ForEach(bin) { BinCell(item: $0) }
                    }
                    .padding()
                    .animation(reduceMotion ? nil : .default, value: bin)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { deleteBar(itemCount(bin)) }
            }
        }
        .saveFailedBanner()
        .navigationTitle("Review Bin")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func deleteBar(_ count: String) -> some View {
        VStack(spacing: 12) {
            if library.deletePhase == .waiting {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Waiting for Photos")
                        .accessibilityIdentifier("delete-waiting")
                }
            }

            Group {
                if library.deletePhase == .unanswered {
                    UnansweredMessage()
                } else {
                    Text("""
                        Deleted items stay in Recently Deleted for about 30 days, and their space is freed only after that. \
                        With iCloud Photos, they're deleted on all your devices.
                        """)
                        .accessibilityIdentifier("bin-explanation")
                }
            }
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(role: .destructive) {
                library.deleteMarked()
            } label: {
                Text("Delete \(count)")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(.red)
            .disabled(library.deletePhase != .idle)
            .accessibilityIdentifier("bin-delete")
        }
        .padding()
        .background(.bar)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)    // any larger and the bar would cover the photos
    }
}

private struct BinCell: View {
    let item: Item

    @Environment(PhotoLibrary.self) private var library

    var body: some View {
        VStack(spacing: 4) {
            PhotoImage(item: item, fill: true, identifier: "bin-cell")
                .aspectRatio(1, contentMode: .fit)
                .overlay(alignment: .bottomLeading) {
                    if item.kind == .video {
                        Image(systemName: "video.fill")
                            .font(.caption)
                            .padding(6)
                            .background(.thickMaterial, in: .capsule)
                            .padding(6)
                            .accessibilityHidden(true)    // the picture's label says it's a video
                    }
                }
                .clipShape(.rect(cornerRadius: 8))

            Button {
                library.rescue(item)
            } label: {
                Label("Keep", systemImage: "arrow.uturn.backward")
                    .font(.subheadline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.bordered)
            .disabled(library.session.deleting.contains(item.id))
            .accessibilityLabel("Keep \(item.spokenName)")
            .accessibilityIdentifier("bin-rescue")
        }
    }
}
