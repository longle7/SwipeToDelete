import Core
import SwiftUI

/// The scan for duplicates, then one group after the other.
struct DuplicatesView: View {
    let openBin: () -> Void

    @Environment(PhotoLibrary.self) private var library

    var body: some View {
        content
            .saveFailedBanner()
            .navigationTitle("Duplicates")
            .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var content: some View {
        if library.session.months.isEmpty {
            page { message("No photos", symbol: "photo.stack", identifier: "duplicates-empty") {} }
        } else {
            switch library.scan {
            case .idle:
                page {
                    ContentUnavailableView {
                        Label("Find exact copies and similar shots", systemImage: "square.on.square")
                    } description: {
                        Text("Nothing is marked until you choose.")
                    } actions: {
                        scanButton("Start Scan")
                            .buttonStyle(.borderedProminent)
                    }
                }
            case .running(let progress):
                page { running(progress) }
            case .finished(let found, _, _):
                let groups = library.session.groups    // worked out on each read
                if let group = groups.first {
                    GroupPage(group: group, left: groups.count)
                        .id(group.id)    // no choice carries over to the next group
                } else if found == 0 {
                    page {
                        message("No duplicates found", symbol: "checkmark.circle", identifier: "duplicates-none") {
                            scanButton("Scan Again")
                        }
                    }
                } else {
                    page {
                        message("All done", symbol: "checkmark.circle", identifier: "duplicates-done") {
                            Button("Open Review Bin", action: openBin)
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("duplicates-open-bin")
                            scanButton("Scan Again")
                        }
                    }
                }
            }
        }
    }

    /// In the middle of the screen with the notes at the bottom, and scrolls when large text doesn't fit.
    private func page(@ViewBuilder _ content: () -> some View) -> some View {
        let middle = content()
        return GeometryReader { area in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    middle
                    Spacer(minLength: 0)
                    ScanNotes()
                }
                .frame(minHeight: area.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func message(
        _ text: String, symbol: String, identifier: String, @ViewBuilder actions: () -> some View
    ) -> some View {
        ContentUnavailableView {
            Label {
                Text(text)
                    .accessibilityIdentifier(identifier)
            } icon: {
                Image(systemName: symbol)
            }
        } actions: {
            actions()
        }
    }

    private func scanButton(_ title: String) -> some View {
        Button(title) { library.startScan() }
            .accessibilityIdentifier("duplicates-start")
    }

    private func running(_ progress: Double) -> some View {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Text("Scanning your photos")
                    .font(.title3.bold())
                ProgressView(value: progress)
                Text(progress.percent)
                    .monospacedDigit()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Scanning your photos")
            .accessibilityValue(progress.percent)
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityIdentifier("duplicates-progress")

            Text("You can go on swiping. Keep the app open: the scan pauses when you leave it.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Button("Cancel") { library.cancelScan() }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("duplicates-cancel")
        }
        .multilineTextAlignment(.center)
        .padding(32)
    }
}

/// What the scan couldn't look at.
private struct ScanNotes: View {
    @Environment(PhotoLibrary.self) private var library

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if library.access == .limited {
                Text("Only the photos you've selected are scanned.")
                    .accessibilityIdentifier("duplicates-limited")
            }
            if case .finished(_, let unchecked, let comparedLooks) = library.scan {
                if unchecked > 0 {
                    Text(unchecked == 1
                        ? """
                            1 photo couldn't be fully checked, probably because it isn't completely on this iPhone. \
                            It may have copies.
                            """
                        : """
                            \(unchecked.formatted()) photos couldn't be fully checked, mostly because they aren't completely on \
                            this iPhone. They may have copies.
                            """)
                        .accessibilityIdentifier("duplicates-unchecked")
                }
                if !comparedLooks {
                    Text("This iPhone can't compare how photos look right now, so only exact copies were searched for.")
                        .accessibilityIdentifier("duplicates-only-exact")
                }
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }
}

/// One group, and the choice of what stays.
private struct GroupPage: View {
    let group: DuplicateGroup
    let left: Int

    @Environment(PhotoLibrary.self) private var library
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var chosen: ScannedPhoto.ID? = nil
    /// The group as it has been on the screen for half a second. Until then it can't be accepted or skipped: a double tap
    /// would do that to the next group unseen, and when a photo leaves the group, other photos may get marked.
    @State private var seen: DuplicateGroup? = nil
    @AccessibilityFocusState private var isHeadingFocused: Bool

    var body: some View {
        let suggestion = group.suggestedKeeper
        // Comes first, so that it's in view from the start, however large the group is.
        let photos = [suggestion] + group.photos.filter { $0.id != suggestion.id }
        // The suggestion counts again if the chosen one has left the group.
        let keeper = photos.firstIndex { $0.id == chosen } ?? 0
        // Side by side, photos that are wider than tall would be too small to compare.
        let isWide = textSize.isAccessibilitySize || photos.contains { $0.width > $0.height }
        let column = GridItem(.flexible(), spacing: 8, alignment: .top)
        ScrollView {
            VStack(spacing: 12) {
                heading
                LazyVGrid(columns: Array(repeating: column, count: isWide ? 1 : 2), spacing: 8) {
                    ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                        GroupCell(photo: photo, number: index + 1, isKeeper: index == keeper, isWide: isWide) {
                            chosen = photo.id
                        }
                    }
                }
                .padding(.horizontal, 8)
                ScanNotes()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { bar(keeping: photos[keeper], number: keeper + 1) }
        .task(id: group) {
            guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            seen = group
            isHeadingFocused = true    // VoiceOver loses its place when the group changes
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(group.kind == .exactCopies ? "Exact copies" : "Similar shots")
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($isHeadingFocused)
                .accessibilityIdentifier("duplicates-kind")
            Text(group.kind == .exactCopies
                ? "These photos are identical."
                : "These look alike, but details can differ. Look closely before you mark any.")
                .font(.subheadline)
            HStack(alignment: .firstTextBaseline) {
                Text(left == 1 ? "1 group left" : "\(left.formatted()) groups left")
                    .accessibilityIdentifier("duplicates-left")
                Spacer()
                // ponytail: only for tuning `DuplicateLimits.maxDistance` with the one person who tests the app. Remove it once
                // that limit is settled.
                if let difference = group.difference {
                    Text("Difference \(difference.formatted(.number.precision(.fractionLength(2))))")
                        .accessibilityIdentifier("duplicates-difference")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding([.horizontal, .top])
    }

    private func bar(keeping keeper: ScannedPhoto, number: Int) -> some View {
        let others = group.photos.filter { $0.id != keeper.id }.map(\.item)
        return VStack(spacing: 8) {
            Text("Nothing is deleted until you confirm in the review bin.")
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                library.accept(group, keeping: keeper)
            } label: {
                Label("Mark \(itemCount(others)) for deletion", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .accessibilityValue("Keeps number \(number)")
            .accessibilityIdentifier("duplicates-accept")

            Button {
                library.skip(group)
            } label: {
                Text("Skip")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("duplicates-skip")
        }
        .controlSize(.large)
        .disabled(seen != group)
        .padding(.horizontal)
        .padding(.vertical, 12)
        .background(.bar)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)    // any larger and the bar would cover the photos
    }
}

/// A photo of a group, whole. A frame, a checkmark and "Keeping" show the one that stays, a trash can the others.
private struct GroupCell: View {
    let photo: ScannedPhoto
    /// Its place on the screen. Only VoiceOver says it: the photos of a group often have the same date.
    let number: Int
    let isKeeper: Bool
    /// As wide as the screen
    let isWide: Bool
    let keep: () -> Void

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        // In one line if there's room, so that more of the next wide photo fits on the screen.
        let below = isWide && !textSize.isAccessibilitySize
            ? AnyLayout(HStackLayout(spacing: 12))
            : AnyLayout(VStackLayout(spacing: 6))
        VStack(spacing: 6) {
            PhotoImage(item: photo.item, fill: false, identifier: "duplicates-photo")
                .aspectRatio(shape, contentMode: .fit)
                .contentShape(.rect)
                .onTapGesture(perform: keep)
            below {
                details
                keepButton
            }
        }
        .padding(7)
        .background {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(isKeeper ? Color.accentColor : Color(uiColor: .separator), lineWidth: isKeeper ? 4 : 1)
        }
    }

    /// The photo's own, within limits: a panorama gets some height, and no photo is taller than the screen has room for. The
    /// photo is shown whole either way.
    private var shape: CGFloat {
        let own = CGFloat(photo.width) / CGFloat(max(1, photo.height))
        return min(2, max(isWide ? 1.15 : 0.5, own))
    }

    private var details: some View {
        let size = photo.bytes?.formatted(.byteCount(style: .file))
        let seen = ["\(photo.width) × \(photo.height)", size]
        let spoken = [photo.isFavorite ? "Favorite" : nil, "\(photo.width) by \(photo.height) pixels", size]
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            if photo.isFavorite { Image(systemName: "heart.fill") }
            Text(seen.compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Image(systemName: "trash")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.red)
                .opacity(isKeeper ? 0 : 1)    // still takes up room, or the cells would change height with the choice
        }
        .font(.caption)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken.compactMap { $0 }.joined(separator: ", "))
    }

    private var keepButton: some View {
        Button(action: keep) {
            HStack(spacing: 6) {
                if isKeeper { Image(systemName: "checkmark") }
                Text(isKeeper ? "Keeping" : "Keep this")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isKeeper ? Color.white : Color.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(maxWidth: .infinity, minHeight: 30)
        }
        .buttonStyle(.borderedProminent)
        .tint(isKeeper ? Color.accentColor : Color(uiColor: .systemGray5))
        .accessibilityLabel("Keep \(photo.item.spokenName)")
        .accessibilityValue(isKeeper ? "Number \(number), stays" : "Number \(number), gets marked for deletion")
        .accessibilityAddTraits(isKeeper ? .isSelected : [])
        .accessibilityIdentifier("duplicates-keep")
    }
}
